const std = @import("std");
const i18n = @import("../i18n.zig");
const ui = @import("nanoui").ui;
const workspace = @import("../core/workspace.zig");
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Files = @This();
const Action = @import("git_action.zig");

owner: ?usize = null,
recent: [12]ui.TextBuffer = @splat(.{}),
job: ?*Load = null,
previous: ?*Load = null,
filter: ui.TextBuffer = .{},
show_filter: bool = false,
commit: ui.TextBuffer = .{},
commit_owner: ?usize = null,
confirm_git: bool = false,
mutation: ?*Action = null,
git_result: ?i18n.Key = null,
git_error: ui.TextBuffer = .{},
editor: @import("editor.zig") = .{},
notice: ?i18n.Key = null,
system_root: ?[]const u8 = null,

const git = @import("../core/git.zig");
const search = @import("../core/search.zig");
const instructions = @import("../core/instructions.zig");
const View = enum { directory, file, filename, content, status, unstaged, staged, catalog, instruction };

pub const Load = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    root: []const u8,
    path: []const u8,
    mode: View,
    system_root: ?[]const u8,
    done: std.Io.Event = .unset,
    task: std.Io.Future(void) = undefined,
    listing: workspace.Listing = undefined,
    parent: ?*Load = null,
    catalog: instructions.Catalog = undefined,
    results: search.Results = undefined,
    stop: std.Io.Event = .unset,
    text: []const u8 = "",
    failure: ?anyerror = null,
    remembered: bool = false,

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
                .staged => git.stagedPreview(l.io, a, l.root, l.system_root),
                else => unreachable,
            };
            l.text = result catch |err| {
                l.failure = err;
                return;
            };
        }
    }

    pub fn destroy(l: *Load) void {
        if (l.parent) |parent| parent.destroy();
        l.task.cancel(l.io);
        const a = l.arena.child_allocator;
        if (l.mode == .file) a.free(l.text);
        l.arena.deinit();
        a.destroy(l);
    }
};

pub fn deinit(s: *Files) void {
    for (&s.recent) |*path| path.deinit();
    if (s.mutation) |action| action.destroy();
    s.git_error.deinit();
    if (s.previous) |l| l.destroy();
    s.editor.deinit();
    if (s.job) |l| l.destroy();
    s.filter.deinit();
    s.commit.deinit();
}

pub fn update(s: *Files, c: *ui.Context, id: usize, project: []const u8) void {
    if (s.mutation) |action| {
        if (!action.done.isSet()) {
            c.frameIn(0.05);
        } else {
            s.git_result = action.failure orelse if (action.kind == .stage) .git_staged_file else .git_committed;
            s.git_error.set(action.detail);
            if (action.kind == .commit and action.failure == null) s.commit.clear();
            action.destroy();
            s.mutation = null;
            c.changed = true;
        }
    }
    if (s.previous) |l| {
        l.destroy();
        s.previous = null;
    }
    if (s.owner != id or project.len == 0) s.owner = null;
    if (s.job) |l| {
        if (!l.done.isSet()) {
            if (s.owner == null) l.stop.set(l.io);
            c.frameIn(0.05);
        } else if (l.mode == .file and !l.remembered and l.failure == null and s.owner != null) {
            l.remembered = true;
            var pos = s.recent.len - 1;
            for (&s.recent, 0..) |*path, i| {
                if (std.mem.eql(u8, path.text(), l.path)) {
                    pos = i;
                    break;
                }
            }
            while (pos > 0) : (pos -= 1) std.mem.swap(ui.TextBuffer, &s.recent[pos], &s.recent[pos - 1]);
            s.recent[0].set(l.path);
        } else if (s.owner == null) {
            l.destroy();
            s.job = null;
        }
    }
}

pub fn openRoot(s: *Files, c: *ui.Context, id: usize, chat: *Chat, review: bool) bool {
    if (s.job) |l| if (!l.done.isSet()) return false;
    if (s.commit_owner != id) {
        s.commit.clear();
        s.commit_owner = id;
    }
    s.owner = id;
    s.navigate(c, chat, "", if (review) .status else .directory);
    return true;
}

pub fn findNames(s: *Files, c: *ui.Context, id: usize, chat: *Chat, query: []const u8) bool {
    if (chat.project.len == 0 or query.len > 256) {
        controls.notify(i18n.tr(if (chat.project.len == 0) .search_project_needed else .search_query), .warning);
        return false;
    }
    s.navigate(c, chat, query, .filename);
    if (s.notice) |key| {
        controls.notify(i18n.tr(key), .warning);
        s.notice = null;
        return false;
    }
    s.owner = id;
    s.filter.set(query);
    return true;
}

pub fn openPath(s: *Files, c: *ui.Context, id: usize, chat: *Chat, path: []const u8, filter: []const u8) bool {
    if (chat.project.len == 0) return false;
    s.navigate(c, chat, path, .file);
    if (s.notice) |key| {
        controls.notify(i18n.tr(key), .warning);
        s.notice = null;
        return false;
    }
    s.owner = id;
    if (filter.len > 0) {
        s.filter.set(filter);
        s.show_filter = true;
    }
    return true;
}

pub fn load(chat: *Chat, path: []const u8, mode: View) !*Load {
    const l = try chat.allocator.create(Load);
    errdefer chat.allocator.destroy(l);
    l.* = .{ .io = chat.io, .root = undefined, .path = undefined, .mode = mode, .system_root = chat.command_env.system_root, .arena = .init(chat.allocator) };
    errdefer l.arena.deinit();
    l.root = try l.arena.allocator().dupe(u8, chat.project);
    l.path = try l.arena.allocator().dupe(u8, path);
    l.task = try chat.io.concurrent(Load.run, .{l});
    return l;
}

fn navigate(s: *Files, c: *ui.Context, chat: *Chat, path: []const u8, mode: View) void {
    s.confirm_git = false;
    s.git_result = null;
    s.start(chat, path, mode) catch |err| {
        s.notice = if (err == error.Busy) i18n.Key.read_pending else i18n.Key.read_start;
        return;
    };
    s.notice = null;
    if (mode != .filename and mode != .content) {
        s.filter.clear();
        s.show_filter = false;
    }
    c.changed = true;
    c.frameIn(0.033);
}

fn start(s: *Files, chat: *Chat, path: []const u8, mode: View) !void {
    if (s.job) |old| if (!old.done.isSet()) return error.Busy;
    const l = try load(chat, path, mode);
    // Widgets built earlier this frame may still borrow old names and text.
    s.previous = s.job;
    // Keep just the expanded branch. A sibling navigation transfers the
    // surviving ancestors; discarded nodes remain valid until the next frame.
    if ((mode == .directory or mode == .file) and path.len != 0) {
        var link = &s.previous;
        while (link.*) |dir| : (link = &dir.parent) {
            if (dir.mode == .directory and dir.failure == null and std.mem.eql(u8, dir.root, l.root) and std.mem.eql(u8, dir.path, workspace.parent(path))) {
                l.parent = dir;
                link.* = null;
                break;
            }
        }
    }
    s.job = l;
}

fn writeGit(s: *Files, c: *ui.Context, chat: *Chat, l: *Load) void {
    const stage = l.mode == .file;
    if (!stage and !s.confirm_git) {
        _ = ui.textArea(c, &s.commit, .{ .size = 12, .min_lines = 2, .max_lines = 4, .submit_on_return = false, .placeholder = i18n.tr(.ws_git_placeholder) });
    }
    const argument = if (stage) l.path else std.mem.trim(u8, s.commit.text(), " \t\r\n");
    const disabled = argument.len == 0 or chat.job != null or (!stage and (s.filter.text().len > 0 or std.mem.count(u8, l.text, "\n") >= 1000));
    if (!s.confirm_git) {
        if (ui.button(c, i18n.tr(if (stage) .git_stage_file else .git_commit_review), .{ .variant = .secondary, .size = 12, .disabled = disabled, .focusable = true }).clicked) s.confirm_git = true;
        return;
    }
    ui.text(c, l.root, .{ .size = 12, .mono = true, .wrap = true });
    ui.text(c, argument, .{ .size = 12, .mono = true, .wrap = true });
    ui.text(c, i18n.tr(if (stage) .git_stage_scope else .git_local_only), .{ .size = 12, .color = c.theme.muted, .wrap = true });
    const buttons = ui.div(c).row().wFull().wrapRows(4).gap(6);
    defer buttons.end();
    if (ui.button(c, i18n.tr(.cancel), .{ .variant = .ghost, .size = 12 }).clicked or controls.escape(c)) {
        s.confirm_git = false;
        return;
    }
    if (ui.button(c, i18n.tr(if (stage) .git_stage_file else .git_commit_confirm), .{ .variant = .primary, .size = 12, .focusable = true, .disabled = disabled }).clicked) {
        s.confirm_git = false;
        s.git_result = null;
        s.git_error.clear();
        s.mutation = Action.begin(chat, if (stage) .stage else .commit, argument, l.text) catch {
            s.git_result = .git_action_failed;
            return;
        };
        c.changed = true;
    }
}

pub fn view(s: *Files, c: *ui.Context, p: Palette, chat: *Chat, draft: *ui.TextBuffer, width: f32) void {
    defer controls.deliver(&s.notice, .danger);
    ui.key(c, "files");
    const panel = ui.div(c).column().w(width).hFull().grow().bg(p.inset).clip();
    defer panel.end();
    const job = s.job;
    const loading = if (job) |l| !l.done.isSet() else false;
    const body = ui.div(c).column().sizeFull().grow().p(12).gap(10);
    defer body.end();

    if (s.mutation != null) return controls.hint(c, i18n.tr(.git_busy));
    if (s.git_result) |key| {
        const ok = key == .git_committed or key == .git_staged_file;
        controls.report(i18n.tr(key), .{ .kind = if (ok) .success else .danger });
        if (s.git_error.text().len > 0) {
            const detail = ui.div(c).column().wFull().maxH(90).clip();
            c.node(detail.index).style.scroll = true;
            ui.text(c, s.git_error.text(), .{ .size = 11, .mono = true, .wrap = true });
            detail.end();
        }
        if (ui.button(c, i18n.tr(.refresh), .{ .variant = .ghost, .size = 12 }).clicked) {
            s.git_result = null;
            return s.navigate(c, chat, "", .status);
        }
        if (job != null and job.?.mode == .staged) return;
    }
    const l = job orelse return;
    if (!std.mem.eql(u8, l.root, chat.project)) return;
    const searching = l.mode == .filename or l.mode == .content;
    const reviewing = l.mode == .status or l.mode == .unstaged or l.mode == .staged;
    {
        const row = ui.div(c).row().wFull().itemsCenter().gap(4).wrapRows(4);
        defer row.end();
        {
            const tabs = controls.segmentTrack(c, p);
            defer tabs.end();
            const modes: []const View = if (reviewing) &.{ .status, .unstaged, .staged } else &.{ .directory, .catalog };
            for (modes) |mode| {
                const label = i18n.tr(switch (mode) {
                    .status => .git_status,
                    .unstaged => .unstaged,
                    .staged => .staged,
                    .directory => .directory,
                    .catalog => .guidance,
                    else => unreachable,
                });
                const active = l.mode == mode or (mode == .directory and l.mode == .file) or (mode == .catalog and l.mode == .instruction);
                if (controls.segmentItemCompact(c, p, label, active, loading, 7, 11.5)) return s.navigate(c, chat, "", mode);
            }
        }
        ui.div(c).grow().end();
        if (reviewing or l.mode == .directory or l.mode == .file) {
            const search_label = i18n.tr(if (reviewing) .filter_git else if (l.mode == .file) .search_in_file else .search_project);
            if (controls.iconButton(c, p, "magnifyingglass", search_label, s.show_filter)) {
                s.show_filter = !s.show_filter;
                if (s.show_filter) s.filter.focus() else s.filter.clear();
            }
        }
        if (l.path.len > 0 and (l.mode == .file or l.mode == .directory) and controls.iconButton(c, p, "arrow.left", i18n.tr(.parent_folder), false) and !loading) return s.navigate(c, chat, workspace.parent(l.path), .directory);
        if (controls.iconButton(c, p, "arrow.clockwise", i18n.tr(.refresh), false) and !loading) return s.navigate(c, chat, l.path, l.mode);
    }
    if ((l.mode == .directory and s.show_filter) or searching) {
        const search_box = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(32).rounded(8).bg(c.theme.surface).border(c.theme.border);
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = p.hint });
        _ = ui.textField(c, &s.filter, .{ .bare = true, .size = 12.5, .width = .fill, .placeholder = if (searching) i18n.tr(.search_project) else i18n.tr(.filter_folder) });
        search_box.end();
        const row = ui.div(c).row().wFull().gap(6).itemsCenter().wrapRows(4);
        defer row.end();
        if (searching and loading) {
            if (ui.button(c, i18n.tr(.stop_search), .{ .variant = .danger, .size = 12 }).clicked) l.stop.set(l.io);
        } else {
            ui.text(c, i18n.tr(.whole_project), .{ .size = 11.5, .color = p.hint });
            for ([_]View{ .filename, .content }, [_][]const u8{ i18n.tr(.find_names), i18n.tr(.find_contents) }) |mode, label| {
                if (ui.button(c, label, .{ .variant = .secondary, .size = 12, .focusable = true, .disabled = loading or s.filter.text().len == 0 }).clicked) return s.navigate(c, chat, s.filter.text(), mode);
            }
        }
    }
    if (!reviewing) {
        const path_bar = ui.div(c).row().wFull().itemsCenter().gap(6).px(2);
        defer path_bar.end();
        const title = if (searching) i18n.fmt(c, .label_path, .{ if (l.mode == .filename) i18n.tr(.filename) else i18n.tr(.content), l.path }) else if (l.path.len == 0) std.fs.path.basename(l.root) else l.path;
        ui.icon(c, if (searching) "magnifyingglass" else if (l.mode == .file) "doc.text" else "folder", .{ .size = 11, .color = p.hint });
        ui.text(c, title, .{ .color = p.hint, .weight = .semibold, .size = 11, .wrap = true });
    }
    if (loading) {
        controls.hint(c, i18n.tr(.loading));
        return;
    }
    if (l.failure) |err| {
        controls.report(switch (err) {
            error.Canceled => i18n.tr(.search_stopped),
            error.InvalidQuery => i18n.tr(.search_query),
            error.NotRepository => i18n.tr(.not_git),
            error.GitFailed => i18n.tr(.git_failed),
            error.NonUtf8Diff => i18n.tr(.git_encoding),
            error.Timeout => i18n.tr(.git_timeout),
            error.StreamTooLong => if (reviewing) i18n.tr(.git_too_large) else i18n.tr(.preview_too_large),
            error.FileTooBig => i18n.tr(.preview_too_large),
            error.BinaryFile => i18n.tr(.preview_binary),
            error.FileNotFound => if (reviewing) i18n.tr(.git_missing) else i18n.tr(.path_missing),
            else => i18n.tr(.access_failed),
        }, .{ .kind = if (err == error.Canceled) .info else .danger });
        return;
    }
    if (l.mode == .catalog) {
        ui.text(c, i18n.tr(.guidance_preview), .{ .size = 12, .wrap = true, .leading = 1.4, .color = c.theme.muted });
        if (l.catalog.partial) ui.text(c, i18n.tr(.skipped_dirs), .{ .size = 11.5, .color = p.hint });
        if (l.catalog.sources.len == 0) {
            controls.hint(c, i18n.tr(.guidance_empty));
            return;
        }
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
        defer ui.end(c);
        for (l.catalog.sources) |source| {
            ui.key(c, source.path);
            const source_label = if (std.mem.eql(u8, source.path, "AGENTS.md")) i18n.tr(.project_instructions) else if (std.mem.eql(u8, source.path, "DESIGN.md")) i18n.tr(.design_guide) else source.name;
            const row = ui.div(c).column().control().wFull().px(10).py(8).gap(3).rounded(8).bg(p.inset).border(p.divider);
            defer row.end();
            c.addA11y(row.index, .button, source_label, source.path, false, true);
            const it = c.interact(row.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = row.bg(p.hover).border(p.outline);
            const top = ui.div(c).row().wFull().itemsCenter().gap(6);
            ui.icon(c, "doc.text", .{ .size = 12.5, .color = if (it.hovered) c.theme.text else c.theme.muted });
            ui.text(c, source_label, .{ .size = 13, .weight = .medium, .color = c.theme.text });
            top.end();
            ui.text(c, source.path, .{ .size = 11.5, .mono = true, .wrap = true, .color = p.hint });
            if (it.clicked) return s.navigate(c, chat, source.path, .instruction);
        }
        return;
    }
    if (l.mode == .instruction) {
        const bar = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
        ui.text(c, i18n.tr(.guidance_edit), .{ .size = 11.5, .wrap = true, .color = c.theme.muted });
        if (ui.button(c, i18n.tr(.add_draft), .{ .variant = .primary, .size = 12, .focusable = true, .disabled = l.text.len == 0 }).clicked) {
            const block = instructions.draftBlock(c.alloc(), l.path, l.text, draft.text().len != 0) catch {
                s.notice = i18n.Key.guidance_memory;
                bar.end();
                return;
            };
            const combined = std.mem.concat(c.alloc(), u8, &.{ draft.text(), block }) catch {
                s.notice = i18n.Key.draft_memory;
                bar.end();
                return;
            };
            if (!@import("../core/context.zig").fitsUser(combined, chat.config.budget())) {
                s.notice = i18n.Key.draft_too_long;
                bar.end();
                return;
            }
            if (draft.insert(draft.text().len, block) != block.len) {
                s.notice = i18n.Key.draft_failed;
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
        const frame = ui.div(c).column().sizeFull().grow().p(10).rounded(9).bg(c.theme.surface).border(c.theme.border).clip();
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
        controls.hint(c, if (l.mode == .staged) i18n.tr(.no_staged) else i18n.tr(.no_unstaged));
        return;
    }
    if (searching) {
        const summary = i18n.fmt(c, .search_stats, .{ l.results.matches.len, l.results.scanned, l.results.skipped, if (l.results.limited) i18n.tr(.search_limit) else "" });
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
                if (hit.line != 0) {
                    s.show_filter = true;
                    s.filter.set(l.path);
                }
                return;
            }
        }
        return;
    }
    if (s.show_filter and l.mode != .directory) {
        const search_box = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(32).rounded(8).bg(c.theme.surface).border(c.theme.border);
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = p.hint });
        _ = ui.textField(c, &s.filter, .{ .bare = true, .size = 12.5, .width = .fill, .placeholder = if (reviewing) i18n.tr(.filter_git) else i18n.tr(.search_in_file) });
        search_box.end();
    }
    if (l.mode == .file and s.confirm_git) {
        const confirm = ui.div(c).column().wFull().grow().gap(10).scrollY();
        defer confirm.end();
        s.writeGit(c, chat, l);
        return;
    }
    if (l.mode == .file) {
        if (l.parent) |parent| {
            _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = @min(150, c.size.h * 0.19) }, .gap = 10 }, parent.path);
            defer ui.end(c);
            if (s.tree(c, p, chat, parent, l.path, "", 0)) return;
        }
        const row = ui.div(c).row().wFull().itemsCenter().gap(6).wrapRows(4);
        defer row.end();
        controls.badge(c, i18n.fmt(c, .read_only, .{l.text.len}), p.inset, c.theme.muted, p.divider);
        ui.div(c).grow().end();
        if (ui.button(c, i18n.tr(.insert_path), .{ .variant = .secondary, .size = 12, .focusable = true }).clicked) {
            const ref = c.print("{s}@{s} ", .{ if (draft.text().len == 0) "" else " ", l.path });
            if (draft.insert(draft.text().len, ref) != ref.len) {
                s.notice = i18n.Key.draft_failed;
                return;
            }
            draft.want_caret = draft.text().len;
            draft.focus();
            s.owner = null;
            return;
        }
        if (s.git_result == null and !s.confirm_git) s.writeGit(c, chat, l);
        if (chat.history.items.len != 0 and ui.button(c, i18n.tr(.undo_preview), .{ .variant = .ghost, .size = 12, .disabled = chat.job != null, .focusable = true }).clicked) {
            const prior = @import("../runtime/recovery.zig").undoDraft(c.alloc(), chat.history.items, l.path, l.text) catch {
                s.notice = .undo_unavailable;
                return;
            };
            s.editor.begin(prior) catch {
                s.notice = .edit_memory;
                return;
            };
            s.editor.baseline = l.text;
            s.editor.notice = .undo_pending;
            c.changed = true;
            return;
        }
        if (ui.button(c, i18n.tr(.edit), .{ .variant = .primary, .size = 12, .disabled = chat.job != null, .focusable = true }).clicked) {
            s.editor.begin(l.text) catch {
                s.notice = i18n.Key.edit_memory;
            };
            c.changed = true;
            return;
        }
    }
    const query = s.filter.text();
    ui.key(c, if (l.mode == .directory) "tree" else c.print("{s}:{s}", .{ @tagName(l.mode), l.path }));
    var matches: usize = 0;
    if (reviewing) {
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 10 });
        defer ui.end(c);
        const output = ui.div(c).column().wFull().gap(10);
        defer output.end();
        const diff = @import("workspace_diff.zig");
        if (l.mode == .staged and l.text.len > 0) s.writeGit(c, chat, l);
        if (l.mode == .status) return diff.status(c, p, l.text, query, &s.commit);
        c.node(output.index).style.selectable = true;
        return diff.annotated(c, p, l.text, query, draft);
    }
    if (l.mode == .directory) {
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 10 });
        defer ui.end(c);
        var root = l;
        if (query.len == 0) while (root.parent) |parent| {
            root = parent;
        };
        _ = s.tree(c, p, chat, root, l.path, query, 0);
    } else {
        const frame = ui.div(c).column().sizeFull().grow().p(10).rounded(9).bg(c.theme.surface).border(c.theme.border).clip();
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
                ui.text(c, i18n.tr(.match_limit), .{ .size = 12, .wrap = true, .color = p.hint });
                break;
            }
            matches += 1;
            const text = c.print("{d:4}  {s}", .{ number, std.mem.trimEnd(u8, line, "\r") });
            ui.text(c, text, .{ .size = 12, .mono = true, .wrap = true, .leading = 1.55 });
        }
        if (matches == 0) ui.text(c, i18n.tr(.no_matches), .{ .size = 12.5, .color = p.hint });
    }
}

fn tree(s: *Files, c: *ui.Context, p: Palette, chat: *Chat, dir: *Load, expanded: []const u8, query: []const u8, depth: usize) bool {
    if (dir.listing.limited) ui.text(c, i18n.tr(.folder_limit), .{ .size = 11.5, .color = p.hint });
    if (dir.listing.skipped > 0) ui.text(c, i18n.fmt(c, .skipped_items, .{dir.listing.skipped}), .{ .size = 11.5, .color = p.hint });
    var found = false;
    for (dir.listing.items) |item| {
        if (std.ascii.findIgnoreCase(item.name, query) == null) continue;
        found = true;
        const path = if (dir.path.len == 0) item.name else c.print("{s}/{s}", .{ dir.path, item.name });
        const open = item.directory and std.mem.startsWith(u8, expanded, path) and (expanded.len == path.len or expanded[path.len] == '/');
        const selected = !item.directory and std.mem.eql(u8, expanded, path);
        ui.key(c, path);
        const indent = ui.div(c).row().wFull().pl(@as(f32, @floatFromInt(@min(depth, 6))) * 12);
        const row = ui.div(c).row().control().grow().itemsCenter().gap(8).px(11).py(10).rounded(9).bg(c.theme.surface).border(if (selected) p.ring else c.theme.border);
        c.addA11y(row.index, .button, item.name, path, open or selected, true);
        const it = c.interact(row.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = row.bg(p.hover).border(if (it.focus_visible) p.ring else p.outline);
        if (item.directory) ui.icon(c, if (open) "chevron.down" else "chevron.right", .{ .size = 10, .color = p.hint });
        ui.icon(c, if (item.directory) "folder" else "doc.text", .{ .size = 13, .color = c.theme.muted });
        const name = ui.div(c).column().grow();
        ui.text(c, item.name, .{ .size = 12, .mono = true, .weight = .medium, .wrap = true });
        name.end();
        const ext = std.fs.path.extension(item.name);
        if (!item.directory and ext.len > 1 and ext.len <= 9) controls.badge(c, ext[1..], p.inset, p.hint, p.divider);
        row.end();
        indent.end();
        if (it.clicked) {
            s.navigate(c, chat, if (open) dir.path else path, if (item.directory) .directory else .file);
            return true;
        }
        if (open) {
            var child = s.job.?;
            while (child.parent != dir) child = child.parent orelse break;
            if (child.parent == dir and s.tree(c, p, chat, child, expanded, query, depth + 1)) return true;
        }
    }
    if (!found) ui.text(c, i18n.tr(if (query.len == 0) .folder_empty else .no_matches), .{ .size = 12, .color = p.hint });
    return false;
}
