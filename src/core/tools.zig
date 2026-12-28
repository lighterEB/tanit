const std = @import("std");
const Call = @import("calls.zig").Call;
const workspace = @import("workspace.zig");
const Allocator = std.mem.Allocator;
const command = @import("command.zig");
const search = @import("search.zig");
const path_field = .{ .type = "string", .description = "Project-relative path with / separators" };
const text_field = .{ .type = "string" };

fn function(comptime name: []const u8, comptime description: []const u8, comptime fields: anytype) @TypeOf(.{
    .type = "function",
    .function = .{ .name = name, .description = description, .parameters = .{ .type = "object", .properties = fields, .required = std.meta.fieldNames(@TypeOf(fields)), .additionalProperties = false } },
}) {
    return .{
        .type = "function",
        .function = .{ .name = name, .description = description, .parameters = .{ .type = "object", .properties = fields, .required = std.meta.fieldNames(@TypeOf(fields)), .additionalProperties = false } },
    };
}

pub const definitions = .{
    function("read_file", "Read a UTF-8 text file in the selected project after approval. Maximum 64 KiB.", .{ .path = path_field }),
    function("search_project", "Find project file names or matching UTF-8 lines by literal substring. Skips hidden paths, links and common dependency directories. Requires approval.", .{ .mode = .{ .type = "string", .@"enum" = .{ "filename", "content" } }, .query = text_field }),
    function("edit_file", "Replace one unique literal substring in the last file read this turn. Requires separate approval.", .{ .path = path_field, .old_text = text_field, .new_text = text_field }),
    function("create_file", "Create a new UTF-8 file in an existing project directory after approval. Never overwrites.", .{ .path = path_field, .content = text_field }),
    function("run_command", if (@import("builtin").os.tag == .windows) "Run one noninteractive cmd.exe command in the project after explicit approval. No background jobs. 60s limit." else "Run one noninteractive /bin/sh command in the project after explicit approval. No background jobs. 60s limit.", .{ .command = text_field }),
};

/// Advertise the same subset across protocols. The host still reviews every
/// request; a schema is not permission to execute a tool.
pub const Catalog = struct {
    read_once: ?[]const u8,

    const Read = struct {
        name: []const u8 = "read_file",
        description: []const u8 = "Read the specified project file exactly once.",
        parameters: struct {
            type: []const u8 = "object",
            properties: struct { path: struct { type: []const u8 = "string", @"enum": [1][]const u8 } },
            required: [1][]const u8 = .{"path"},
            additionalProperties: bool = false,
        },
    };

    pub fn singleRead(path: []const u8) Read {
        return .{ .parameters = .{ .properties = .{ .path = .{ .@"enum" = .{path} } } } };
    }

    pub fn jsonStringify(self: Catalog, out: *std.json.Stringify) !void {
        try out.beginArray();
        if (self.read_once) |path| {
            try out.write(.{ .type = "function", .function = singleRead(path) });
        } else {
            inline for (definitions) |definition| try out.write(definition);
        }
        try out.endArray();
    }
};

pub const Request = struct {
    kind: enum { read, edit, create, command, search },
    path: []const u8 = "",
    script: []const u8 = "",
    lookup: ?search.Query = null,
    before: []const u8 = "",
    after: []const u8 = "",

    pub fn parse(arena: Allocator, call: Call) !Request {
        const f = call.function;
        const options: std.json.ParseOptions = .{ .allocate = .alloc_always };
        if (std.mem.eql(u8, f.name, "search_project")) {
            const q = try std.json.parseFromSliceLeaky(search.Query, arena, f.arguments, options);
            try q.validate();
            return .{ .kind = .search, .lookup = q };
        }
        if (std.mem.eql(u8, f.name, "run_command")) {
            const args = try std.json.parseFromSliceLeaky(struct { command: []const u8 }, arena, f.arguments, options);
            if (args.command.len > 4096 or std.mem.trim(u8, args.command, " ").len == 0) return error.InvalidToolCall;
            var chars = (try std.unicode.Utf8View.init(args.command)).iterator();
            while (chars.nextCodepoint()) |ch| switch (ch) {
                0...31, 127...159, 0x061c, 0x200b...0x200f, 0x2028...0x202e, 0x2066...0x2069, 0xfeff => return error.InvalidToolCall,
                else => {},
            };
            return .{ .kind = .command, .script = args.command };
        }
        const req: Request = if (std.mem.eql(u8, f.name, "read_file")) blk: {
            const args = try std.json.parseFromSliceLeaky(struct { path: []const u8 }, arena, f.arguments, options);
            break :blk .{ .kind = .read, .path = args.path };
        } else if (std.mem.eql(u8, f.name, "edit_file")) blk: {
            const args = try std.json.parseFromSliceLeaky(struct { path: []const u8, old_text: []const u8, new_text: []const u8 }, arena, f.arguments, options);
            break :blk .{ .kind = .edit, .path = args.path, .before = args.old_text, .after = args.new_text };
        } else if (std.mem.eql(u8, f.name, "create_file")) blk: {
            const args = try std.json.parseFromSliceLeaky(struct { path: []const u8, content: []const u8 }, arena, f.arguments, options);
            break :blk .{ .kind = .create, .path = args.path, .after = args.content };
        } else return error.UnknownTool;
        try workspace.validate(req.path);
        if (req.before.len > 65536 or req.after.len > 65536 or std.mem.findScalar(u8, req.after, 0) != null) return error.InvalidToolCall;
        return req;
    }
};

pub const Result = struct {
    status: enum { success, failed, denied, canceled },
    text: []const u8,
};

pub const Context = struct {
    env: command.Environment,
    path: []const u8 = "",
    contents: []const u8 = "",

    fn apply(ctx: *Context, req: Request, io: std.Io, arena: Allocator, root: []const u8) ![]const u8 {
        switch (req.kind) {
            .command => unreachable,
            .search => {
                const results = try search.run(io, arena, root, req.lookup.?, null);
                return results.report(arena);
            },
            .read => {
                ctx.path = "";
                const text = try workspace.read(io, arena, root, req.path);
                ctx.path = req.path;
                ctx.contents = text;
                return text;
            },
            .edit => {
                if (!std.mem.eql(u8, ctx.path, req.path)) return error.ReadRequired;
                const changed = try workspace.replaceOnce(arena, ctx.contents, req.before, req.after);
                try workspace.save(io, arena, root, req.path, ctx.contents, changed);
                ctx.path = "";
                return "已替换一处匹配文本。";
            },
            .create => {
                try workspace.save(io, arena, root, req.path, null, req.after);
                return "已创建文件。";
            },
        }
    }

    pub fn execute(ctx: *Context, req: Request, io: std.Io, arena: Allocator, root: []const u8) !Result {
        if (req.kind == .command) {
            ctx.path = "";
            const output = command.run(io, arena, ctx.env, root, req.script, .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(60) } }) catch |err| return .{ .status = .failed, .text = switch (err) {
                error.OutOfMemory, error.Canceled => return err,
                error.Timeout => "命令超过 60 秒，已请求终止。",
                error.OutputLimit => "命令输出超过 64 KiB，已请求终止。",
                else => "无法启动或读取命令，请检查项目路径与系统权限。",
            } };
            const status = switch (output.term) {
                .exited => |code| try arena.print("退出码：{d}", .{code}),
                else => "命令异常终止",
            };
            const text = try arena.print("{s}\n标准输出：\n{s}\n标准错误：\n{s}", .{ status, printable(output.stdout), printable(output.stderr) });
            return .{ .status = if (output.term.success()) .success else .failed, .text = text };
        }
        const text = ctx.apply(req, io, arena, root) catch |err| return .{ .status = .failed, .text = switch (err) {
            error.OutOfMemory, error.Canceled => return err,
            error.ReadRequired => "请先在本轮读取要修改的文件。",
            error.NoChange, error.NoMatch, error.AmbiguousMatch => "未修改：原文必须非空、唯一匹配且与新文本不同。",
            error.FileChanged => "文件已在读取后发生变化，未覆盖。请重新读取。",
            error.PathAlreadyExists => "文件已存在，未覆盖。",
            error.FileNotFound => "读取失败：文件或目录不存在。",
            error.FileTooBig, error.StreamTooLong => "文件超过 64 KiB。",
            error.BinaryFile => "不是 UTF-8 文本。",
            else => switch (req.kind) {
                .search => "无法搜索项目，请检查目录和访问权限。",
                .read => "读取失败：路径、文件类型或权限不允许。",
                else => "写入失败，请检查路径、文件类型和权限。",
            },
        } };
        return .{ .status = .success, .text = text };
    }
};

fn printable(bytes: []const u8) []const u8 {
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.findScalar(u8, bytes, 0) != null) return "（非 UTF-8 文本，已省略）";
    return bytes;
}
