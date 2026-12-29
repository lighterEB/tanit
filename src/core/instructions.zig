const std = @import("std");
const workspace = @import("workspace.zig");
const Allocator = std.mem.Allocator;
pub const skills_dir = ".agents/skills";

pub const Source = struct {
    name: []const u8,
    path: []const u8,
};

pub const Catalog = struct {
    sources: []const Source,
    partial: bool = false,
    limited: bool = false,
};

const project_docs = [_]Source{
    .{ .name = "项目指令", .path = "AGENTS.md" },
    .{ .name = "设计规范", .path = "DESIGN.md" },
};

// Inspect names and file types only. The UI loads the selected document separately.
pub fn discover(io: std.Io, arena: Allocator, root: []const u8, stop: *const std.Io.Event) !Catalog {
    return discoverAt(io, arena, root, stop, skills_dir, true);
}

pub fn discoverAt(io: std.Io, arena: Allocator, root: []const u8, stop: *const std.Io.Event, directory: []const u8, include_docs: bool) !Catalog {
    var sources: std.ArrayList(Source) = .empty;
    if (include_docs) for (project_docs) |doc| {
        if (try workspace.isRegularFile(io, root, doc.path)) try sources.append(arena, doc);
    };
    const listing = workspace.list(io, arena, root, directory) catch |err| switch (err) {
        error.FileNotFound => return .{ .sources = sources.items },
        error.InvalidPath, error.AccessDenied, error.PermissionDenied => return .{ .sources = sources.items, .partial = true },
        else => return err,
    };
    var partial = listing.limited or listing.skipped != 0;
    for (listing.items) |item| {
        if (stop.isSet()) return error.Canceled;
        if (!item.directory or item.name[0] == '.') continue;
        const path = try arena.print("{s}/{s}/SKILL.md", .{ directory, item.name });
        const regular = workspace.isRegularFile(io, root, path) catch |err| switch (err) {
            error.Canceled => return err,
            else => {
                partial = true;
                continue;
            },
        };
        if (regular) {
            try sources.append(arena, .{ .name = item.name, .path = path });
        } else partial = true;
    }
    return .{ .sources = sources.items, .partial = partial, .limited = listing.limited };
}

pub fn draftBlock(a: Allocator, path: []const u8, text: []const u8, has_draft: bool) ![]const u8 {
    const kind = for (project_docs) |doc| {
        if (std.mem.eql(u8, path, doc.path)) break doc.name;
    } else "项目技能";
    return a.print("{s}【{s}：{s}】\n{s}\n【结束】\n", .{ if (has_draft) "\n\n" else "", kind, path, text });
}
