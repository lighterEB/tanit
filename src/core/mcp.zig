//! A single, caller-serialized MCP session. No reconnection or replay.
const std = @import("std");
const Client = @This();
const Group = @import("command.zig").Group;
const windows = @import("builtin").os.tag == .windows;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Value = std.json.Value;
const Http = @import("mcp/http.zig");
const protocol = Http.protocol;
const limit = 1024 * 1024;

pub const Config = struct {
    argv: []const []const u8 = &.{},
    url: ?[]const u8 = null,
    token_env: ?[]const u8 = null,
    tools: []const []const u8,
    timeout: u16 = 10,
};
pub const Result = struct { text: []const u8, failed: bool };

allocator: Allocator,
io: Io,
config: Config,
http: ?Http = null,
child: std.process.Child,
group: Group,
reader: Io.File.Reader,
buffer: [limit]u8 = undefined,
available: std.ArrayList([]const u8) = .empty,
id: i64 = 0,
list_changed: bool = false,
refresh_failed: bool = false,

fn contains(items: []const []const u8, value: []const u8) bool {
    for (items) |item| if (std.mem.eql(u8, item, value)) return true;
    return false;
}

pub fn validate(config: Config) !void {
    if (config.tools.len == 0 or config.timeout == 0) return error.InvalidMcpConfig;
    if (config.url) |url| {
        if (config.argv.len != 0) return error.InvalidMcpConfig;
        _ = try Http.endpoint(url);
        if (config.token_env) |name| {
            const prefix = "TANIT_MCP_";
            if (!std.mem.startsWith(u8, name, prefix) or name.len == prefix.len) return error.InvalidMcpConfig;
            for (name[prefix.len..]) |c| if (!std.ascii.isUpper(c) and !std.ascii.isDigit(c) and c != '_') return error.InvalidMcpConfig;
        }
    } else {
        if (config.argv.len == 0 or config.token_env != null) return error.InvalidMcpConfig;
        const exe = config.argv[0];
        if (!std.fs.path.isAbsolute(exe)) return error.InvalidMcpConfig;
        if (windows and (exe.len < 7 or !std.ascii.isAlphabetic(exe[0]) or exe[1] != ':' or
            !std.ascii.eqlIgnoreCase(std.fs.path.extension(exe), ".exe"))) return error.InvalidMcpConfig;
        for (config.argv) |arg| if (std.mem.findScalar(u8, arg, 0) != null) return error.InvalidMcpConfig;
    }
    for (config.tools, 0..) |name, i| {
        if (name.len == 0 or name.len > 128 or contains(config.tools[0..i], name)) return error.InvalidMcpConfig;
        for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_' and c != '.') return error.InvalidMcpConfig;
    }
}

pub fn connect(a: Allocator, io: Io, root: []const u8, config: Config) !*Client {
    try validate(config);
    if (config.url != null) return error.InvalidMcpConfig;
    if (!std.fs.path.isAbsolute(root) or std.mem.findScalar(u8, root, 0) != null) return error.InvalidProject;
    try io.checkCancel();
    if (windows) {
        // Zig's Windows spawn may try PATHEXT suffixes even for absolute paths.
        const exe = config.argv[0];
        if ((try Io.Dir.cwd().statFile(io, exe, .{})).kind != .file) return error.InvalidExe;
        try Io.Dir.accessAbsolute(io, exe, .{ .execute = true });
        for ([_][]const u8{ ".bat", ".cmd", ".exe", ".com" }) |suffix| {
            const alternate = try std.mem.concat(a, u8, &.{ exe, suffix });
            defer a.free(alternate);
            Io.Dir.accessAbsolute(io, alternate, .{}) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            return error.InvalidExe;
        }
    }
    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    try env.put("LANG", "en_US.UTF-8");
    if (!windows) try env.put("PATH", "/usr/bin:/bin:/usr/sbin:/sbin");
    const self = try a.create(Client);
    errdefer a.destroy(self);
    var child = try std.process.spawn(io, .{
        .argv = config.argv,
        .cwd = .{ .path = root },
        .environ_map = &env,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .ignore,
        .pgid = if (windows) null else 0,
        .start_suspended = windows,
        .create_no_window = true,
    });
    const group = Group.init(&child) catch |err| {
        child.kill(io);
        return err;
    };
    self.* = .{ .allocator = a, .io = io, .config = config, .child = child, .group = group, .reader = undefined };
    self.reader = child.stdout.?.readerStreaming(io, &self.buffer);
    return self.initialize();
}

/// Config and network settings are borrowed until close; the token is copied.
pub fn connectHttp(a: Allocator, io: Io, config: Config, network: @import("network.zig").Settings, token: []const u8) !*Client {
    try validate(config);
    const url = config.url orelse return error.InvalidMcpConfig;
    if (config.token_env != null and token.len == 0) return error.MissingKey;
    try network.validate();
    try io.checkCancel();
    const self = try a.create(Client);
    errdefer a.destroy(self);
    self.* = .{
        .allocator = a,
        .io = io,
        .config = config,
        .http = try Http.init(a, io, url, network, token),
        .child = undefined,
        .group = undefined,
        .reader = undefined,
    };
    return self.initialize();
}

fn initialize(self: *Client) !*Client {
    errdefer self.release();
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    _ = try self.run(arena.allocator(), null);
    return self;
}

fn stop(self: *Client) void {
    if (!self.group.stop()) std.log.err("Could not terminate MCP process group", .{});
}

fn reap(self: *Client) void {
    self.child.kill(self.io);
    if (!self.group.close()) std.log.err("Could not confirm MCP process group termination", .{});
}

fn disconnect(self: *Client) void {
    if (!self.connected()) return;
    if (self.http) |*http| return http.close(self.config.timeout);
    self.stop();
    self.reap();
}

fn release(self: *Client) void {
    self.disconnect();
    for (self.available.items) |name| self.allocator.free(name);
    self.available.deinit(self.allocator);
}

pub fn close(self: *Client) void {
    self.release();
    self.allocator.destroy(self);
}

pub fn connected(self: *const Client) bool {
    if (self.http) |http| return http.active;
    return self.child.id != null;
}

pub fn names(self: *const Client) []const []const u8 {
    return self.available.items;
}

pub fn call(self: *Client, a: Allocator, name: []const u8, arguments: []const u8) !Result {
    if (!self.connected()) return error.Disconnected;
    if (!contains(self.names(), name)) return error.ToolNotAllowed;
    if (arguments.len > limit) return error.MessageTooLarge;
    var arena = std.heap.ArenaAllocator.init(self.allocator);
    defer arena.deinit();
    const tmp = arena.allocator();
    // Preserve number literals and avoid recursively re-encoding untrusted JSON.
    const args = std.json.parseFromSliceLeaky(Value, tmp, arguments, .{ .parse_numbers = false }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidArguments,
    };
    if (args != .object) return error.InvalidArguments;
    const params = try tmp.print("{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ name, arguments });
    for (params) |*c| if (c.* == '\n' or c.* == '\r') {
        c.* = ' ';
    };
    const result = try self.run(tmp, params);
    return .{ .text = try a.dupe(u8, result.text), .failed = result.failed };
}

fn run(self: *Client, tmp: Allocator, params: ?[]const u8) !Result {
    errdefer self.disconnect();
    const io = self.io;
    try io.checkCancel();
    var done: Io.Event = .unset;
    var task = try io.concurrent(exchange, .{ self, tmp, params, &done });
    // Terminate the whole group before joining a blocked pipe read or write.
    done.waitTimeout(io, .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(self.config.timeout) } }) catch |err| {
        if (self.http == null) self.stop();
        _ = task.cancel(io) catch {};
        if (self.http == null) self.reap();
        return err;
    };
    const result = try task.await(io);
    if (self.refresh_failed) self.disconnect();
    try io.checkCancel();
    return result;
}

fn exchange(self: *Client, tmp: Allocator, params: ?[]const u8, done: *Io.Event) anyerror!Result {
    defer done.set(self.io);
    var budget: usize = limit;
    if (params) |body| {
        const reply = try self.request(tmp, &budget, "tools/call", body);
        const failed = reply.object.get("isError") orelse Value{ .bool = false };
        if (failed != .bool) return error.InvalidFrame;
        const content = try field(reply, "content", .array);
        var text: std.ArrayList(u8) = .empty;
        for (content.array.items, 0..) |block, i| {
            if (!try matches(block, "type", "text")) return error.UnsupportedContent;
            if (i != 0) try text.append(tmp, '\n');
            try text.appendSlice(tmp, (try field(block, "text", .string)).string);
        }
        // Never replay a completed call. Refresh only the advertised names and
        // drop the connection if the new list cannot be validated.
        if (self.list_changed) {
            self.refreshNames(tmp, &budget) catch |err| switch (err) {
                error.Canceled, error.OutOfMemory => return err,
                else => self.refresh_failed = true,
            };
        }
        return .{ .text = text.items, .failed = failed.bool };
    }
    const init = try self.request(tmp, &budget, "initialize", try std.json.Stringify.valueAlloc(tmp, .{
        .protocolVersion = protocol,
        .capabilities = struct {}{},
        .clientInfo = .{ .name = "Tanit", .version = "1" },
    }, .{}));
    if (!try matches(init, "protocolVersion", protocol)) return error.UnsupportedProtocol;
    _ = try field(try field(init, "capabilities", .object), "tools", .object);
    const info = try field(init, "serverInfo", .object);
    _ = try field(info, "name", .string);
    _ = try field(info, "version", .string);
    const initialized = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n";
    if (self.http) |*http| {
        try http.notify(initialized);
    } else try self.child.stdin.?.writeStreamingAll(self.io, initialized);
    try self.refreshNames(tmp, &budget);
    return .{ .text = "", .failed = false };
}

fn refreshNames(self: *Client, tmp: Allocator, budget: *usize) !void {
    self.list_changed = false;
    for (self.available.items) |name| self.allocator.free(name);
    self.available.clearRetainingCapacity();
    var page: []const u8 = "{}";
    for (0..64) |_| {
        const list = try self.request(tmp, budget, "tools/list", page);
        const tools = try field(list, "tools", .array);
        for (tools.array.items) |tool| {
            const name = (try field(tool, "name", .string)).string;
            if (!try matches(try field(tool, "inputSchema", .object), "type", "object")) return error.InvalidFrame;
            if (!contains(self.config.tools, name)) continue;
            if (contains(self.names(), name)) return error.InvalidFrame;
            try self.available.ensureUnusedCapacity(self.allocator, 1);
            self.available.appendAssumeCapacity(try self.allocator.dupe(u8, name));
        }
        const cursor = list.object.get("nextCursor") orelse return;
        if (cursor != .string) return error.InvalidFrame;
        page = try std.json.Stringify.valueAlloc(tmp, .{ .cursor = cursor.string }, .{});
    }
    return error.TooManyPages;
}

fn field(value: Value, key: []const u8, tag: std.meta.Tag(Value)) !Value {
    if (value != .object) return error.InvalidFrame;
    const item = value.object.get(key) orelse return error.InvalidFrame;
    if (item != tag) return error.InvalidFrame;
    return item;
}

fn matches(value: Value, key: []const u8, expected: []const u8) !bool {
    return std.mem.eql(u8, (try field(value, key, .string)).string, expected);
}

fn request(self: *Client, tmp: Allocator, budget: *usize, method: []const u8, params: []const u8) !Value {
    self.id += 1;
    const frame = try tmp.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}\n", .{ self.id, method, params });
    if (frame.len > limit) return error.MessageTooLarge;
    if (self.http) |*http| {
        const response = try http.post(frame, self.id == 1);
        defer response.req.destroy();
        var buf: [8192]u8 = undefined;
        const reader = response.req.reader(response.head, &buf);
        if (!response.sse) {
            const body = try reader.allocRemaining(tmp, .limited(budget.*));
            budget.* -= body.len;
            if (response.head.content_length) |len| if (len != body.len) return error.InvalidFrame;
            return try self.parseReply(tmp, body) orelse error.InvalidFrame;
        }
        var events = Http.Events{ .reader = reader, .buffer = &self.buffer, .budget = budget };
        while (true) {
            try self.io.checkCancel();
            if (try self.parseReply(tmp, try events.next())) |result| return result;
        }
    }
    try self.child.stdin.?.writeStreamingAll(self.io, frame);
    while (true) {
        try self.io.checkCancel();
        const line = self.reader.interface.takeDelimiterInclusive('\n') catch |err| switch (err) {
            error.StreamTooLong => return error.MessageTooLarge,
            else => return err,
        };
        if (line.len > budget.*) return error.MessageTooLarge;
        budget.* -= line.len;
        if (try self.parseReply(tmp, line)) |result| return result;
    }
}

fn parseReply(self: *Client, tmp: Allocator, line: []const u8) !?Value {
    const msg = std.json.parseFromSliceLeaky(Value, tmp, line, .{ .allocate = .alloc_always }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidFrame,
    };
    if (!try matches(msg, "jsonrpc", "2.0")) return error.InvalidFrame;
    const obj = msg.object;
    if (obj.get("method")) |notification| {
        if (notification != .string or !std.mem.startsWith(u8, notification.string, "notifications/") or
            obj.contains("id") or obj.contains("result") or obj.contains("error")) return error.InvalidFrame;
        if (obj.contains("params")) _ = try field(msg, "params", .object);
        if (std.mem.eql(u8, notification.string, "notifications/tools/list_changed")) self.list_changed = true;
        return null;
    }
    if ((try field(msg, "id", .integer)).integer != self.id) return error.MismatchedId;
    if (obj.contains("params")) return error.InvalidFrame;
    if (obj.get("error")) |rpc_error| {
        if (obj.contains("result")) return error.InvalidFrame;
        _ = try field(rpc_error, "code", .integer);
        _ = try field(rpc_error, "message", .string);
        return error.ServerError;
    }
    return try field(msg, "result", .object);
}

test "HTTP MCP rejects mixed transports, unsafe endpoints and unrelated credentials before connecting" {
    var config: Config = .{ .tools = &.{"echo"}, .url = "https://example.invalid/mcp", .token_env = "TANIT_MCP_ONE_2" };
    try validate(config);
    try std.testing.expectError(error.InvalidMcpConfig, connectHttp(std.testing.allocator, std.testing.io, config, .{}, "bad\r\nheader"));
    config.argv = &.{"/bin/echo"};
    try std.testing.expectError(error.InvalidMcpConfig, validate(config));
    config.argv = &.{};
    for ([_][]const u8{ "HOME", "TANIT_API_KEY", "TANIT_MCP_", "TANIT_MCP_a", "TANIT_MCP_X=" }) |name| {
        config.token_env = name;
        try std.testing.expectError(error.InvalidMcpConfig, validate(config));
    }
    config.token_env = null;
    for ([_][]const u8{ "http://example.invalid", "https://user@host", "https://host/?key=a", "https://host/#a", "http://localhost.evil" }) |url| {
        config.url = url;
        try std.testing.expectError(error.InvalidMcpConfig, validate(config));
    }
}
