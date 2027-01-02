const std = @import("std");
const Call = @import("calls.zig").Call;
const workspace = @import("workspace.zig");
const Allocator = std.mem.Allocator;
const command = @import("command.zig");
const search = @import("search.zig");
const multi = @import("tools/edits.zig");
pub const Edit = multi.Edit;
pub const Catalog = @import("tools/catalog.zig");
const Variant = @import("tools/registry.zig").Variant;
pub const Kind = Catalog.Kind;
pub const Enabled = Catalog.Enabled;
pub const signature = Catalog.signature;

pub const LineRange = struct {
    start_line: usize,
    end_line: usize,

    fn read(range: LineRange, io: std.Io, arena: Allocator, root: []const u8, path: []const u8) ![]const u8 {
        const text = try workspace.readForRange(io, std.heap.page_allocator, root, path);
        defer std.heap.page_allocator.free(text);
        var total: usize = 0;
        var offset: usize = 0;
        var start: usize = 0;
        var end = text.len;
        while (offset < text.len) {
            total += 1;
            if (total == range.start_line) start = offset;
            offset = if (std.mem.findScalarPos(u8, text, offset, '\n')) |i| i + 1 else text.len;
            if (total == range.end_line) end = offset;
        }
        if (range.start_line > total) return error.StartPastEnd;
        if (end - start > 65536) return error.RangeTooBig;
        return arena.print("第 {d}–{d} 行，共 {d} 行\n{s}", .{
            range.start_line, @min(range.end_line, total), total, text[start..end],
        });
    }
};

// Distinguish omitted bounds from explicit null and reject quoted numbers.
const LineNumber = struct {
    value: usize = 0,

    pub fn jsonParse(_: Allocator, source: anytype, _: std.json.ParseOptions) !LineNumber {
        const token = try source.next();
        if (token != .number) return error.UnexpectedToken;
        const n = std.fmt.parseInt(usize, token.number, 10) catch return error.UnexpectedToken;
        if (n == 0) return error.UnexpectedToken;
        return .{ .value = n };
    }
};

fn checkDepth(value: std.json.Value, depth: u8) error{InvalidToolCall}!void {
    if (depth == 0) return error.InvalidToolCall;
    switch (value) {
        .object => |obj| for (obj.values()) |item| try checkDepth(item, depth - 1),
        .array => |arr| for (arr.items) |item| try checkDepth(item, depth - 1),
        else => {},
    }
}

pub const Request = struct {
    kind: Kind,
    web: ?@import("web.zig").Action = null,
    batch: ?*const @import("read_batch.zig") = null,
    range: ?LineRange = null,
    path: []const u8 = "",
    script: []const u8 = "",
    lookup: ?search.Query = null,
    before: []const u8 = "",
    after: []const u8 = "",
    edits: ?[]const Edit = null,
    process: ?enum { start, status, output, wait, stop } = null,
    process_id: ?usize = null,
    external: ?struct { name: []const u8, arguments: []const u8 } = null,
    directory: bool = false,
    js: ?@import("js_worker.zig").Script = null,
    program: ?command.Program = null,

    pub fn updated(req: Request, a: Allocator, original: []const u8) ![]const u8 {
        if (req.kind != .edit) return error.InvalidToolCall;
        if (req.edits) |items| return multi.replace(a, original, items);
        return workspace.replaceOnce(a, original, req.before, req.after);
    }

    fn editReceipt(req: Request, arena: Allocator, baseline: []const u8) ![]const u8 {
        if (req.edits) |items| return multi.receipt(arena, baseline, items);
        const offset = std.mem.find(u8, baseline, req.before).?;
        const line = 1 + std.mem.countScalar(u8, baseline[0..offset], '\n');
        return arena.print("第 {d} 行起，已替换一处：\n- {s}\n+ {s}", .{
            line,
            try excerpt(arena, req.before, 768),
            try excerpt(arena, req.after, 768),
        });
    }

    pub fn parse(arena: Allocator, call: Call) !Request {
        const variant = Variant.lookup(call.function.name) orelse return error.UnknownTool;
        return parseArgs(arena, variant, call.function.arguments);
    }

    pub fn parseArgs(arena: Allocator, variant: Variant, arguments: []const u8) !Request {
        const kind = variant.kind();
        const options: std.json.ParseOptions = .{ .allocate = .alloc_always };
        const req: Request = switch (variant) {
            .web_search, .web_fetch => {
                const action = try @import("web.zig").Action.parse(arena, variant == .web_search, arguments);
                return .{ .kind = .web, .web = action };
            },
            .get_current_time => {
                _ = try std.json.parseFromSliceLeaky(struct {}, arena, arguments, options);
                return .{ .kind = .clock };
            },
            .read_files => {
                const Batch = struct { paths: []const []const u8 };
                const args = try std.json.parseFromSliceLeaky(Batch, arena, arguments, options);
                if (args.paths.len < 2) return error.InvalidToolCall;
                const batch = try arena.create(@import("read_batch.zig"));
                batch.* = .{};
                for (args.paths) |path| try batch.add(path);
                return .{ .kind = kind, .batch = batch };
            },
            .search_project => {
                const q = try std.json.parseFromSliceLeaky(search.Query, arena, arguments, options);
                try q.validate();
                return .{ .kind = kind, .lookup = q };
            },
            .mcp_call => {
                if (arguments.len > 16384) return error.InvalidToolCall;
                const Args = struct { name: []const u8, arguments: std.json.Value };
                const args = try std.json.parseFromSliceLeaky(Args, arena, arguments, options);
                if (args.arguments != .object or args.name.len == 0) return error.InvalidToolCall;
                try checkDepth(args.arguments, 32);
                return .{ .kind = kind, .external = .{
                    .name = args.name,
                    .arguments = try std.json.Stringify.valueAlloc(arena, args.arguments, .{}),
                } };
            },
            .manage_process => {
                const Args = struct { id: LineNumber, action: enum { status, output, wait, stop } };
                const args = try std.json.parseFromSliceLeaky(Args, arena, arguments, options);
                return .{ .kind = kind, .process_id = args.id.value, .process = switch (args.action) {
                    .status => .status,
                    .output => .output,
                    .wait => .wait,
                    .stop => .stop,
                } };
            },
            .run_command, .start_process => {
                const args = try std.json.parseFromSliceLeaky(struct { command: []const u8 }, arena, arguments, options);
                if (args.command.len > 4096 or std.mem.trim(u8, args.command, " \t\n").len == 0) return error.InvalidToolCall;
                var chars = (try std.unicode.Utf8View.init(args.command)).iterator();
                while (chars.nextCodepoint()) |ch| switch (ch) {
                    // Newlines and tabs are valid shell script separators.
                    // Reject the remaining control characters that can hide
                    // content or corrupt the command record.
                    0...8,
                    11...31,
                    127...159,
                    0x061c,
                    0x200b...0x200f,
                    0x2028...0x202e,
                    0x2066...0x2069,
                    0xfeff,
                    => return error.InvalidToolCall,
                    else => {},
                };
                return .{ .kind = kind, .script = args.command, .process = if (variant == .start_process) .start else null };
            },
            .run_js => {
                const script = try std.json.parseFromSliceLeaky(@import("js_worker.zig").Script, arena, arguments, options);
                if (script.code.len > 65536 or script.read_files.len > @import("js_worker.zig").max_files or std.mem.trim(u8, script.code, " \t\r\n").len == 0 or std.mem.findScalar(u8, script.code, 0) != null) return error.InvalidToolCall;
                for (script.read_files, 0..) |path, i| {
                    try workspace.validate(path);
                    for (script.read_files[0..i]) |prev| if (std.mem.eql(u8, path, prev)) return error.InvalidToolCall;
                }
                return .{ .kind = kind, .js = script };
            },
            .run_program => {
                const Args = struct { program: []const u8, arguments: []const []const u8 = &.{} };
                const args = try std.json.parseFromSliceLeaky(Args, arena, arguments, options);
                if (args.program.len == 0 or args.program.len > 256 or args.arguments.len > 128) return error.InvalidToolCall;
                if (arguments.len > 16384 or (@import("builtin").os.tag == .windows and
                    (std.ascii.endsWithIgnoreCase(args.program, ".bat") or std.ascii.endsWithIgnoreCase(args.program, ".cmd")))) return error.InvalidToolCall;
                for (0..args.arguments.len + 1) |i| {
                    const value = if (i == 0) args.program else args.arguments[i - 1];
                    if (value.len > 4096 or std.mem.findScalar(u8, value, 0) != null) return error.InvalidToolCall;
                    var chars = (try std.unicode.Utf8View.init(value)).iterator();
                    while (chars.nextCodepoint()) |ch| switch (ch) {
                        0...31, 127...159, 0x061c, 0x200b...0x200f, 0x2028...0x202e, 0x2066...0x2069, 0xfeff => return error.InvalidToolCall,
                        else => {},
                    };
                }
                return .{ .kind = kind, .script = try std.json.Stringify.valueAlloc(arena, args, .{}), .program = .{ .name = args.program, .arguments = args.arguments } };
            },
            .read_file => blk: {
                const Read = struct { path: []const u8, start_line: LineNumber = .{}, end_line: LineNumber = .{} };
                const args = try std.json.parseFromSliceLeaky(Read, arena, arguments, options);
                const start = args.start_line.value;
                const end = args.end_line.value;
                if (start > end or (start == 0 and end != 0)) return error.InvalidToolCall;
                break :blk .{
                    .kind = kind,
                    .path = args.path,
                    .range = if (start == 0) null else .{ .start_line = start, .end_line = end },
                };
            },
            .list_dir => blk: {
                const args = try std.json.parseFromSliceLeaky(struct { path: []const u8 = "" }, arena, arguments, options);
                if (args.path.len != 0 and !std.mem.eql(u8, args.path, ".")) try workspace.validate(args.path);
                break :blk .{ .kind = kind, .path = if (args.path.len == 0) "." else args.path, .directory = true };
            },
            .edit_file => blk: {
                const Single = struct { path: []const u8, old_text: []const u8, new_text: []const u8 };
                const args = try std.json.parseFromSliceLeaky(Single, arena, arguments, options);
                break :blk .{ .kind = kind, .path = args.path, .before = args.old_text, .after = args.new_text };
            },
            .edit_file_many => blk: {
                const Many = struct { path: []const u8, edits: []const Edit };
                const args = try std.json.parseFromSliceLeaky(Many, arena, arguments, options);
                try multi.validate(args.edits);
                break :blk .{ .kind = kind, .path = args.path, .edits = args.edits };
            },
            .create_file => blk: {
                const Create = struct { path: []const u8, content: []const u8 };
                const args = try std.json.parseFromSliceLeaky(Create, arena, arguments, options);
                break :blk .{ .kind = kind, .path = args.path, .after = args.content };
            },
        };
        if (!req.directory) try workspace.validate(req.path);
        if (req.before.len > 65536 or req.after.len > 65536) return error.InvalidToolCall;
        if (std.mem.findScalar(u8, req.after, 0) != null) return error.InvalidToolCall;
        return req;
    }

    // Compare parsed arguments independently of call IDs and JSON formatting.
    pub fn eql(a: Request, b: Request) bool {
        if (a.kind != b.kind or a.directory != b.directory or !std.mem.eql(u8, a.path, b.path)) return false;
        if (a.external) |left| {
            const right = b.external orelse return false;
            return std.mem.eql(u8, left.name, right.name) and std.mem.eql(u8, left.arguments, right.arguments);
        }
        if (b.external != null) return false;
        if ((a.program == null) != (b.program == null)) return false;
        switch (a.kind) {
            .web => return a.web.?.search == b.web.?.search and std.mem.eql(u8, a.web.?.text, b.web.?.text),
            .js => {
                const l = a.js.?;
                const r = b.js.?;
                if (!std.mem.eql(u8, l.code, r.code) or l.read_files.len != r.read_files.len) return false;
                for (l.read_files, r.read_files) |x, y| if (!std.mem.eql(u8, x, y)) return false;
                return true;
            },
            .clock => return true,
            .command => return a.process == b.process and a.process_id == b.process_id and
                std.mem.eql(u8, a.script, b.script),
            .search => return a.lookup.?.eql(b.lookup.?),
            .read => {
                if (!std.meta.eql(a.range, b.range)) return false;
                const left = a.batch orelse return b.batch == null;
                const right = b.batch orelse return false;
                if (left.count != right.count) return false;
                for (0..left.count) |i| if (!std.mem.eql(u8, left.paths[i], right.paths[i])) return false;
                return true;
            },
            .edit => {
                const left = a.edits orelse return b.edits == null and std.mem.eql(u8, a.before, b.before) and std.mem.eql(u8, a.after, b.after);
                const right = b.edits orelse return false;
                if (left.len != right.len) return false;
                for (left, right) |l, r| {
                    if (!std.mem.eql(u8, l.old_text, r.old_text) or !std.mem.eql(u8, l.new_text, r.new_text)) return false;
                }
                return true;
            },
            .create => return std.mem.eql(u8, a.after, b.after),
        }
    }
};

pub const Result = struct {
    invalid_arguments: ?bool = null,
    uncertain: ?bool = null,

    web_failure: ?@import("web.zig").Failure = null,
    status: enum { success, failed, denied, canceled },
    text: []const u8,

    pub fn invalidArguments(self: Result) bool {
        return self.status == .failed and (self.invalid_arguments == true or
            std.mem.startsWith(u8, self.text, "No action was performed. Correct the argument names and types for "));
    }
};

test "run_command accepts multiline shell scripts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const script = "python3 -c \"\nfor i in range(2):\n\tprint(i)\n\"";
    const args = try std.json.Stringify.valueAlloc(a, .{ .command = script }, .{});
    try std.testing.expectEqualStrings(script, (try Request.parseArgs(a, .run_command, args)).script);
    for ([_][]const u8{ " \n\t", "echo a\rb", "echo \x1b[2J" }) |invalid| {
        const input = try std.json.Stringify.valueAlloc(a, .{ .command = invalid }, .{});
        try std.testing.expectError(error.InvalidToolCall, Request.parseArgs(a, .run_command, input));
    }
}

pub const Context = struct {
    env: command.Environment,
    web: @import("web.zig").Service = .{},
    command_timeout: u16 = 60,
    manager: ?*@import("command/manager.zig") = null,
    mcp: ?*@import("mcp.zig") = null,
    task_id: usize = 0,
    exited_one: bool = false,
    // Keys and contents borrow the turn arena. A command may change any path.
    reads: std.StringHashMapUnmanaged([]const u8) = .empty,

    fn apply(ctx: *Context, req: Request, io: std.Io, arena: Allocator, root: []const u8) ![]const u8 {
        switch (req.kind) {
            .command, .clock, .web, .js => unreachable,
            .search => {
                const results = try search.run(io, arena, root, req.lookup.?, null);
                return results.report(arena);
            },
            .read => {
                if (req.directory) {
                    var listing = try workspace.list(io, arena, root, if (std.mem.eql(u8, req.path, ".")) "" else req.path);
                    while (true) {
                        const json = try std.json.Stringify.valueAlloc(arena, listing, .{});
                        if (json.len <= 65536) return json;
                        listing.items = listing.items[0 .. listing.items.len / 2];
                        listing.limited = true;
                    }
                }
                if (req.batch) |batch| {
                    for (batch.paths[0..batch.count]) |path| _ = ctx.reads.remove(path);
                    const files = try batch.read(io, arena, root);
                    for (files) |file| try ctx.reads.put(arena, file.path, file.text);
                    return std.json.Stringify.valueAlloc(arena, files, .{});
                }

                _ = ctx.reads.remove(req.path);
                if (req.range) |range| return range.read(io, arena, root, req.path);
                const text = try workspace.read(io, arena, root, req.path);
                try ctx.reads.put(arena, req.path, text);
                return text;
            },
            .edit => {
                const baseline = ctx.reads.get(req.path) orelse return error.ReadRequired;
                const changed = try req.updated(arena, baseline);
                const receipt = try req.editReceipt(arena, baseline);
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
        if (req.js) |script| return @import("js_worker.zig").run(io, arena, root, script) catch |err| switch (err) {
            error.OutOfMemory, error.Canceled => return err,
            error.Timeout => .{ .status = .failed, .text = "JavaScript exceeded 5 seconds." },
            error.FileTooBig, error.StreamTooLong => .{ .status = .failed, .text = "Snapshots exceed 8 MiB." },
            error.InvalidPath, error.FileNotFound, error.AccessDenied, error.InvalidProject => .{ .status = .failed, .text = "Cannot read the requested project snapshots." },
            else => .{ .status = .failed, .text = "JavaScript worker failed." },
        };
        if (req.web) |action| return ctx.web.execute(io, arena, action);
        if (req.kind == .clock) {
            const now = @import("local_time.zig").now() orelse return .{ .status = .failed, .text = "无法读取本机时间。" };
            return .{ .status = .success, .text = try now.text(arena) };
        }
        if (req.external) |external| {
            ctx.reads.clearRetainingCapacity();
            const client = ctx.mcp orelse return error.ToolDenied;
            const result = client.call(arena, external.name, external.arguments) catch |err| switch (err) {
                error.Canceled, error.OutOfMemory => return err,
                else => return .{ .status = .failed, .uncertain = true, .text = "本地服务调用失败，结果未确认。请核对后再继续。" },
            };
            return .{ .status = if (result.failed) .failed else .success, .text = result.text };
        }
        if (req.process != null) {
            ctx.reads.clearRetainingCapacity();
            return @import("tools/process.zig").execute(ctx, req, arena);
        }
        if (req.kind == .command) {
            ctx.reads.clearRetainingCapacity();
            ctx.exited_one = false;
            const timeout: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(ctx.command_timeout) } };
            const output = command.runWithProgram(io, arena, ctx.env, root, req.script, req.program, timeout) catch |err| return .{
                .uncertain = if (err == error.Timeout or err == error.CommandUnconfirmed) true else null,
                .status = .failed,
                .text = switch (err) {
                    error.OutOfMemory, error.Canceled => return err,
                    error.CommandUnconfirmed => "无法确认命令结果，请检查实际变更。",
                    error.Timeout => try arena.print("命令超过 {d} 秒，已请求终止。", .{ctx.command_timeout}),
                    else => "无法启动或读取命令，请检查项目路径与系统权限。",
                },
            };
            ctx.exited_one = output.term == .exited and output.term.exited == 1;
            const status = switch (output.term) {
                .exited => |code| try arena.print("退出码：{d}", .{code}),
                else => "命令异常终止",
            };
            const text = try arena.print("{s}\n标准输出：\n{s}\n标准错误：\n{s}", .{
                status,
                try printable(arena, output.stdout),
                try printable(arena, output.stderr),
            });
            return .{ .status = if (output.term.success()) .success else .failed, .text = text };
        }
        const text = ctx.apply(req, io, arena, root) catch |err| return .{ .status = .failed, .text = switch (err) {
            error.OutOfMemory, error.Canceled => return err,
            error.ReadRequired => "请先在本轮读取要修改的文件。",
            error.NoChange, error.NoMatch, error.AmbiguousMatch => "未修改：原文必须非空、唯一匹配且与新文本不同。",
            error.OverlappingEdits => "未修改：多处原文范围重叠，请合并后重试。",
            error.FileChanged => "文件已在读取后发生变化，未覆盖。请重新读取。",
            error.PathAlreadyExists => "文件已存在，未覆盖。",
            error.FileNotFound => "读取失败：文件或目录不存在。",
            error.FileTooBig, error.StreamTooLong => if (req.range != null) "文件超过 4 MiB，无法按行读取。" else "文件超过 64 KiB。",
            error.StartPastEnd => "起始行超出文件范围。",
            error.RangeTooBig => "所选内容超过 64 KiB，请缩小行范围。",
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

test "read_file accepts only paired positive integer bounds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{
        \\{"path":"a","start_line":1}
        ,
        \\{"path":"a","end_line":1}
        ,
        \\{"path":"a","start_line":0,"end_line":1}
        ,
        \\{"path":"a","start_line":2,"end_line":1}
        ,
        \\{"path":"a","start_line":"1","end_line":1}
        ,
        \\{"path":"a","start_line":null,"end_line":null}
        ,
    }) |args| {
        _ = Request.parse(arena.allocator(), .{ .id = "1", .function = .{ .name = "read_file", .arguments = args } }) catch continue;
        return error.ExpectedInvalidRange;
    }
}

test "range reads bound large files, validate all text and revoke edit access" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ctx: Context = .{ .env = .{} };
    const full: Request = .{ .kind = .read, .path = "a" };
    const edit: Request = .{ .kind = .edit, .path = "a", .before = "甲", .after = "乙" };
    var req = try Request.parse(a, .{ .id = "1", .function = .{ .name = "read_file", .arguments =
        \\{"path":"a","start_line":1,"end_line":3}
    } });
    try tmp.dir.writeFile(io, .{ .sub_path = "a", .data = "甲\r\n\n" });
    _ = try ctx.apply(full, io, a, root);
    try std.testing.expectEqualStrings("第 1–2 行，共 2 行\n甲\r\n\n", try ctx.apply(req, io, a, root));
    try std.testing.expectError(error.ReadRequired, ctx.apply(edit, io, a, root));
    _ = try ctx.apply(full, io, a, root);
    req.range.?.start_line = 3;
    try std.testing.expectError(error.StartPastEnd, ctx.apply(req, io, a, root));
    try std.testing.expectError(error.ReadRequired, ctx.apply(edit, io, a, root));

    const large = try a.alloc(u8, 65536 + 7);
    @memset(large, 'x');
    @memcpy(large[65536..], "\n2\n末\n");
    try tmp.dir.writeFile(io, .{ .sub_path = "a", .data = large });
    try std.testing.expectError(error.FileTooBig, ctx.apply(full, io, a, root));
    try std.testing.expectEqualStrings("第 3–3 行，共 3 行\n末\n", try ctx.apply(req, io, a, root));
    req.range.?.start_line = 1;
    try std.testing.expectError(error.RangeTooBig, ctx.apply(req, io, a, root));
    req.range.?.end_line = 1;
    try tmp.dir.writeFile(io, .{ .sub_path = "a", .data = "ok\n\xff" });
    try std.testing.expectError(error.BinaryFile, ctx.apply(req, io, a, root));
}

test "edit_file_many checks all matches before saving and consumes the full read" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ctx: Context = .{ .env = .{} };
    const baseline = "甲乙\naaa\n丙";
    try tmp.dir.writeFile(io, .{ .sub_path = "a", .data = baseline });
    const read: Request = .{ .kind = .read, .path = "a" };
    _ = try ctx.apply(read, io, a, root);
    var items = [_]Edit{
        .{ .old_text = "甲乙", .new_text = "丁" },
        .{ .old_text = "丁", .new_text = "戊" },
    };
    const invalid: Request = .{ .kind = .edit, .path = "a", .edits = &items };
    try std.testing.expectError(error.NoMatch, ctx.apply(invalid, io, a, root));
    items[1].old_text = "乙";
    try std.testing.expectError(error.OverlappingEdits, ctx.apply(invalid, io, a, root));
    items[1].old_text = "aa";
    try std.testing.expectError(error.AmbiguousMatch, ctx.apply(invalid, io, a, root));
    const large = try a.alloc(u8, 65533);
    @memset(large, 'x');
    items[1] = .{ .old_text = "丙", .new_text = large };
    try std.testing.expectError(error.FileTooBig, ctx.apply(invalid, io, a, root));
    try std.testing.expectEqualStrings(baseline, try workspace.read(io, a, root, "a"));

    const req = try Request.parse(a, .{ .id = "1", .function = .{ .name = "edit_file_many", .arguments =
        \\{"path":"a","edits":[{"old_text":"丙","new_text":"甲"},{"old_text":"甲","new_text":"丙\n丁"}]}
    } });
    const receipt = try ctx.apply(req, io, a, root);
    try std.testing.expect(std.mem.find(u8, receipt, "第 3 行") != null);
    try std.testing.expectEqualStrings("丙\n丁乙\naaa\n甲", try workspace.read(io, a, root, "a"));
    try std.testing.expectError(error.ReadRequired, ctx.apply(req, io, a, root));
    _ = try ctx.apply(read, io, a, root);
    try tmp.dir.writeFile(io, .{ .sub_path = "a", .data = "外部修改" });
    try std.testing.expectError(error.FileChanged, ctx.apply(req, io, a, root));
    try std.testing.expectEqualStrings("外部修改", try workspace.read(io, a, root, "a"));
    try std.testing.expectError(error.ReadRequired, ctx.apply(req, io, a, root));
}
