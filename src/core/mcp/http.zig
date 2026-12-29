const std = @import("std");
const network = @import("../network.zig");
const Http = @This();
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Head = std.http.Client.Response.Head;
pub const protocol = "2025-06-18";

allocator: Allocator,
io: Io,
uri: std.Uri,
settings: network.Settings,
token: []u8,
session: ?[]u8 = null,
active: bool = true,

fn visible(bytes: []const u8) bool {
    for (bytes) |c| if (c < 0x21 or c > 0x7e) return false;
    return true;
}

pub fn endpoint(url: []const u8) !std.Uri {
    if (!visible(url) or std.mem.findScalar(u8, url, '\\') != null) return error.InvalidMcpConfig;
    const config: @import("../provider.zig").Config = .{ .endpoint = url, .key = "" };
    const uri = config.validate() catch return error.InvalidMcpConfig;
    if (uri.port == 0) return error.InvalidMcpConfig;
    return uri;
}

pub fn init(a: Allocator, io: Io, url: []const u8, settings: network.Settings, token: []const u8) !Http {
    if (!visible(token)) return error.InvalidMcpConfig;
    return .{ .allocator = a, .io = io, .uri = try endpoint(url), .settings = settings, .token = try a.dupe(u8, token) };
}

fn send(self: *Http, frame: ?[]const u8, initializing: bool) !*network.Request {
    const kind: network.Request.Kind = .{ .mcp = .{
        .version = if (initializing) null else protocol,
        .session = self.session,
    } };
    return network.Request.sendOnce(self.allocator, self.io, self.settings, self.uri, kind, self.token, frame);
}

fn headers(self: *Http, head: Head, initializing: bool) !void {
    if (head.content_encoding != .identity or (head.transfer_encoding != .none and head.content_length != null)) return error.InvalidFrame;
    var it = head.iterateHeaders();
    var seen_session = false;
    var seen_type = false;
    while (it.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "Content-Type")) {
            if (seen_type) return error.InvalidFrame;
            seen_type = true;
        } else if (std.ascii.eqlIgnoreCase(header.name, "Mcp-Session-Id")) {
            const id = header.value;
            if (seen_session or id.len == 0 or !visible(id)) return error.InvalidFrame;
            seen_session = true;
            if (initializing) {
                self.session = try self.allocator.dupe(u8, id);
            } else if (!std.mem.eql(u8, self.session orelse return error.InvalidFrame, id)) return error.InvalidFrame;
        }
    }
}

pub fn notify(self: *Http, frame: []const u8) !void {
    const req = try self.send(frame, false);
    defer req.destroy();
    const head = try req.receiveHead();
    if (head.status != .accepted or (head.content_length orelse 0) != 0) return error.InvalidFrame;
    try self.headers(head, false);
    var buf: [128]u8 = undefined;
    _ = req.reader(head, &buf).takeByte() catch |err| switch (err) {
        error.EndOfStream => return,
        else => return err,
    };
    return error.InvalidFrame;
}

const Response = struct { req: *network.Request, head: Head, sse: bool };

pub fn post(self: *Http, frame: []const u8, initializing: bool) !Response {
    const req = try self.send(frame, initializing);
    errdefer req.destroy();
    const head = try req.receiveHead();
    if (head.status != .ok) return error.McpHttpRejected;
    try self.headers(head, initializing);
    const content = head.content_type orelse return error.InvalidFrame;
    const mime = std.mem.trim(u8, content[0 .. std.mem.findScalar(u8, content, ';') orelse content.len], " \t");
    const sse = std.ascii.eqlIgnoreCase(mime, "text/event-stream");
    if (!sse and !std.ascii.eqlIgnoreCase(mime, "application/json")) return error.InvalidFrame;
    return .{ .req = req, .head = head, .sse = sse };
}

fn terminate(self: *Http, done: *Io.Event) !void {
    defer done.set(self.io);
    const req = try self.send(null, false);
    defer req.destroy();
    _ = try req.receiveHead();
}

fn wipe(self: *Http, bytes: []u8) void {
    std.crypto.secureZero(u8, bytes);
    self.allocator.free(bytes);
}

pub fn close(self: *Http, timeout: u16) void {
    self.active = false;
    defer self.wipe(self.token);
    const session = self.session orelse return;
    defer self.wipe(session);
    // DELETE is best effort; servers can decline it with 405.
    var done: Io.Event = .unset;
    var task = self.io.concurrent(terminate, .{ self, &done }) catch return;
    done.waitTimeout(self.io, .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(@min(timeout, 2)) } }) catch {
        task.cancel(self.io) catch {};
        return;
    };
    task.await(self.io) catch {};
}

/// Compact data fields in-place. Count all bytes, including comments and ignored fields.
pub const Events = struct {
    reader: *Io.Reader,
    buffer: []u8,
    budget: *usize,
    cr: bool = false,
    first: bool = true,

    pub fn next(self: *Events) ![]const u8 {
        var used: usize = 0;
        var start: usize = 0;
        while (self.budget.* != 0) {
            const c = try self.reader.takeByte();
            self.budget.* -= 1;
            const skip = self.cr and c == '\n';
            self.cr = c == '\r';
            if (skip) continue;
            if (!self.cr and c != '\n') {
                self.buffer[used] = c;
                used += 1;
                continue;
            }
            var line = self.buffer[start..used];
            if (self.first and std.mem.startsWith(u8, line, "\xef\xbb\xbf")) line = line[3..];
            self.first = false;
            if (line.len == 0 and start != 0) return self.buffer[0 .. start - 1];
            if (std.mem.startsWith(u8, line, "data:") or std.mem.eql(u8, line, "data")) {
                var data = line[@min(5, line.len)..];
                if (data.len != 0 and data[0] == ' ') data = data[1..];
                std.mem.copyForwards(u8, self.buffer[start..], data);
                start += data.len;
                self.buffer[start] = '\n';
                start += 1;
            }
            used = start;
        }
        return error.MessageTooLarge;
    }
};
