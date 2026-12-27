const std = @import("std");
const ui = @import("nanoui").ui;
const workspace = @import("../core/workspace.zig");
const Chat = @import("../core/chat.zig");
const Files = @This();

owner: ?usize = null,
job: ?*Load = null,
previous: ?*Load = null,
filter: ui.TextBuffer = .{},
editor: @import("editor.zig") = .{},
notice: []const u8 = "",
system_root: ?[]const u8 = null,

const git = @import("../core/git.zig");
const search = @import("../core/search.zig");
const instructions = @import("../core/instructions.zig");
const View = enum { directory, file, filename, content, status, unstaged, staged, catalog, instruction };

const Load = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    root: []const u8,
    path: []const u8,
    mode: View,
    system_root: ?[]const u8,
    done: std.Io.Event = .unset,
    task: std.Io.Future(void) = undefined,
    listing: workspace.Listing = undefined,
    catalog: instructions.Catalog = undefined,
    results: search.Results = undefined,
    stop: std.Io.Event = .unset,
    text: []const u8 = "",
    failure: ?anyerror = null,

    fn run(l: *Load) void {
        defer l.done.set(l.io);
        const a = l.arena.allocator();
        if (l.mode == .catalog) {
            l.catalog = instructions.discover(l.io, a, l.root, &l.stop) catch |err| {
                l.failure = err;
                return;
            };
        } else if (l.mode == .filename or l.mode == .content) {
            const q = search.Query{ .mode = if (l.mode == .filename) .filename else .content, .query = l.path };
            l.results = search.run(l.io, a, l.root, q, &l.stop) catch |err| {
                l.failure = err;
                return;
            };
        } else if (l.mode == .directory) {
            l.listing = workspace.list(l.io, a, l.root, l.path) catch |err| {
                l.failure = err;
                return;
            };
        } else {
            const result = switch (l.mode) {
                .file => workspace.read(l.io, l.arena.child_allocator, l.root, l.path),
                .instruction => workspace.read(l.io, a, l.root, l.path),
                .status => git.review(l.io, a, l.root, .status, l.system_root),
                .unstaged => git.review(l.io, a, l.root, .unstaged, l.system_root),
                .staged => git.review(l.io, a, l.root, .staged, l.system_root),
                else => unreachable,
            };
            l.text = result catch |err| {
                l.failure = err;
                return;
            };
        }
    }

    fn destroy(l: *Load) void {
        l.task.cancel(l.io);
        const a = l.arena.child_allocator;
        if (l.mode == .file) a.free(l.text);
        l.arena.deinit();
        a.destroy(l);
    }
};

pub fn deinit(s: *Files) void {
    if (s.previous) |l| l.destroy();
    s.editor.deinit();
    if (s.job) |l| l.destroy();
    s.filter.deinit();
}

pub fn update(s: *Files, c: *ui.Context, id: usize, project: []const u8) void {
    if (s.previous) |l| {
        l.destroy();
        s.previous = null;
    }
    if (s.owner != id or project.len == 0) s.owner = null;
    if (s.job) |l| {
        if (!l.done.isSet()) {
            if (s.owner == null) l.stop.set(l.io);
            c.frameIn(0.05);
        } else if (s.owner == null) {
            l.destroy();
            s.job = null;
        }
    }
}

pub fn toggle(s: *Files, c: *ui.Context, id: usize, chat: *Chat) void {
    if (s.owner == id) {
        s.owner = null;
        return;
    }
    if (s.job) |l| {
        if (!l.done.isSet()) {
            s.owner = null;
            return;
        }
    }
    s.owner = id;
    s.navigate(c, chat, "", .directory);
}

fn navigate(s: *Files, c: *ui.Context, chat: *Chat, path: []const u8, mode: View) void {
    s.start(chat, path, mode) catch |err| {
        s.notice = if (err == error.Busy) "上次读取尚未结束，请稍后刷新。" else "无法启动文件读取任务。";
        return;
    };
    s.notice = "";
    if (mode != .filename and mode != .content) s.filter.clear();
    c.changed = true;
    c.frameIn(0.033);
}

fn start(s: *Files, chat: *Chat, path: []const u8, mode: View) !void {
    if (s.job) |old| if (!old.done.isSet()) return error.Busy;
    const l = try chat.allocator.create(Load);
    errdefer chat.allocator.destroy(l);
    l.* = .{ .io = chat.io, .root = undefined, .path = undefined, .mode = mode, .system_root = s.system_root, .arena = .init(chat.allocator) };
    errdefer l.arena.deinit();
    l.root = try l.arena.allocator().dupe(u8, chat.project);
    l.path = try l.arena.allocator().dupe(u8, path);
    l.task = try chat.io.concurrent(Load.run, .{l});
    // Widgets built earlier this frame may still borrow old names and text.
    s.previous = s.job;
    s.job = l;
}

pub fn view(s: *Files, c: *ui.Context, chat: *Chat, draft: *ui.TextBuffer, width: f32) void {
    ui.key(c, "files");
    const panel = ui.div(c).column().w(width).hFull().p(12).gap(10).rounded(12).border(c.theme.border).bg(c.theme.surface).clip();
    defer panel.end();
    const job = s.job;
    const loading = if (job) |l| !l.done.isSet() else false;
    {
        const bar = ui.div(c).row().wFull().itemsCenter().gap(5).h(34);
        defer bar.end();
        ui.text(c, "项目文件", .{ .size = 15, .weight = .semibold });
        ui.div(c).grow().end();
        if (job) |l| {
            if (l.path.len > 0 and (l.mode == .file or l.mode == .directory) and ui.button(c, "上一级", .{ .variant = .ghost, .size = 12, .disabled = loading }).clicked) return s.navigate(c, chat, workspace.parent(l.path), .directory);
        }
        if (ui.button(c, "刷新", .{ .variant = .ghost, .size = 12, .disabled = loading }).clicked) {
            if (job) |l| return s.navigate(c, chat, l.path, l.mode);
            return s.navigate(c, chat, "", .directory);
        }
        if (ui.button(c, "关闭", .{ .variant = .ghost, .size = 12 }).clicked) {
            s.owner = null;
            return;
        }
    }
    if (s.notice.len > 0) ui.text(c, s.notice, .{ .color = c.theme.danger, .wrap = true });
    const l = job orelse return;
    if (!std.mem.eql(u8, l.root, chat.project)) return;
    const searching = l.mode == .filename or l.mode == .content;
    const reviewing = l.mode == .status or l.mode == .unstaged or l.mode == .staged;
    {
        const tabs = ui.div(c).row().wFull().wrapRows(4).gap(3);
        defer tabs.end();
        for ([_]View{ .directory, .catalog, .status, .unstaged, .staged }, [_][]const u8{ "目录", "指令与技能", "Git 状态", "未暂存", "已暂存" }) |mode, label| {
            if (ui.button(c, label, .{ .size = 12, .variant = if (l.mode == mode) .secondary else .ghost, .disabled = loading, .focusable = true }).clicked) return s.navigate(c, chat, "", mode);
        }
    }
    if (l.mode == .directory or searching) {
        _ = ui.textField(c, &s.filter, .{ .width = .fill, .placeholder = if (searching) "项目搜索词" else "筛选当前目录" });
        const row = ui.div(c).row().wFull().gap(6).itemsCenter();
        defer row.end();
        if (searching and loading) {
            if (ui.button(c, "停止搜索", .{ .size = 12 }).clicked) l.stop.set(l.io);
        } else {
            ui.text(c, "全项目", .{ .size = 12, .color = c.theme.muted });
            for ([_]View{ .filename, .content }, [_][]const u8{ "搜文件名", "搜内容" }) |mode, label| {
                if (ui.button(c, label, .{ .size = 12, .focusable = true, .disabled = loading or s.filter.text().len == 0 }).clicked) return s.navigate(c, chat, s.filter.text(), mode);
            }
        }
    }
    const title = if (searching) c.print("{s}：{s}", .{ if (l.mode == .filename) "文件名" else "内容", l.path }) else if (l.path.len == 0) std.fs.path.basename(l.root) else l.path;
    ui.text(c, title, .{ .color = c.theme.muted, .size = 13, .wrap = true });
    if (loading) return ui.text(c, "正在读取…", .{ .color = c.theme.muted });
    if (l.failure) |err| return ui.text(c, switch (err) {
        error.Canceled => "已停止搜索。",
        error.InvalidQuery => "请输入非空的单行搜索词，最长 256 字节。",
        error.NotRepository => "当前项目不在 Git 仓库中。",
        error.GitFailed => "Git 读取失败，请检查仓库状态和访问权限。",
        error.NonUtf8Diff => "Git 输出不是 UTF-8 文本。",
        error.Timeout => "Git 读取超时。",
        error.StreamTooLong => if (reviewing) "Git 输出过大，无法完整显示。" else "文件超过 64 KiB，无法预览。",
        error.FileTooBig => "文件超过 64 KiB，无法预览。",
        error.BinaryFile => "不是 UTF-8 文本，无法预览。",
        error.FileNotFound => if (reviewing) "未找到 Git，请检查安装和 PATH。" else "文件或目录已不存在。",
        else => "无法访问，请检查路径和权限。",
    }, .{ .color = c.theme.danger, .wrap = true });
    if (l.mode == .catalog) {
        ui.text(c, "项目根目录的 AGENTS.md 和 .agents/skills 下的技能。点击预览，不会自动发送或运行脚本。", .{ .size = 13, .wrap = true, .color = c.theme.muted });
        if (l.catalog.partial) ui.text(c, "部分目录或链接已略过。", .{ .size = 12, .color = c.theme.muted });
        if (l.catalog.sources.len == 0) return ui.text(c, "未发现项目指令或技能。", .{ .size = 13 });
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 8 });
        defer ui.end(c);
        for (l.catalog.sources) |source| {
            ui.key(c, source.path);
            if (ui.button(c, source.name, .{ .size = 13, .focusable = true }).clicked) return s.navigate(c, chat, source.path, .instruction);
            ui.text(c, source.path, .{ .size = 12, .wrap = true, .color = c.theme.muted });
        }
        return;
    }
    if (l.mode == .instruction) {
        ui.text(c, "加入后可在草稿中编辑。发送时将作为用户消息交给模型，不改变工具权限。", .{ .size = 12, .wrap = true, .color = c.theme.muted });
        if (ui.button(c, "加入草稿", .{ .size = 13, .focusable = true, .disabled = l.text.len == 0 }).clicked) {
            const block = instructions.draftBlock(c.alloc(), l.path, l.text, draft.text().len != 0) catch {
                s.notice = "无法准备指令，内存不足。";
                return;
            };
            const combined = std.mem.concat(c.alloc(), u8, &.{ draft.text(), block }) catch {
                s.notice = "无法准备草稿，内存不足。";
                return;
            };
            if (!@import("../core/context.zig").fitsUser(combined, chat.config.budget())) {
                s.notice = "加入后将超出发送上限，请先缩短草稿。";
                return;
            }
            if (draft.insert(draft.text().len, block) != block.len) {
                s.notice = "无法添加到草稿。";
                return;
            }
            draft.want_caret = draft.text().len;
            draft.focus();
            s.owner = null;
            return;
        }
        _ = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, l.path);
        defer ui.end(c);
        const document = ui.div(c).column().wFull();
        c.node(document.index).style.selectable = true;
        defer document.end();
        ui.text(c, l.text, .{ .mono = true, .size = 13, .wrap = true, .leading = 1.4 });
        return;
    }
    if (reviewing and l.text.len == 0) return ui.text(c, if (l.mode == .staged) "没有已暂存的差异。" else "没有未暂存的差异。", .{ .size = 13, .color = c.theme.muted });
    if (searching) {
        const summary = l.results.summary(c.alloc()) catch return ui.text(c, "内存不足。", .{});
        ui.text(c, summary, .{ .size = 12, .wrap = true, .color = c.theme.muted });
        ui.key(c, c.print("{s}:{s}", .{ @tagName(l.mode), l.path }));
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
        defer ui.end(c);
        for (l.results.matches, 0..) |hit, i| {
            ui.keyInt(c, i);
            const label = if (hit.line == 0) hit.path else c.print("{s}:{d}", .{ hit.path, hit.line });
            if (ui.button(c, label, .{ .size = 12, .variant = .ghost, .focusable = true }).clicked) {
                s.navigate(c, chat, hit.path, .file);
                if (hit.line != 0) s.filter.set(l.path);
                return;
            }
            if (hit.line > 0) ui.text(c, hit.excerpt, .{ .size = 12, .mono = true, .wrap = true });
        }
        return;
    }
    if (l.mode != .directory) _ = ui.textField(c, &s.filter, .{ .width = .fill, .placeholder = if (reviewing) "筛选 Git 输出" else "查找文件内容" });
    if (l.mode == .file) {
        const row = ui.div(c).row().wFull().itemsCenter().gap(8);
        defer row.end();
        ui.text(c, c.print("只读 · {d} 字节", .{l.text.len}), .{ .size = 12, .color = c.theme.muted });
        ui.div(c).grow().end();
        if (ui.button(c, "编辑", .{ .size = 12, .disabled = chat.job != null, .focusable = true }).clicked) {
            s.editor.begin(l.text) catch {
                s.notice = "无法加载编辑内容，内存不足。";
            };
            c.changed = true;
            return;
        }
        if (ui.button(c, "引用路径", .{ .size = 12 }).clicked) {
            const ref = c.print("{s}@{s} ", .{ if (draft.text().len == 0) "" else " ", l.path });
            if (draft.insert(draft.text().len, ref) != ref.len) {
                s.notice = "无法添加到草稿。";
                return;
            }
            draft.want_caret = draft.text().len;
            draft.focus();
            s.owner = null;
            return;
        }
    }
    const query = s.filter.text();
    ui.key(c, c.print("{s}:{s}", .{ @tagName(l.mode), l.path }));
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 3 });
    defer ui.end(c);
    var matches: usize = 0;
    if (l.mode == .directory) {
        if (l.listing.limited) ui.text(c, "目录较大，仅列出前 2048 项。", .{ .size = 12, .color = c.theme.muted });
        if (l.listing.skipped > 0) ui.text(c, c.print("已略过 {d} 个链接或不支持的条目", .{l.listing.skipped}), .{ .size = 12, .color = c.theme.muted });
        for (l.listing.items) |item| {
            if (std.ascii.findIgnoreCase(item.name, query) == null) continue;
            matches += 1;
            ui.key(c, item.name);
            const row = ui.div(c).row().control().wFull().h(30).px(6).itemsCenter().gap(8).rounded(6).clip();
            defer row.end();
            c.addA11y(row.index, .button, item.name, "", false, true);
            const it = c.interact(row.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = row.bg(c.theme.background);
            ui.icon(c, if (item.directory) "folder" else "doc", .{ .size = 14, .color = c.theme.muted });
            ui.text(c, item.name, .{ .size = 13, .truncate = .ellipsis });
            if (it.clicked) {
                const next = if (l.path.len == 0) item.name else c.print("{s}/{s}", .{ l.path, item.name });
                return s.navigate(c, chat, next, if (item.directory) .directory else .file);
            }
        }
    } else {
        const lines_box = ui.div(c).column().wFull().gap(3);
        c.node(lines_box.index).style.selectable = true;
        defer lines_box.end();
        var lines = std.mem.splitScalar(u8, l.text, '\n');
        var number: usize = 0;
        while (lines.next()) |line| {
            number += 1;
            if (std.ascii.findIgnoreCase(line, query) == null) continue;
            if (matches == 1000) {
                ui.text(c, "仅显示前 1000 行匹配结果，请缩小范围。", .{ .size = 12, .wrap = true });
                break;
            }
            matches += 1;
            const color: ?ui.Color = if (!reviewing or line.len == 0) null else switch (line[0]) {
                '+' => c.theme.success,
                '-' => c.theme.danger,
                '@' => if (c.focus_ring) |ring| ring.color else null,
                else => null,
            };
            const text = if (reviewing) line else c.print("{d:4}  {s}", .{ number, std.mem.trimEnd(u8, line, "\r") });
            ui.text(c, text, .{ .size = 12, .mono = true, .wrap = true, .leading = 1.4, .color = color });
        }
    }
    if (matches == 0) ui.text(c, if (query.len == 0) "目录为空" else "没有匹配项", .{ .size = 13, .color = c.theme.muted });
}
