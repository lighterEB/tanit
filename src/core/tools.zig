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

pub const Kind = enum { read, search, edit, create, command };
pub const Enabled = std.EnumSet(Kind);

pub fn signature(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "read_files")) return "read_files(paths)";
    inline for (definitions) |def| {
        if (std.mem.eql(u8, name, def.function.name)) {
            comptime var args: []const u8 = "";
            inline for (def.function.parameters.required, 0..) |key, i| args = args ++ (if (i == 0) "" else ", ") ++ key;
            return def.function.name ++ "(" ++ args ++ ")";
        }
    }
    return null;
}

pub const definitions = .{
    function("read_file", "Read approved UTF-8 file, max 64 KiB.", .{ .path = path_field }),
    function("search_project", "Approved literal search. Skips hidden paths, links and dependencies.", .{ .mode = .{ .type = "string", .@"enum" = .{ "filename", "content" } }, .query = text_field }),
    function("edit_file", "Replace one unique literal in a file read this turn. Read again after an edit or command. Approval required.", .{ .path = path_field, .old_text = text_field, .new_text = text_field }),
    function("create_file", "Create approved UTF-8 file. Existing parent, no overwrite.", .{ .path = path_field, .content = text_field }),
    function("run_command", if (@import("builtin").os.tag == .windows) "Approved cmd.exe, project cwd, no stdin/background jobs, 60s." else "Approved /bin/sh, project cwd, no stdin/background jobs, 60s.", .{ .command = text_field }),
};

pub const read_files = function("read_files", "Read 2-4 independent UTF-8 project files concurrently. Each path requires approval and consumes one operation.", .{ .paths = .{ .type = "array", .items = path_field, .minItems = 2, .maxItems = 4, .uniqueItems = true } });

/// Advertise the same subset across protocols. A schema is not permission to execute a tool.
pub const Catalog = struct {
    read_once: ?[]const u8,
    enabled: Enabled = .full,
    batch_read: bool = false,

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
            if (self.batch_read) try out.write(read_files);
            inline for (definitions, 0..) |definition, i| {
                if (self.enabled.contains(@fromBackingInt(i))) try out.write(definition);
            }
        }
        try out.endArray();
    }
};

pub const Request = struct {
    kind: Kind,
    batch: ?*const @import("read_batch.zig") = null,
    path: []const u8 = "",
    script: []const u8 = "",
    lookup: ?search.Query = null,
    before: []const u8 = "",
    after: []const u8 = "",

    pub fn parse(arena: Allocator, call: Call) !Request {
        const f = call.function;
        const options: std.json.ParseOptions = .{ .allocate = .alloc_always };
        if (std.mem.eql(u8, f.name, "read_files")) {
            const args = try std.json.parseFromSliceLeaky(struct { paths: []const []const u8 }, arena, f.arguments, options);
            if (args.paths.len < 2) return error.InvalidToolCall;
            const batch = try arena.create(@import("read_batch.zig"));
            batch.* = .{};
            for (args.paths) |path| try batch.add(path);
            return .{ .kind = .read, .batch = batch };
        }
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
    // Keys and contents borrow the turn arena. A command may change any path.
    reads: std.StringHashMapUnmanaged([]const u8) = .empty,

    fn apply(ctx: *Context, req: Request, io: std.Io, arena: Allocator, root: []const u8) ![]const u8 {
        switch (req.kind) {
            .command => unreachable,
            .search => {
                const results = try search.run(io, arena, root, req.lookup.?, null);
                return results.report(arena);
            },
            .read => {
                if (req.batch) |batch| {
                    for (batch.paths[0..batch.count]) |path| _ = ctx.reads.remove(path);
                    const files = try batch.read(io, arena, root);
                    for (files) |file| try ctx.reads.put(arena, file.path, file.text);
                    return std.json.Stringify.valueAlloc(arena, files, .{});
                }
                _ = ctx.reads.remove(req.path);
                const text = try workspace.read(io, arena, root, req.path);
                try ctx.reads.put(arena, req.path, text);
                return text;
            },
            .edit => {
                const baseline = ctx.reads.get(req.path) orelse return error.ReadRequired;
                const changed = try workspace.replaceOnce(arena, baseline, req.before, req.after);
                const offset = std.mem.find(u8, baseline, req.before).?;
                const line = 1 + std.mem.countScalar(u8, baseline[0..offset], '\n');
                const receipt = try arena.print("第 {d} 行起，已替换一处：\n- {s}\n+ {s}", .{ line, try excerpt(arena, req.before, 768), try excerpt(arena, req.after, 768) });
                _ = ctx.reads.remove(req.path);
                try workspace.save(io, arena, root, req.path, baseline, changed);
                return receipt;
            },
            .create => {
                try workspace.save(io, arena, root, req.path, null, req.after);
                return "已创建文件。";
            },
        }
    }

    pub fn execute(ctx: *Context, req: Request, io: std.Io, arena: Allocator, root: []const u8) !Result {
        if (req.kind == .command) {
            ctx.reads.clearRetainingCapacity();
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
            const text = try arena.print("{s}\n标准输出：\n{s}\n标准错误：\n{s}", .{ status, try printable(arena, output.stdout), try printable(arena, output.stderr) });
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

// Allocate only on truncation or carriage-return progress output.
fn excerpt(a: Allocator, bytes: []const u8, limit: usize) ![]const u8 {
    if (bytes.len <= limit) return bytes;
    var head = limit / 3;
    var tail = bytes.len - (limit - head);
    if (std.mem.findScalarLast(u8, bytes[head / 2 .. head], '\n')) |i| head = head / 2 + i + 1;
    if (std.mem.findScalar(u8, bytes[tail .. tail + limit / 3], '\n')) |i| tail += i + 1;
    while (bytes[head] & 0xc0 == 0x80) head -= 1;
    while (bytes[tail] & 0xc0 == 0x80) tail += 1;
    return a.print("{s}\n… 已省略 {d} 字节 …\n{s}", .{ bytes[0..head], tail - head, bytes[tail..] });
}

fn printable(a: Allocator, bytes: []const u8) ![]const u8 {
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.findScalar(u8, bytes, 0) != null) return "（非 UTF-8 文本，已省略）";
    if (std.mem.findScalar(u8, bytes, '\r') == null) return excerpt(a, bytes, 6144);
    var clean = try std.ArrayList(u8).initCapacity(a, bytes.len);
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const start = if (std.mem.findScalarLast(u8, line, '\r')) |i| i + 1 else 0;
        clean.appendSliceAssumeCapacity(line[start..]);
        if (lines.index != null) clean.appendAssumeCapacity('\n');
    }
    return excerpt(a, clean.items, 6144);
}
