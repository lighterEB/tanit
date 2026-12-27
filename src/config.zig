const std = @import("std");
const Config = @import("core/provider.zig").Config;
const Allocator = std.mem.Allocator;
const limit = 1024 * 1024;
const context = @import("core/context.zig");

// The disk schema deliberately has no place for credentials.
const Record = struct {
    endpoint: []const u8,
    model: []const u8,
    bearer: bool = false,
    tools: bool = false,
    include_usage: bool = false,
    context_kib: u16 = context.default_kib,
};
const File = struct {
    endpoint: []const u8,
    model: []const u8,
    bearer: bool = false,
    tools: bool = false,
    include_usage: bool = false,
    context_kib: u16 = context.default_kib,
    others: []const Record = &.{},
};

pub const Profile = struct {
    endpoint: []u8,
    model: []u8,
    key: []u8,
    bearer: bool,
    tools: bool = false,
    include_usage: bool = false,
    context_kib: u16 = context.default_kib,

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
        a.free(p.model);
        a.free(p.endpoint);
    }

    pub fn provider(p: Profile) Config {
        return .{ .endpoint = p.endpoint, .key = if (p.bearer) p.key else "", .requires_key = p.bearer, .tool_model = if (p.tools) p.model else "", .context_kib = p.context_kib, .include_usage = p.include_usage };
    }

    pub fn check(p: Profile) !void {
        _ = try p.provider().validate();
        if (p.model.len == 0) return error.MissingModel;
        if (std.mem.findScalar(u16, &context.choices, p.context_kib) == null) return error.InvalidConfig;
        if (p.endpoint.len > 4096 or p.model.len > 512 or std.mem.findAny(u8, p.model, "\r\n") != null) return error.InvalidConfig;
    }

    fn restore(a: Allocator, r: Record) !Profile {
        var p = try init(a, r.endpoint, r.model, "");
        errdefer p.deinit(a);
        p.context_kib = r.context_kib;
        p.include_usage = r.include_usage;
        try p.check();
        p.bearer = r.bearer;
        p.tools = r.tools;
        return p;
    }

    fn record(p: Profile) Record {
        return .{ .endpoint = p.endpoint, .model = p.model, .bearer = p.bearer, .tools = p.tools, .context_kib = p.context_kib, .include_usage = p.include_usage };
    }
};

pub const Catalog = struct {
    active: Profile,
    others: std.ArrayList(Profile) = .empty,
    temporary: bool = false,

    pub fn deinit(self: *Catalog, a: Allocator) void {
        self.active.deinit(a);
        for (self.others.items) |p| p.deinit(a);
        self.others.deinit(a);
    }

    // A candidate owns independent copies so a failed write never changes live requests.
    pub fn replacing(self: Catalog, a: Allocator, p: Profile, edited: ?usize) !Catalog {
        var next: Catalog = .{ .active = p };
        errdefer {
            for (next.others.items) |item| item.deinit(a);
            next.others.deinit(a);
        }
        try next.others.ensureTotalCapacity(a, self.others.items.len + 1);
        for (0..self.others.items.len + 1) |i| {
            if (edited == i or (i == 0 and self.temporary)) continue;
            const old = if (i == 0) self.active else self.others.items[i - 1];
            if (old.endpoint.len == 0) continue;
            if (std.mem.eql(u8, old.endpoint, p.endpoint) and std.mem.eql(u8, old.model, p.model)) return error.DuplicateProfile;
            var copy = try Profile.init(a, old.endpoint, old.model, old.key);
            copy.bearer = old.bearer;
            copy.tools = old.tools;
            copy.context_kib = old.context_kib;
            copy.include_usage = old.include_usage;
            next.others.appendAssumeCapacity(copy);
        }
        return next;
    }

    pub fn save(self: Catalog, a: Allocator, io: std.Io, path: []const u8) !void {
        if (path.len == 0) return error.NoConfigDirectory;
        const records = try a.alloc(Record, self.others.items.len);
        defer a.free(records);
        for (records, self.others.items) |*r, p| r.* = p.record();
        const p = self.active;
        const bytes = try std.json.Stringify.valueAlloc(a, File{ .endpoint = p.endpoint, .model = p.model, .bearer = p.bearer, .tools = p.tools, .context_kib = p.context_kib, .include_usage = p.include_usage, .others = records }, .{ .whitespace = .indent_2 });
        defer a.free(bytes);
        if (bytes.len > limit) return error.FileTooBig;
        var file = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true, .make_path = true });
        defer file.deinit(io);
        try file.file.writeStreamingAll(io, bytes);
        try file.replace(io);
    }
};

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
    if (path.len == 0) return catalog;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(limit)) catch |err| switch (err) {
        error.FileNotFound => return catalog,
        else => return err,
    };
    defer a.free(bytes);
    const parsed = try std.json.parseFromSlice(File, a, bytes, .{});
    defer parsed.deinit();
    const file = parsed.value;
    try catalog.others.ensureTotalCapacity(a, file.others.len + 1);
    const saved = try Profile.restore(a, .{ .endpoint = file.endpoint, .model = file.model, .bearer = file.bearer, .tools = file.tools, .context_kib = file.context_kib, .include_usage = file.include_usage });
    if (url != null) {
        catalog.others.appendAssumeCapacity(saved);
    } else {
        catalog.active.deinit(a);
        catalog.active = saved;
        if (name) |model| {
            const override = try a.dupe(u8, model);
            a.free(catalog.active.model);
            catalog.active.model = override;
            catalog.active.tools = false;
        }
    }
    for (file.others) |r| catalog.others.appendAssumeCapacity(try Profile.restore(a, r));
    return catalog;
}
