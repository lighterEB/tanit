const std = @import("std");
const Config = @import("core/provider.zig").Config;
pub const Protocol = @import("core/provider.zig").Protocol;
const Network = @import("core/network.zig").Settings;
const Allocator = std.mem.Allocator;
const limit = 1024 * 1024;
const context = @import("core/context.zig");

// Version 1 used the top-level record as the active profile. Version 2 can
// also represent an empty active slot and an ordered list of saved providers.
const Record = struct {
    endpoint: []const u8,
    model: []const u8,
    protocol: Protocol = .chat,
    name: []const u8 = "",
    models: []const []const u8 = &.{},
    bearer: bool = false,
    tools: bool = false,
    include_usage: bool = false,
    context_kib: u16 = context.default_kib,
};
const Route = struct {
    mode: @FieldType(Network, "mode") = .direct,
    host: []const u8 = "",
    port: u16 = 8080,
    bypass: []const u8 = "",
    username: []const u8 = "",
};
const File = struct {
    version: u8 = 1,
    endpoint: []const u8,
    model: []const u8,
    protocol: Protocol = .chat,
    name: []const u8 = "",
    models: []const []const u8 = &.{},
    bearer: bool = false,
    tools: bool = false,
    include_usage: bool = false,
    context_kib: u16 = context.default_kib,
    others: []const Record = &.{},
    network: Route = .{},
};

pub const Profile = struct {
    endpoint: []u8,
    model: []u8,
    protocol: Protocol = .chat,
    name: []const u8 = "",
    models: []const []const u8 = &.{},
    key: []u8,
    bearer: bool,
    tools: bool = false,
    include_usage: bool = false,
    context_kib: u16 = context.default_kib,
    // Borrowed from the owning catalog; all workers join before replacement.
    network: Network = .{},

    pub fn init(a: Allocator, endpoint: []const u8, model: []const u8, key: []const u8) !Profile {
        const url = try a.dupe(u8, endpoint);
        errdefer a.free(url);
        const name = try a.dupe(u8, model);
        errdefer a.free(name);
        return .{ .endpoint = url, .model = name, .key = try a.dupe(u8, key), .bearer = key.len != 0 };
    }

    pub fn deinit(p: Profile, a: Allocator) void {
        std.crypto.secureZero(u8, p.key);
        a.free(p.key);
        for (p.models) |id| a.free(id);
        a.free(p.models);
        a.free(p.model);
        a.free(p.name);
        a.free(p.endpoint);
    }

    pub fn provider(p: Profile) Config {
        return .{ .protocol = p.protocol, .endpoint = p.endpoint, .key = if (p.bearer) p.key else "", .requires_key = p.bearer, .tool_model = if (p.tools) p.model else "", .context_kib = p.context_kib, .include_usage = p.include_usage, .network = p.network };
    }

    pub fn check(p: Profile) !void {
        _ = try p.provider().validate();
        if (p.model.len == 0) return error.MissingModel;
        if (p.name.len > 128 or std.mem.findAny(u8, p.name, "\r\n\x00") != null) return error.InvalidConfig;
        if (std.mem.findScalar(u16, &context.choices, p.context_kib) == null) return error.InvalidConfig;
        if (p.endpoint.len > 4096 or p.model.len > 512 or std.mem.findAny(u8, p.model, "\r\n") != null) return error.InvalidConfig;
    }

    pub fn addModel(p: *Profile, a: Allocator, id: []const u8) !void {
        if (id.len == 0 or id.len > 512 or std.mem.findAny(u8, id, "\r\n") != null) return error.InvalidConfig;
        for (p.models) |item| if (std.mem.eql(u8, item, id)) return;
        if (p.models.len >= 256) return error.TooManyModels;
        const list = try a.alloc([]const u8, p.models.len + 1);
        errdefer a.free(list);
        @memcpy(list[0..p.models.len], p.models);
        list[p.models.len] = try a.dupe(u8, id);
        a.free(p.models);
        p.models = list;
    }

    fn fromRecord(a: Allocator, r: Record, key: []const u8) !Profile {
        var p = try init(a, r.endpoint, r.model, key);
        errdefer p.deinit(a);
        p.context_kib = r.context_kib;
        p.protocol = r.protocol;
        p.name = try a.dupe(u8, r.name);
        p.include_usage = r.include_usage;
        if (p.endpoint.len != 0) {
            try p.check();
            try p.addModel(a, p.model);
            for (r.models) |id| try p.addModel(a, id);
        }
        p.bearer = r.bearer;
        p.tools = r.tools;
        return p;
    }

    fn record(p: Profile) Record {
        return .{ .protocol = p.protocol, .name = p.name, .endpoint = p.endpoint, .model = p.model, .models = p.models, .bearer = p.bearer, .tools = p.tools, .context_kib = p.context_kib, .include_usage = p.include_usage };
    }
};

pub const Catalog = struct {
    active: Profile,
    others: std.ArrayList(Profile) = .empty,
    temporary: bool = false,
    saved_active: bool = false,
    legacy: ?[]u8 = null,
    strings: std.heap.ArenaAllocator.State = .init,

    pub fn deinit(self: *Catalog, a: Allocator) void {
        self.active.deinit(a);
        for (self.others.items) |p| p.deinit(a);
        self.others.deinit(a);
        if (self.legacy) |data| a.free(data);
        const arena = self.strings.promote(a);
        self.active.network.wipeSnapshot();
        arena.deinit();
    }

    pub fn get(self: Catalog, i: usize) Profile {
        return if (i == 0) self.active else self.others.items[i - 1];
    }

    fn setNetwork(self: *Catalog, a: Allocator, value: Network) !void {
        var arena = self.strings.promote(a);
        defer self.strings = arena.state;
        const net = try value.snapshot(arena.allocator());
        self.active.network = net;
        for (self.others.items) |*p| p.network = net;
    }

    // Always return an independent candidate. Saving a new provider never
    // changes the active slot; activation swaps only explicitly selected records.
    pub fn candidate(self: Catalog, a: Allocator, edited: ?usize, replacement: ?Profile, activate: bool, route: Network) !Catalog {
        var next: Catalog = .{ .active = try Profile.init(a, self.active.endpoint, self.active.model, self.active.key), .temporary = self.temporary, .saved_active = self.saved_active };
        errdefer next.deinit(a);
        next.active.bearer = self.active.bearer;
        next.active.protocol = self.active.protocol;
        next.active.name = try a.dupe(u8, self.active.name);
        next.active.tools = self.active.tools;
        next.active.context_kib = self.active.context_kib;
        next.active.include_usage = self.active.include_usage;
        for (self.active.models) |id| try next.active.addModel(a, id);
        if (self.legacy) |data| next.legacy = try a.dupe(u8, data);
        try next.others.ensureTotalCapacity(a, self.others.items.len + 1);
        for (self.others.items) |p| next.others.appendAssumeCapacity(try Profile.fromRecord(a, p.record(), p.key));
        if (replacement) |p| {
            const copy = try Profile.fromRecord(a, p.record(), p.key);
            if (edited) |idx| {
                const dest = if (idx == 0) &next.active else &next.others.items[idx - 1];
                dest.deinit(a);
                dest.* = copy;
            } else next.others.appendAssumeCapacity(copy);
        }
        if (activate) {
            const idx = edited orelse return error.InvalidConfig;
            if (idx == 0) return error.InvalidConfig;
            try next.get(idx).check();
            const selected = next.others.orderedRemove(idx - 1);
            if (next.temporary or next.active.endpoint.len == 0) next.active.deinit(a) else next.others.appendAssumeCapacity(next.active);
            next.active = selected;
            next.temporary = false;
            next.saved_active = false;
        }
        try next.setNetwork(a, route);
        return next;
    }

    pub fn save(self: Catalog, a: Allocator, io: std.Io, path: []const u8) !void {
        if (path.len == 0) return error.NoConfigDirectory;
        const skip: usize = @intFromBool(self.temporary and self.saved_active);
        const records = try a.alloc(Record, self.others.items.len - skip);
        defer a.free(records);
        for (records, self.others.items[skip..]) |*r, p| r.* = p.record();
        const p: Record = if (!self.temporary) self.active.record() else if (self.saved_active) self.others.items[0].record() else .{ .endpoint = "", .model = "" };
        const n = self.active.network;
        const bytes = try std.json.Stringify.valueAlloc(a, File{ .version = 2, .protocol = p.protocol, .name = p.name, .endpoint = p.endpoint, .model = p.model, .models = p.models, .bearer = p.bearer, .tools = p.tools, .context_kib = p.context_kib, .include_usage = p.include_usage, .others = records, .network = .{ .mode = n.mode, .host = n.host, .port = n.port, .bypass = n.bypass, .username = n.username } }, .{ .whitespace = .indent_2 });
        defer a.free(bytes);
        if (bytes.len > limit) return error.FileTooBig;
        if (self.legacy) |data| {
            const current = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(limit));
            defer a.free(current);
            if (!std.mem.eql(u8, data, current)) return error.FileChanged;
            const backup = try a.print("{s}.v1", .{path});
            defer a.free(backup);
            publish(io, backup, data, false) catch |err| switch (err) {
                error.PathAlreadyExists => {
                    const existing = try std.Io.Dir.cwd().readFileAlloc(io, backup, a, .limited(limit));
                    defer a.free(existing);
                    if (!std.mem.eql(u8, existing, data)) return error.BackupConflict;
                },
                else => return err,
            };
        }
        try publish(io, path, bytes, true);
    }
};

fn publish(io: std.Io, path: []const u8, data: []const u8, replace: bool) !void {
    var file = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = replace, .make_path = true, .permissions = if (@import("builtin").os.tag == .windows) .default_file else .fromMode(0o600) });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, data);
    try file.file.sync(io);
    if (replace) try file.replace(io) else try file.link(io);
}

pub fn location(a: Allocator, env: *const std.process.Environ.Map) ![]u8 {
    const win = @import("builtin").os.tag == .windows;
    const base = env.get(if (win) "APPDATA" else "HOME") orelse return a.dupe(u8, "");
    if (!std.fs.path.isAbsolute(base)) return a.dupe(u8, "");
    return std.fs.path.join(a, &.{ base, if (win) "Tanit" else "Library/Application Support/Tanit", "settings.json" });
}

pub fn load(a: Allocator, io: std.Io, path: []const u8, env: *const std.process.Environ.Map) !Catalog {
    const url = env.get("TANIT_ENDPOINT");
    const name = env.get("TANIT_MODEL");
    const key = if (url != null) env.get("TANIT_API_KEY") orelse "" else "";
    var catalog: Catalog = .{ .active = try Profile.init(a, url orelse "", name orelse "", key), .temporary = url != null };
    errdefer catalog.deinit(a);
    if (url != null) {
        if (env.get("TANIT_PROTOCOL")) |wire| catalog.active.protocol = std.meta.stringToEnum(Protocol, wire) orelse return error.InvalidConfig;
    }
    if (path.len == 0) return catalog;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(limit)) catch |err| switch (err) {
        error.FileNotFound => return catalog,
        else => return err,
    };
    defer a.free(bytes);
    const parsed = try std.json.parseFromSlice(File, a, bytes, .{});
    defer parsed.deinit();
    const file = parsed.value;
    if (file.version != 1 and file.version != 2) return error.InvalidConfig;
    if (file.version == 1) catalog.legacy = try a.dupe(u8, bytes);
    try catalog.others.ensureTotalCapacity(a, file.others.len + 1);
    if (file.endpoint.len != 0) {
        const saved = try Profile.fromRecord(a, .{ .protocol = file.protocol, .name = file.name, .endpoint = file.endpoint, .model = file.model, .models = file.models, .bearer = file.bearer, .tools = file.tools, .context_kib = file.context_kib, .include_usage = file.include_usage }, "");
        if (url != null) {
            catalog.saved_active = true;
            catalog.others.appendAssumeCapacity(saved);
        } else {
            catalog.active.deinit(a);
            catalog.active = saved;
        }
    } else if (file.version == 1 or file.model.len != 0) return error.InvalidConfig;
    for (file.others) |r| {
        if (r.endpoint.len == 0) return error.InvalidConfig;
        catalog.others.appendAssumeCapacity(try Profile.fromRecord(a, r, ""));
    }
    const n = file.network;
    try catalog.setNetwork(a, .{ .mode = n.mode, .host = n.host, .port = n.port, .bypass = n.bypass, .username = n.username });
    return catalog;
}
