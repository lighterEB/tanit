//! Model-facing descriptions and capability filtering, never execution authority.
const std = @import("std");
const Catalog = @This();

pub const Kind = enum { read, search, edit, create, command };
pub const Enabled = std.EnumSet(Kind);
const kinds = std.meta.fieldNames(Kind);
pub const Format = enum { chat, responses, anthropic };

read_once: ?[]const u8,
enabled: Enabled = .full,
batch_read: bool = false,

const path_field = .{ .type = "string", .description = "Project-relative path with / separators" };
const text_field = .{ .type = "string" };

const definitions = .{
    .read = .{
        .name = "read_file",
        .description = "Read approved UTF-8 file, max 64 KiB.",
        .fields = .{ .path = path_field },
    },
    .search = .{
        .name = "search_project",
        .description = "Approved literal search. Skips hidden paths, links and dependencies.",
        .fields = .{
            .mode = .{ .type = "string", .@"enum" = .{ "filename", "content" } },
            .query = text_field,
        },
    },
    .edit = .{
        .name = "edit_file",
        .description = "Replace one unique literal in a file read this turn. " ++
            "Read again after an edit or command. Approval required.",
        .fields = .{ .path = path_field, .old_text = text_field, .new_text = text_field },
    },
    .create = .{
        .name = "create_file",
        .description = "Create approved UTF-8 file. Existing parent, no overwrite.",
        .fields = .{ .path = path_field, .content = text_field },
    },
    .command = .{
        .name = "run_command",
        .description = if (@import("builtin").os.tag == .windows)
            "Approved cmd.exe, project cwd, no stdin/background jobs, 60s."
        else
            "Approved /bin/sh, project cwd, no stdin/background jobs, 60s.",
        .fields = .{ .command = text_field },
    },
};

const batch = .{
    .name = "read_files",
    .description = "Read 2-4 independent UTF-8 project files concurrently. " ++
        "Each path requires approval and consumes one operation.",
    .fields = .{ .paths = .{
        .type = "array",
        .items = path_field,
        .minItems = 2,
        .maxItems = 4,
        .uniqueItems = true,
    } },
};

pub fn signature(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, batch.name)) return "read_files(paths)";
    inline for (kinds) |field| {
        const def = @field(definitions, field);
        if (std.mem.eql(u8, name, def.name)) {
            comptime var args: []const u8 = "";
            inline for (comptime std.meta.fieldNames(@TypeOf(def.fields)), 0..) |key, i| {
                args = args ++ (if (i == 0) "" else ", ") ++ key;
            }
            return def.name ++ "(" ++ args ++ ")";
        }
    }
    return null;
}

pub fn jsonStringify(self: Catalog, out: *std.json.Stringify) !void {
    try self.write(out, .chat);
}

pub fn write(self: Catalog, out: *std.json.Stringify, format: Format) !void {
    try out.beginArray();
    if (self.read_once) |path| {
        try emit(out, format, .{
            .name = definitions.read.name,
            .description = "Read the specified project file exactly once.",
            .fields = .{ .path = .{ .type = "string", .@"enum" = [_][]const u8{path} } },
        });
    } else {
        if (self.batch_read and self.enabled.contains(.read)) try emit(out, format, batch);
        inline for (kinds) |field| {
            if (self.enabled.contains(@field(Kind, field))) try emit(out, format, @field(definitions, field));
        }
    }
    try out.endArray();
}

fn emit(out: *std.json.Stringify, format: Format, def: anytype) !void {
    const schema = .{
        .type = "object",
        .properties = def.fields,
        .required = std.meta.fieldNames(@TypeOf(def.fields)),
        .additionalProperties = false,
    };
    const f = .{ .name = def.name, .description = def.description, .parameters = schema };
    switch (format) {
        .chat => try out.write(.{ .type = "function", .function = f }),
        .responses => try out.write(.{
            .type = "function",
            .name = f.name,
            .description = f.description,
            .parameters = schema,
        }),
        .anthropic => try out.write(.{ .name = f.name, .description = f.description, .input_schema = schema }),
    }
}
