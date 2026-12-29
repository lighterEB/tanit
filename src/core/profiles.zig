const std = @import("std");
const registry = @import("tools/registry.zig");
const workspace = @import("workspace.zig");
const Limits = @import("task.zig").Limits;
const directory = @import("paths.zig").agents_dir;

pub const Profile = struct {
    instructions: []const u8,
    tools: registry.Enabled,
    mcp: bool,
    /// Qualified selectors allowed for explicit selection, never loaded automatically.
    skills: ?[]const []const u8 = null,
    limits: Limits = .{},
};

fn validateName(name: []const u8) !void {
    try workspace.validate(name);
    if (std.mem.findScalar(u8, name, '/') != null) return error.InvalidPath;
}

pub fn pathFor(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    try validateName(name);
    return a.print(directory ++ "/{s}.json", .{name});
}

/// Create missing parents one component at a time, without traversing links.
pub fn ensureDirectory(io: std.Io, home: []const u8) !void {
    if (!std.fs.path.isAbsolute(home)) return error.InvalidPath;
    var dir = try std.Io.Dir.openDirAbsolute(io, home, .{ .follow_symlinks = false });
    defer dir.close(io);
    var parts = std.mem.splitScalar(u8, directory, '/');
    while (parts.next()) |name| {
        dir.createDir(io, name, if (@import("builtin").target.os.tag == .windows) .default_dir else .fromMode(0o700)) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        if ((try dir.statFile(io, name, .{ .follow_symlinks = false })).kind != .directory) return error.InvalidPath;
        const child = try dir.openDir(io, name, .{ .follow_symlinks = false });
        dir.close(io);
        dir = child;
    }
}

// Zig's typed JSON allows byte arrays for strings and quoted numbers for integers.
// Check those tokens explicitly before exposing a profile or writing a definition.
const Config = struct {
    instructions: std.json.Value,
    tools: []const std.json.Value,
    model: std.json.Value = .null,
    enabled: bool = true,
    mcp: bool = false,
    skills: []const std.json.Value = &.{},
    limits: std.json.Value = .{ .object = .empty },
};

pub const Definition = struct { json: std.json.Value, profile: Profile, enabled: bool, model: ?[]const u8 };

pub fn parse(a: std.mem.Allocator, bytes: []const u8) !Definition {
    const json = std.json.parseFromSliceLeaky(std.json.Value, a, bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidProfile,
    };
    const config = std.json.parseFromValueLeaky(Config, a, json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidProfile,
    };
    if (config.instructions != .string or (config.model != .null and config.model != .string)) return error.InvalidProfile;
    var tools: registry.Enabled = .empty;
    for (config.tools) |item| {
        if (item != .string) return error.InvalidProfile;
        const kind = std.meta.stringToEnum(registry.Kind, item.string) orelse return error.InvalidProfile;
        if (tools.contains(kind)) return error.InvalidProfile;
        tools.insert(kind);
    }
    const skills = try a.alloc([]const u8, config.skills.len);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(a);
    for (config.skills, skills) |item, *skill| {
        if (item != .string) return error.InvalidProfile;
        const colon = std.mem.findScalar(u8, item.string, ':') orelse return error.InvalidProfile;
        const scope = item.string[0..colon];
        if (!std.mem.eql(u8, scope, "user") and !std.mem.eql(u8, scope, "project")) return error.InvalidProfile;
        validateName(item.string[colon + 1 ..]) catch return error.InvalidProfile;
        if ((try seen.getOrPut(a, item.string)).found_existing) return error.InvalidProfile;
        skill.* = item.string;
    }
    if (config.limits != .object) return error.InvalidProfile;
    var limits: Limits = .{};
    var fields = config.limits.object.count();
    inline for (comptime std.meta.fieldNames(Limits)) |key| {
        if (config.limits.object.get(key)) |value| {
            if (value != .integer or value.integer <= 0 or value.integer > std.math.maxInt(u32)) return error.InvalidProfile;
            @field(limits, key) = @intCast(value.integer);
            fields -= 1;
        }
    }
    if (fields != 0) return error.InvalidProfile;
    return .{ .json = json, .enabled = config.enabled, .model = if (config.model == .string) config.model.string else null, .profile = .{
        .instructions = config.instructions.string,
        .tools = tools,
        .mcp = config.mcp,
        .skills = if (json.object.contains("skills")) skills else null,
        .limits = limits,
    } };
}

pub fn load(io: std.Io, a: std.mem.Allocator, home: ?[]const u8, name: []const u8, model: []const u8) !Profile {
    const path = try pathFor(a, name);
    const bytes = try workspace.read(io, a, home orelse return error.FileNotFound, path);
    const def = try parse(a, bytes);
    if (!def.enabled) return error.ProfileDisabled;
    if (def.model) |required| if (!std.mem.eql(u8, required, model)) return error.ProfileModelMismatch;
    return def.profile;
}

/// Discover filenames only; validate settings when the profile is selected.
pub fn list(io: std.Io, a: std.mem.Allocator, home: ?[]const u8) ![]const []const u8 {
    const entries = workspace.list(io, a, home orelse return &.{}, directory) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    if (entries.limited) return error.TooManyEntries;
    var names: std.ArrayList([]const u8) = .empty;
    for (entries.items) |entry| {
        if (entry.directory or !std.mem.endsWith(u8, entry.name, ".json")) continue;
        const name = entry.name[0 .. entry.name.len - ".json".len];
        validateName(name) catch continue;
        try names.append(a, name);
    }
    return names.items;
}

test "profile capabilities are explicit and model constraints never redirect" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const home = buf[0..try tmp.dir.realPath(io, &buf)];
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try tmp.dir.createDirPath(io, directory);
    const path = directory ++ "/review.json";
    try tmp.dir.writeFile(io, .{ .sub_path = path, .data =
        \\{"instructions":"检查代码","tools":["read","search"],"model":"M"}
    });
    const profile = try load(io, a, home, "review", "M");
    try std.testing.expectEqualStrings("检查代码", profile.instructions);
    try std.testing.expect(profile.skills == null and std.meta.eql(profile.limits, Limits{}));
    try std.testing.expect(!profile.mcp and profile.tools.count() == 2 and profile.tools.contains(.read) and profile.tools.contains(.search));
    try std.testing.expectError(error.ProfileModelMismatch, load(io, a, home, "review", "m"));
    try std.testing.expectError(error.InvalidPath, load(io, a, home, "sub/review", "M"));
    try tmp.dir.writeFile(io, .{ .sub_path = path, .data =
        \\{"instructions":"检查代码","tools":[],"skills":["project:检查"],"limits":{"operations":2}}
    });
    const limited = try load(io, a, home, "review", "M");
    try std.testing.expectEqualStrings("project:检查", limited.skills.?[0]);
    try std.testing.expectEqual(2, limited.limits.operations.?);
    try tmp.dir.writeFile(io, .{ .sub_path = path, .data =
        \\{"instructions":"检查代码","tools":["read_file"]}
    });
    try std.testing.expectError(error.InvalidProfile, load(io, a, home, "review", "M"));
    try tmp.dir.writeFile(io, .{ .sub_path = path, .data =
        \\{"instructions":"检查代码","tools":[],"enabled":false}
    });
    try std.testing.expectError(error.ProfileDisabled, load(io, a, home, "review", "M"));
}

test "profile discovery and selection do not follow links under HOME" {
    if (@import("builtin").target.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const home = buf[0..try tmp.dir.realPath(io, &buf)];
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try tmp.dir.createDirPath(io, directory);
    try tmp.dir.writeFile(io, .{ .sub_path = directory ++ "/demo.json", .data =
        \\{"instructions":"检查代码","tools":[],"mcp":true}
    });
    try tmp.dir.symLink(io, "demo.json", directory ++ "/alias.json", .{});
    const names = try list(io, a, home);
    try std.testing.expectEqual(1, names.len);
    try std.testing.expectEqualStrings("demo", names[0]);
    try std.testing.expect((try load(io, a, home, names[0], "M")).mcp);
    try std.testing.expectError(error.InvalidPath, load(io, a, home, "alias", "M"));
    try tmp.dir.rename(".config", tmp.dir, "outside", io);
    try tmp.dir.symLink(io, "outside", ".config", .{ .is_directory = true });
    try std.testing.expectError(error.InvalidPath, list(io, a, home));
    try std.testing.expectError(error.InvalidPath, load(io, a, home, "demo", "M"));
}
