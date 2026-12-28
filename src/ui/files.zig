const std = @import("std");
const ui = @import("nanoui").ui;
const workspace = @import("../core/workspace.zig");
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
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

fn ghostAction(c: *ui.Context, p: Palette, icon: []const u8, label: []const u8, disabled: bool) bool {
    const btn = ui.div(c).row().control().itemsCenter().gap(4).h(26).px(7).rounded(6).opacity(if (disabled) 0.45 else 1);
    defer btn.end();
    c.addA11y(btn.index, .button, label, "", false, !disabled);
    const it = c.interact(btn.index, .{ .focusable = !disabled });
    if (!disabled and (it.hovered or it.focus_visible)) _ = btn.bg(p.hover);
    const fg = if (!disabled and it.hovered) c.theme.text else c.theme.muted;
    if (icon.len > 0) ui.icon(c, icon, .{ .size = 11.5, .color = fg });
    ui.text(c, label, .{ .size = 11.5, .weight = .medium, .color = fg });
    if (!disabled and it.clicked) {
        c.changed = true;
        return true;
    }
    return false;
}

pub fn view(s: *Files, c: *ui.Context, p: Palette, chat: *Chat, draft: *ui.TextBuffer, width: f32) void {
    ui.key(c, "files");
    const panel = ui.div(c).column().w(width).hFull().rounded(12).border(c.theme.border).bg(c.theme.surface).clip();
    defer panel.end();
    const job = s.job;
    const loading = if (job) |l| !l.done.isSet() else false;
    {
        const bar = ui.div(c).row().wFull().h(44).px(12).itemsCenter().gap(4);
        defer bar.end();
        ui.icon(c, "folder", .{ .size = 13.5, .color = c.theme.muted });
        ui.text(c, "项目文件", .{ .size = 13.5, .weight = .semibold });
        ui.div(c).grow().end();
        if (job) |l| {
            if (l.path.len > 0 and (l.mode == .file or l.mode == .directory) and ghostAction(c, p, "arrow.left", "上一级", loading)) {
                return s.navigate(c, chat, workspace.parent(l.path), .directory);
            }
        }
        if (ghostAction(c, p, "arrow.clockwise", "刷新", loading)) {
            if (job) |l| return s.navigate(c, chat, l.path, l.mode);
            return s.navigate(c, chat, "", .directory);
        }
        if (ghostAction(c, p, "xmark", "关闭", false)) {
            s.owner = null;
            return;
        }
    }
    controls.divider(c, p);

    const body = ui.div(c).column().sizeFull().grow().p(12).gap(10);
    defer body.end();

    if (s.notice.len > 0) controls.banner(c, p, s.notice, .danger);
    const l = job orelse return;
    if (!std.mem.eql(u8, l.root, chat.project)) return;
    const searching = l.mode == .filename or l.mode == .content;
    const reviewing = l.mode == .status or l.mode == .unstaged or l.mode == .staged;
    {
        const tabs = ui.div(c).row().wFull().wrapRows(3).gap(2).p(2).rounded(9).bg(p.subtle).border(c.theme.border);
        defer tabs.end();
        for ([_]View{ .directory, .catalog, .status, .unstaged, .staged }, [_][]const u8{ "目录", "指令与技能", "Git 状态", "未暂存", "已暂存" }) |mode, label| {
            const active = l.mode == mode or (mode == .directory and l.mode == .file) or (mode == .catalog and l.mode == .instruction);
            if (controls.segmentItemCompact(c, p, label, active, loading, 8, 11.5)) return s.navigate(c, chat, "", mode);
        }
    }
    if (l.mode == .directory or searching) {
        const search_box = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(32).rounded(8).bg(p.inset).border(c.theme.border);
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = p.hint });
        _ = ui.textField(c, &s.filter, .{ .bare = true, .size = 12.5, .width = .fill, .placeholder = if (searching) "项目搜索词" else "筛选当前目录" });
        search_box.end();
        const row = ui.div(c).row().wFull().gap(6).itemsCenter();
        defer row.end();
        if (searching and loading) {
            if (ui.button(c, "停止搜索", .{ .variant = .danger, .size = 12 }).clicked) l.stop.set(l.io);
        } else {
            ui.text(c, "全项目", .{ .size = 11.5, .color = p.hint });
            for ([_]View{ .filename, .content }, [_][]const u8{ "搜文件名", "搜内容" }) |mode, label| {
                if (ui.button(c, label, .{ .variant = .secondary, .size = 12, .focusable = true, .disabled = loading or s.filter.text().len == 0 }).clicked) return s.navigate(c, chat, s.filter.text(), mode);
            }
        }
    }
    {
        const path_bar = ui.div(c).row().wFull().itemsCenter().gap(6).px(9).py(5).rounded(7).bg(p.inset).border(p.divider);
        defer path_bar.end();
        const title = if (searching) c.print("{s}：{s}", .{ if (l.mode == .filename) "文件名" else "内容", l.path }) else if (l.path.len == 0) std.fs.path.basename(l.root) else l.path;
        ui.icon(c, if (reviewing) "arrow.triangle.branch" else if (searching) "magnifyingglass" else "folder", .{ .size = 11.5, .color = p.hint });
        ui.text(c, title, .{ .color = c.theme.muted, .size = 12, .mono = !searching, .wrap = true });
    }
    if (loading) {
        controls.banner(c, p, "正在读取…", .neutral);
        return;
    }
    if (l.failure) |err| {
        controls.banner(c, p, switch (err) {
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
        }, .danger);
        return;
    }
    if (l.mode == .catalog) {
        ui.text(c, "项目根目录的 AGENTS.md 和 .agents/skills 下的技能。点击预览，不会自动发送或运行脚本。", .{ .size = 12, .wrap = true, .leading = 1.4, .color = c.theme.muted });
        if (l.catalog.partial) ui.text(c, "部分目录或链接已略过。", .{ .size = 11.5, .color = p.hint });
        if (l.catalog.sources.len == 0) {
            controls.banner(c, p, "未发现项目指令或技能。", .neutral);
            return;
        }
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
        defer ui.end(c);
        for (l.catalog.sources) |source| {
            ui.key(c, source.path);
            const row = ui.div(c).column().control().wFull().px(10).py(8).gap(3).rounded(8).bg(p.inset).border(p.divider);
            defer row.end();
            c.addA11y(row.index, .button, source.name, source.path, false, true);
            const it = c.interact(row.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = row.bg(p.hover).border(p.outline);
            const top = ui.div(c).row().wFull().itemsCenter().gap(6);
            ui.icon(c, "doc.text", .{ .size = 12.5, .color = if (it.hovered) c.theme.text else c.theme.muted });
            ui.text(c, source.name, .{ .size = 13, .weight = .medium, .color = c.theme.text });
            top.end();
            ui.text(c, source.path, .{ .size = 11.5, .mono = true, .wrap = true, .color = p.hint });
            if (it.clicked) return s.navigate(c, chat, source.path, .instruction);
        }
        return;
    }
    if (l.mode == .instruction) {
        const bar = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
        ui.text(c, "加入后可在草稿中编辑，发送时不改变工具权限。", .{ .size = 11.5, .wrap = true, .color = c.theme.muted });
        if (ui.button(c, "加入草稿", .{ .variant = .primary, .size = 12, .focusable = true, .disabled = l.text.len == 0 }).clicked) {
            const block = instructions.draftBlock(c.alloc(), l.path, l.text, draft.text().len != 0) catch {
                s.notice = "无法准备指令，内存不足。";
                bar.end();
                return;
            };
            const combined = std.mem.concat(c.alloc(), u8, &.{ draft.text(), block }) catch {
                s.notice = "无法准备草稿，内存不足。";
                bar.end();
                return;
            };
            if (!@import("../core/context.zig").fitsUser(combined, chat.config.budget())) {
                s.notice = "加入后将超出发送上限，请先缩短草稿。";
                bar.end();
                return;
            }
            if (draft.insert(draft.text().len, block) != block.len) {
                s.notice = "无法添加到草稿。";
                bar.end();
                return;
            }
            draft.want_caret = draft.text().len;
            draft.focus();
            s.owner = null;
            bar.end();
            return;
        }
        bar.end();
        const frame = ui.div(c).column().sizeFull().grow().p(10).rounded(9).bg(p.inset).border(p.divider).clip();
        defer frame.end();
        _ = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, l.path);
        defer ui.end(c);
        const document = ui.div(c).column().wFull();
        c.node(document.index).style.selectable = true;
        defer document.end();
        ui.text(c, l.text, .{ .mono = true, .size = 12.5, .wrap = true, .leading = 1.45 });
        return;
    }
    if (reviewing and l.text.len == 0) {
        controls.banner(c, p, if (l.mode == .staged) "没有已暂存的差异。" else "没有未暂存的差异。", .neutral);
        return;
    }
    if (searching) {
        const summary = l.results.summary(c.alloc()) catch return ui.text(c, "内存不足。", .{});
        ui.text(c, summary, .{ .size = 12, .wrap = true, .color = c.theme.muted });
        ui.key(c, c.print("{s}:{s}", .{ @tagName(l.mode), l.path }));
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 5 });
        defer ui.end(c);
        for (l.results.matches, 0..) |hit, i| {
            ui.keyInt(c, i);
            const label = if (hit.line == 0) hit.path else c.print("{s}:{d}", .{ hit.path, hit.line });
            const row = ui.div(c).column().control().wFull().px(9).py(6).gap(3).rounded(7).bg(p.inset).border(p.divider);
            defer row.end();
            c.addA11y(row.index, .button, label, "", false, true);
            const it = c.interact(row.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = row.bg(p.hover).border(p.outline);
            ui.text(c, label, .{ .size = 12, .weight = .medium, .mono = true, .color = c.theme.text, .truncate = .middle });
            if (hit.line > 0) ui.text(c, hit.excerpt, .{ .size = 11.5, .mono = true, .color = c.theme.muted, .wrap = true });
            if (it.clicked) {
                s.navigate(c, chat, hit.path, .file);
                if (hit.line != 0) s.filter.set(l.path);
                return;
            }
        }
        return;
    }
    if (l.mode != .directory) {
        const search_box = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(32).rounded(8).bg(p.inset).border(c.theme.border);
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = p.hint });
        _ = ui.textField(c, &s.filter, .{ .bare = true, .size = 12.5, .width = .fill, .placeholder = if (reviewing) "筛选 Git 输出" else "查找文件内容" });
        search_box.end();
    }
    if (l.mode == .file) {
        const row = ui.div(c).row().wFull().itemsCenter().gap(6);
        defer row.end();
        controls.badge(c, c.print("只读 · {d} 字节", .{l.text.len}), p.inset, c.theme.muted, p.divider);
        ui.div(c).grow().end();
        if (ui.button(c, "引用路径", .{ .variant = .secondary, .size = 12, .focusable = true }).clicked) {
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
        if (ui.button(c, "编辑", .{ .variant = .primary, .size = 12, .disabled = chat.job != null, .focusable = true }).clicked) {
            s.editor.begin(l.text) catch {
                s.notice = "无法加载编辑内容，内存不足。";
            };
            c.changed = true;
            return;
        }
    }
    const query = s.filter.text();
    ui.key(c, c.print("{s}:{s}", .{ @tagName(l.mode), l.path }));
    var matches: usize = 0;
    if (l.mode == .directory) {
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 2 });
        defer ui.end(c);
        if (l.listing.limited) ui.text(c, "目录较大，仅列出前 2048 项。", .{ .size = 11.5, .color = p.hint });
        if (l.listing.skipped > 0) ui.text(c, c.print("已略过 {d} 个链接或不支持的条目", .{l.listing.skipped}), .{ .size = 11.5, .color = p.hint });
        for (l.listing.items) |item| {
            if (std.ascii.findIgnoreCase(item.name, query) == null) continue;
            matches += 1;
            ui.key(c, item.name);
            const row = ui.div(c).row().control().wFull().h(30).px(8).itemsCenter().gap(8).rounded(7).clip();
            defer row.end();
            c.addA11y(row.index, .button, item.name, "", false, true);
            const it = c.interact(row.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = row.bg(p.hover);
            ui.icon(c, if (item.directory) "folder" else "doc.text", .{ .size = 13.5, .color = if (it.hovered) c.theme.text else c.theme.muted });
            ui.text(c, item.name, .{ .size = 13, .color = if (it.hovered) c.theme.text else c.theme.muted, .truncate = .ellipsis });
            if (it.clicked) {
                const next = if (l.path.len == 0) item.name else c.print("{s}/{s}", .{ l.path, item.name });
                return s.navigate(c, chat, next, if (item.directory) .directory else .file);
            }
        }
        if (matches == 0) ui.text(c, if (query.len == 0) "目录为空" else "没有匹配项", .{ .size = 12.5, .color = p.hint });
    } else {
        const frame = ui.div(c).column().sizeFull().grow().p(10).rounded(9).bg(p.inset).border(p.divider).clip();
        defer frame.end();
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 2 });
        defer ui.end(c);
        const lines_box = ui.div(c).column().wFull().gap(2);
        c.node(lines_box.index).style.selectable = true;
        defer lines_box.end();
        var lines = std.mem.splitScalar(u8, l.text, '\n');
        var number: usize = 0;
        while (lines.next()) |line| {
            number += 1;
            if (std.ascii.findIgnoreCase(line, query) == null) continue;
            if (matches == 1000) {
                ui.text(c, "仅显示前 1000 行匹配结果，请缩小范围。", .{ .size = 12, .wrap = true, .color = p.hint });
                break;
            }
            matches += 1;
            const color: ?ui.Color = if (!reviewing or line.len == 0) null else switch (line[0]) {
                '+' => c.theme.success,
                '-' => c.theme.danger,
                '@' => p.ring,
                else => null,
            };
            const text = if (reviewing) line else c.print("{d:4}  {s}", .{ number, std.mem.trimEnd(u8, line, "\r") });
            ui.text(c, text, .{ .size = 12, .mono = true, .wrap = true, .leading = 1.45, .color = color });
        }
        if (matches == 0) ui.text(c, "没有匹配项", .{ .size = 12.5, .color = p.hint });
    }
}
