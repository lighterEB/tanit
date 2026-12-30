//! Project creation for local folders, Git repositories, and remote hosts.
const std = @import("std");
const ui = @import("nanoui").ui;
const i18n = @import("../i18n.zig");
const Projects = @import("../runtime/projects.zig");
const Chat = @import("../core/chat.zig");
const controls = @import("controls.zig");
const Palette = @import("theme.zig").Palette;
const Form = @This();

visible: bool = false,
source: Projects.Source = .local,
name: ui.TextBuffer = .{},
other_paths: [16]ui.TextBuffer = @splat(.{}),
other_count: usize = 1,
paths: [16]ui.TextBuffer = @splat(.{}),
count: usize = 1,
clone_dir: ui.TextBuffer = .{},
repos: [16]ui.TextBuffer = @splat(.{}),
repo_count: usize = 1,
remote_host: ui.TextBuffer = .{},
notice: ?i18n.Key = null,
job: ?std.Io.Future(anyerror!void) = null,
resolved: std.heap.ArenaAllocator.State = .init,
canonical: [16][]const u8 = undefined,
canonical_count: usize = 0,
done: std.Io.Event = .unset,

pub fn show(self: *Form) void {
    self.visible = true;
    self.source = .local;
    self.name.clear();
    for (&self.paths) |*path| path.clear();
    self.count = 1;
    self.other_count = 1;
    for (&self.other_paths) |*path| path.clear();
    self.clone_dir.clear();
    for (&self.repos) |*repo| repo.clear();
    self.repo_count = 1;
    self.remote_host.clear();
    self.canonical_count = 0;
    self.notice = null;
}

pub fn deinit(self: *Form, io: std.Io, allocator: std.mem.Allocator) void {
    if (self.job) |*job| job.cancel(io) catch {};
    var arena = self.resolved.promote(allocator);
    arena.deinit();
    self.name.deinit();
    self.clone_dir.deinit();
    self.remote_host.deinit();
    for (&self.paths) |*path| path.deinit();
    for (&self.other_paths) |*path| path.deinit();
    for (&self.repos) |*repo| repo.deinit();
}

fn repoName(raw: []const u8) ![]const u8 {
    const trimmed = std.mem.trimEnd(u8, std.mem.trim(u8, raw, " \t"), "/");
    if (trimmed.len == 0 or trimmed[0] == '-' or std.mem.findAny(u8, trimmed, " \t\r\n\x00") != null) return error.InvalidProject;
    const sep = std.mem.findScalarLast(u8, trimmed, '/') orelse std.mem.findScalarLast(u8, trimmed, ':') orelse return error.InvalidProject;
    var base = trimmed[sep + 1 ..];
    if (std.mem.endsWith(u8, base, ".git")) base = base[0 .. base.len - 4];
    if (base.len == 0 or std.mem.eql(u8, base, ".") or std.mem.eql(u8, base, "..") or std.mem.findAny(u8, base, "/\\\x00") != null) return error.InvalidProject;
    return base;
}

fn validate(self: *Form, io: std.Io, allocator: std.mem.Allocator) anyerror!void {
    defer self.done.set(io);
    var arena = self.resolved.promote(allocator);
    defer self.resolved = arena.state;
    _ = arena.reset(.free_all);
    const alloc = arena.allocator();
    switch (self.source) {
        .local => {
            for (self.paths[0..self.count], 0..) |*path, i| {
                const value = std.mem.trim(u8, path.text(), " \t");
                if (!std.fs.path.isAbsolute(value) or std.mem.findAny(u8, value, "\x00\r\n") != null) return error.InvalidProject;
                const dir = try std.Io.Dir.openDirAbsolute(io, value, .{ .follow_symlinks = false });
                defer dir.close(io);
                var buf: [std.fs.max_path_bytes]u8 = undefined;
                self.canonical[i] = try alloc.dupe(u8, buf[0..try dir.realPath(io, &buf)]);
            }
            self.canonical_count = self.count;
        },
        .git => {
            const dest_raw = std.mem.trim(u8, self.clone_dir.text(), " \t");
            if (!std.fs.path.isAbsolute(dest_raw) or std.mem.findAny(u8, dest_raw, "\x00\r\n") != null) return error.InvalidProject;
            const dest_dir = std.Io.Dir.cwd().createDirPathOpen(io, dest_raw, .{}) catch return error.InvalidProject;
            defer dest_dir.close(io);
            var env = std.process.Environ.Map.init(alloc);
            defer env.deinit();
            try env.put("GIT_TERMINAL_PROMPT", "0");
            for (self.repos[0..self.repo_count], 0..) |*repo, i| {
                const url = std.mem.trim(u8, repo.text(), " \t");
                const name = try repoName(url);
                const target = try std.fs.path.join(alloc, &.{ dest_raw, name });
                const git_dir = try std.fs.path.join(alloc, &.{ target, ".git" });
                const already = blk: {
                    const existing = std.Io.Dir.openDirAbsolute(io, git_dir, .{ .follow_symlinks = false }) catch break :blk false;
                    existing.close(io);
                    break :blk true;
                };
                if (!already) {
                    const result = std.process.run(alloc, io, .{
                        .argv = &.{ "git", "clone", "--", url, target },
                        .environ_map = &env,
                        .stdout_limit = .limited(64 * 1024),
                        .stderr_limit = .limited(64 * 1024),
                        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(120) } },
                    }) catch return error.CloneFailed;
                    if (!result.term.success()) return error.CloneFailed;
                }
                const dir = std.Io.Dir.openDirAbsolute(io, target, .{ .follow_symlinks = false }) catch return error.CloneFailed;
                defer dir.close(io);
                var buf: [std.fs.max_path_bytes]u8 = undefined;
                self.canonical[i] = try alloc.dupe(u8, buf[0..try dir.realPath(io, &buf)]);
            }
            self.canonical_count = self.repo_count;
        },
        .remote => {
            const host = std.mem.trim(u8, self.remote_host.text(), " \t");
            if (host.len == 0 or std.mem.findAny(u8, host, " \t\r\n\x00") != null) return error.InvalidRemote;
            for (self.paths[0..self.count], 0..) |*path, i| {
                const value = std.mem.trim(u8, path.text(), " \t");
                if (value.len == 0 or std.mem.findAny(u8, value, "\x00\r\n") != null) return error.InvalidRemote;
                self.canonical[i] = try alloc.dupe(u8, value);
            }
            self.canonical_count = self.count;
        },
    }
}

fn caption(c: *ui.Context, key: i18n.Key) void {
    const label = ui.div(c).row().h(17).itemsCenter();
    defer label.end();
    ui.text(c, i18n.tr(key), .{ .size = 12, .weight = .semibold });
}

pub fn draw(self: *Form, c: *ui.Context, p: Palette, chat: *Chat, projects: *Projects) ?[]const u8 {
    const shade = ui.div(c).fixed().layer(1).column().sizeFull().center().bg(ui.Color.black.alpha(if (c.theme.dark) 0.56 else 0.24)).occlude();
    defer shade.end();
    const compact = c.size.h < 560 or c.size.w < 540;
    const card = ui.div(c).column().gap(13).bg(p.elevated);
    if (compact) {
        _ = card.sizeFull().px(16).pt(if (c.size.h < 560) 34 else 40).pb(14);
    } else {
        _ = card.w(504).maxH(c.size.h - 48).p(18).rounded(13).border(p.outline).shadowLg();
    }
    defer card.end();
    if (self.job) |*job| {
        if (!self.done.isSet()) {
            c.frameIn(0.03);
            ui.text(c, i18n.tr(if (self.source == .git) .project_cloning else .loading), .{ .size = 13 });
            return null;
        }
        const checked = job.await(chat.io);
        self.job = null;
        if (checked) |_| {
            const host = if (self.source == .remote) self.remote_host.text() else "";
            if (projects.add(chat.allocator, .{
                .name = self.name.text(),
                .roots = self.canonical[0..self.canonical_count],
                .source = self.source,
                .remote_host = host,
            })) |_| {
                self.visible = false;
                c.changed = true;
                if (self.source == .remote) return null;
                return projects.items.items[projects.items.items.len - 1].roots[0];
            } else |err| self.notice = switch (err) {
                error.DuplicateProject => .duplicate_workspace,
                error.OutOfMemory => .no_memory,
                error.InvalidRemote => .project_remote_invalid,
                else => .project_invalid,
            };
        } else |err| self.notice = switch (err) {
            error.CloneFailed => .project_clone_failed,
            error.InvalidRemote => .project_remote_invalid,
            else => .project_invalid,
        };
    }
    const outside = if (c.rects.get(card.id())) |r| c.input.pressed and !r.contains(c.input.mouse) else false;
    const header = ui.div(c).row().wFull().itemsCenter().justifyBetween().h(24);
    ui.text(c, i18n.tr(.project_create), .{ .size = 14.5, .weight = .semibold });
    const close = controls.iconButton(c, p, "xmark", i18n.tr(.close), false);
    header.end();
    if (close or outside or controls.escape(c)) {
        self.visible = false;
        c.changed = true;
        return null;
    }
    const body = ui.div(c).column().wFull().gap(13).clip();
    if (compact) {
        _ = body.grow();
    } else {
        _ = body.maxH(c.size.h - 205);
    }
    c.node(body.index).style.scroll = true;
    const old_count = if (self.source == .git) self.repo_count else self.count;
    const old_source = self.source;
    {
        const field = ui.div(c).column().wFull().gap(5);
        defer field.end();
        caption(c, .project_label);
        const box = ui.div(c).row().wFull().h(32).px(10).itemsCenter().rounded(7).bg(c.theme.surface);
        const name = ui.textField(c, &self.name, .{ .bare = true, .label = i18n.tr(.project_label), .placeholder = i18n.tr(.project_placeholder), .width = .fill, .size = 12.5 });
        _ = box.border(if (name.focused) p.ring else p.outline);
        box.end();
    }
    {
        const field = ui.div(c).column().wFull().gap(5);
        defer field.end();
        caption(c, .project_source);
        const track = controls.segmentTrack(c, p).wFull();
        defer track.end();
        inline for (.{ Projects.Source.local, Projects.Source.git, Projects.Source.remote }, .{ i18n.Key.project_local, i18n.Key.project_repo, i18n.Key.project_remote }) |src, key| {
            const active = self.source == src;
            ui.key(c, @tagName(src));
            const seg = ui.div(c).row().control().grow().center().h(26).px(8).rounded(6);
            if (active) _ = seg.bg(c.theme.surface).shadowSm();
            const it = c.interact(seg.index, .{ .focusable = true });
            c.addA11y(seg.index, .button, i18n.tr(key), "", active, true);
            if (!active and (it.hovered or it.focus_visible)) _ = seg.bg(p.hover);
            ui.text(c, i18n.tr(key), .{ .size = 12, .weight = if (active) .semibold else .medium, .color = if (active) c.theme.text else c.theme.muted });
            seg.end();
            if (it.clicked and !active) {
                if ((self.source == .remote) != (src == .remote)) {
                    std.mem.swap(@TypeOf(self.paths), &self.paths, &self.other_paths);
                    std.mem.swap(usize, &self.count, &self.other_count);
                }
                self.source = src;
                self.notice = null;
                c.changed = true;
            }
        }
    }
    switch (self.source) {
        .local => self.drawPaths(c, p, chat, false),
        .git => self.drawGit(c, p, chat),
        .remote => {
            const host_field = ui.div(c).column().wFull().gap(5);
            caption(c, .project_remote_host);
            const hbox = ui.div(c).row().wFull().h(32).px(10).itemsCenter().rounded(7).bg(c.theme.surface);
            const h = ui.textField(c, &self.remote_host, .{ .bare = true, .label = i18n.tr(.project_remote_host), .placeholder = i18n.tr(.project_remote_host_placeholder), .width = .fill, .size = 12, .mono = true });
            _ = hbox.border(if (h.focused) p.ring else p.outline);
            hbox.end();
            host_field.end();
            self.drawPaths(c, p, chat, true);
        },
    }
    body.end();
    if (old_source != self.source) {
        ui.setScrollOffset(c, body.id(), .y, 0);
    } else if ((if (self.source == .git) self.repo_count else self.count) > old_count) {
        ui.scrollToEnd(c, body.id());
    }
    if (self.notice) |key| ui.text(c, i18n.tr(key), .{ .size = 12, .color = c.theme.danger, .wrap = true });
    const actions = ui.div(c).row().wFull().pt(4).justifyEnd().gap(8);
    defer actions.end();
    if (ui.button(c, i18n.tr(.cancel), .{ .variant = .secondary, .size = 12 }).clicked) self.visible = false;
    if (ui.button(c, i18n.tr(.project_save), .{ .variant = .primary, .size = 12 }).clicked) {
        self.done.reset();
        self.job = chat.io.concurrent(validate, .{ self, chat.io, chat.allocator }) catch {
            self.notice = .load_failed;
            return null;
        };
        c.changed = true;
    }
    return null;
}

fn drawPaths(self: *Form, c: *ui.Context, p: Palette, chat: *Chat, remote: bool) void {
    const field = ui.div(c).column().wFull().gap(5);
    defer field.end();
    const label = ui.div(c).row().wFull().itemsCenter().justifyBetween();
    caption(c, if (remote) .project_remote_dirs else .project_dirs);
    ui.text(c, i18n.fmt(c, .project_count, .{self.count}), .{ .size = 11, .color = p.hint });
    label.end();
    const rows = ui.div(c).column().wFull().gap(6);
    for (self.paths[0..self.count], 0..) |*path, i| {
        ui.keyInt(c, i);
        const row = ui.div(c).row().wFull().h(32).itemsCenter().gap(6);
        defer row.end();
        const input = ui.div(c).row().grow().h(30).px(10).itemsCenter().rounded(7).border(p.outline).bg(c.theme.surface);
        const ph = if (remote) "/srv/shop/web" else if (@import("builtin").os.tag == .windows) "C:\\Projects\\app" else "/Users/dev/Projects/app";
        _ = ui.textField(c, path, .{ .bare = true, .label = i18n.tr(if (remote) .project_remote_dirs else .project_dirs), .placeholder = ph, .width = .fill, .size = 12, .mono = true });
        input.end();
        if (!remote and iconButton(c, p, "folder", .project_browse, false)) {
            if (@import("project.zig").pick(chat)) |selected| {
                defer chat.allocator.free(selected);
                path.set(selected);
                if (self.name.text().len == 0) self.name.set(std.fs.path.basename(selected));
            }
        }
        if (self.count > 1 and controls.iconButton(c, p, "trash", i18n.tr(.remove), false)) {
            for (i..self.count - 1) |j| std.mem.swap(ui.TextBuffer, &self.paths[j], &self.paths[j + 1]);
            self.count -= 1;
            self.paths[self.count].clear();
            break;
        }
    }
    rows.end();
    const add = ui.div(c).row().wFull().itemsCenter().gap(10);
    defer add.end();
    if (iconButton(c, p, "plus", .project_add, self.count == self.paths.len)) {
        self.count += 1;
        self.paths[self.count - 1].focus();
        c.changed = true;
    }
    ui.text(c, i18n.tr(if (remote) .project_remote_hint else .root_hint), .{ .size = 11, .color = p.hint, .wrap = true });
}

fn drawGit(self: *Form, c: *ui.Context, p: Palette, chat: *Chat) void {
    {
        const dest = ui.div(c).column().wFull().gap(5);
        defer dest.end();
        caption(c, .project_clone_dir);
        const row = ui.div(c).row().wFull().h(32).itemsCenter().gap(6);
        defer row.end();
        const input = ui.div(c).row().grow().h(30).px(10).itemsCenter().rounded(7).border(p.outline).bg(c.theme.surface);
        _ = ui.textField(c, &self.clone_dir, .{ .bare = true, .label = i18n.tr(.project_clone_dir), .placeholder = if (@import("builtin").os.tag == .windows) "C:\\Projects" else "/Users/dev/Projects", .width = .fill, .size = 12, .mono = true });
        input.end();
        if (iconButton(c, p, "folder", .project_browse, false)) {
            if (@import("project.zig").pick(chat)) |selected| {
                defer chat.allocator.free(selected);
                self.clone_dir.set(selected);
            }
        }
    }
    const field = ui.div(c).column().wFull().gap(5);
    defer field.end();
    const label = ui.div(c).row().wFull().itemsCenter().justifyBetween();
    caption(c, .project_repo_urls);
    ui.text(c, i18n.fmt(c, .project_repo_count, .{self.repo_count}), .{ .size = 11, .color = p.hint });
    label.end();
    const rows = ui.div(c).column().wFull().gap(6);
    for (self.repos[0..self.repo_count], 0..) |*repo, i| {
        ui.keyInt(c, i);
        const row = ui.div(c).row().wFull().h(32).itemsCenter().gap(6);
        defer row.end();
        const input = ui.div(c).row().grow().h(30).px(10).itemsCenter().rounded(7).border(p.outline).bg(c.theme.surface);
        _ = ui.textField(c, repo, .{ .bare = true, .label = i18n.tr(.project_repo_urls), .placeholder = "https://github.com/org/repo.git", .width = .fill, .size = 12, .mono = true });
        input.end();
        if (self.repo_count > 1 and controls.iconButton(c, p, "trash", i18n.tr(.remove), false)) {
            for (i..self.repo_count - 1) |j| std.mem.swap(ui.TextBuffer, &self.repos[j], &self.repos[j + 1]);
            self.repo_count -= 1;
            self.repos[self.repo_count].clear();
            break;
        }
    }
    rows.end();
    const add = ui.div(c).row().wFull().itemsCenter().gap(10);
    defer add.end();
    if (iconButton(c, p, "plus", .project_add_repo, self.repo_count == self.repos.len)) {
        self.repo_count += 1;
        self.repos[self.repo_count - 1].focus();
        c.changed = true;
    }
    ui.text(c, i18n.tr(.project_git_hint), .{ .size = 11, .color = p.hint, .wrap = true });
}

fn iconButton(c: *ui.Context, p: Palette, icon: []const u8, key: i18n.Key, disabled: bool) bool {
    const is_add = key == .project_add or key == .project_add_repo;
    const row = ui.div(c).row().itemsCenter().control().h(if (is_add) 24 else 30).px(8).gap(5).border(p.outline).rounded(6);
    defer row.end();
    const it = c.interact(row.index, .{ .focusable = !disabled });
    c.addA11y(row.index, .button, i18n.tr(key), "", false, !disabled);
    if (it.hovered or it.focus_visible) _ = row.bg(p.hover);
    ui.icon(c, icon, .{ .size = 11, .color = p.hint });
    ui.text(c, i18n.tr(key), .{ .size = 11.5, .weight = .medium, .color = if (disabled) p.hint else c.theme.text });
    return it.clicked and !disabled;
}
