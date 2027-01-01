//! Workspace chrome. File and workflow hosts retain their own I/O and permissions.
const std = @import("std");
const ui = @import("nanoui").ui;
const controls = @import("controls.zig");
const i18n = @import("../i18n.zig");
const Palette = @import("theme.zig").Palette;
const Panel = @This();

pub const Tab = enum { review, files, git, jobs, browser, workflow, board };
const Icon = @import("composer_icons.zig").Icon;
const Entry = struct { tab: Tab, label: i18n.Key, icon: Icon, description: i18n.Key };
const entries = [_]Entry{
    .{ .tab = .review, .label = .workspace_review, .icon = .review, .description = .review_hint },
    .{ .tab = .files, .label = .files, .icon = .file, .description = .ws_files_hint },
    .{ .tab = .git, .label = .workspace_git, .icon = .branch, .description = .git_hint },
    .{ .tab = .jobs, .label = .ws_terminal, .icon = .terminal, .description = .ws_terminal_hint },
    .{ .tab = .browser, .label = .ws_browser, .icon = .globe, .description = .ws_browser_hint },
    .{ .tab = .workflow, .label = .workflow, .icon = .bot, .description = .workflow_hint },
    .{ .tab = .board, .label = .board, .icon = .plan, .description = .board_hint },
};

owner: ?usize = null,
hidden: bool = false,
active: ?Tab = null,
tabs: std.EnumSet(Tab) = .{},
order: [entries.len]Tab = undefined,
closing: ?Tab = null,
reveal: bool = false,
width: f32 = 480,
menu: bool = false,

pub fn close(s: *Panel) void {
    s.* = .{ .width = s.width };
}

pub fn activate(s: *Panel, id: usize, tab: Tab) void {
    if (s.owner != id) s.close();
    s.owner = id;
    s.hidden = false;
    s.active = tab;
    if (s.closing) |old| if (old != tab) {
        s.remove(old);
    };
    s.closing = null;
    if (!s.tabs.contains(tab)) {
        s.order[s.tabs.count()] = tab;
        s.tabs.insert(tab);
    }
    s.reveal = true;
    s.menu = false;
}

fn remove(s: *Panel, tab: Tab) void {
    const ordered = s.order[0..s.tabs.count()];
    const idx = std.mem.findScalar(Tab, ordered, tab).?;
    std.mem.copyForwards(Tab, ordered[idx .. ordered.len - 1], ordered[idx + 1 ..]);
    s.tabs.remove(tab);
}

pub fn titleFor(tab: Tab) []const u8 {
    return i18n.tr(entries[@backingInt(tab)].label);
}

fn availableTab(tab: Tab, bound: bool) bool {
    return bound or tab == .jobs or tab == .browser or tab == .workflow or tab == .board;
}

pub fn divider(s: *Panel, c: *ui.Context, p: Palette, available: f32) void {
    const hit = ui.div(c).row().control().w(5).hFull().bg(p.inset);
    defer hit.end();
    const it = hit.interaction();
    if (it.hovered or it.pressed) c.cursor = .resize_left_right;
    if (it.pressed) {
        s.width = std.math.clamp(c.size.w - c.input.mouse.x - 2, 320, @min(680, available - 365));
        c.changed = true;
    }
    ui.div(c).w(1).hFull().bg(if (it.hovered or it.pressed) p.ring else c.theme.border).end();
}

pub const Action = union(enum) { select: Tab, empty, close };

pub fn bar(s: *Panel, c: *ui.Context, p: Palette, width: f32, full: bool, bound: bool) ?Action {
    const mac = @import("builtin").os.tag == .macos;
    const row = ui.div(c).row().wFull().h(44).pl(if (full and mac and c.size.w < 820) 76 else 8).pr(if (!mac) 144 else 8).gap(2).itemsCenter().windowDrag();
    defer row.end();
    // If the host couldn't switch (e.g. pending I/O), keep the current tab.
    s.closing = null;
    const strip = ui.div(c).row().h(30).grow().gap(2).itemsCenter().clip();
    c.node(strip.index).style.scroll_x = true;
    c.node(strip.index).style.scroll_bar = false;
    var ended = false;
    defer if (!ended) strip.end();
    const ordered = s.order[0..s.tabs.count()];
    for (ordered, 0..) |id, index| {
        const entry = entries[@backingInt(id)];
        const active = id == s.active;
        ui.keyInt(c, @backingInt(entry.tab));
        const tab = ui.div(c).row().itemsCenter().h(28).rounded(7).gap(5).pl(9).pr(8);
        if (active and s.reveal) {
            if (c.rects.get(strip.id())) |clip| if (c.rects.get(tab.id())) |rect| {
                const dx = if (rect.x < clip.x) rect.x - clip.x else @max(0, rect.x + rect.w - clip.x - clip.w);
                if (dx != 0) {
                    ui.setScrollOffset(c, strip.id(), .x, ui.scrollOffset(c, strip.id(), .x) + dx);
                    c.changed = true;
                }
                s.reveal = false;
            } else {
                c.changed = true;
            };
        }
        defer tab.end();
        if (active) _ = tab.bg(c.theme.surface).border(c.theme.border).shadowSm();
        const title = i18n.tr(entry.label);
        const pick = ui.div(c).row().control().itemsCenter().h(26).gap(5);
        const it = c.interact(pick.index, .{ .focusable = true });
        c.addA11y(pick.index, .button, title, "", active, true);
        if (!active and (it.hovered or it.focus_visible)) _ = tab.bg(p.hover);
        if (it.focus_visible) _ = tab.border(p.ring);
        const fg = if (active or it.hovered) c.theme.text else c.theme.muted;
        entry.icon.draw(c, 13, fg);
        if (width >= 340 or mac) ui.text(c, title, .{ .size = 12, .weight = if (active) .semibold else .medium, .color = fg });
        pick.end();
        if (it.clicked and !active) return .{ .select = entry.tab };
        const x = ui.div(c).size(16, 16).center().control().rounded(4);
        const dismiss = c.interact(x.index, .{ .focusable = true });
        c.addA11y(x.index, .button, i18n.tr(.close), title, false, true);
        if (dismiss.focus_visible) _ = x.border(p.ring);
        if (dismiss.hovered or dismiss.focus_visible) _ = x.bg(p.hover);
        Icon.x.draw(c, 11, p.hint);
        x.end();
        if (dismiss.clicked) {
            c.changed = true;
            if (!active) {
                s.remove(id);
                break;
            }
            if (ordered.len == 1) return .empty;
            s.closing = id;
            return .{ .select = if (index + 1 < ordered.len) ordered[index + 1] else ordered[index - 1] };
        }
    }
    strip.end();
    ended = true;
    if (s.active != null) {
        const add = ui.div(c).control().size(28, 28).center().rounded(7);
        const hit = c.interact(add.index, .{ .focusable = true });
        c.addA11y(add.index, .button, i18n.tr(.workspace_tools), "", s.menu, true);
        if (hit.hovered or hit.focus_visible or s.menu) _ = add.bg(p.hover);
        Icon.plus.draw(c, 13, c.theme.muted);
        add.end();
        if (hit.clicked) s.menu = !s.menu;
        if (s.menu) {
            const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
            if (shield.clicked() or controls.escape(c)) s.menu = false;
            shield.end();
            if (@import("nanoui").kit.popover(c, "workspace-tools", &s.menu, c.rects.get(add.id()), .{ .width = 190, .placement = .bottom_end })) |popup| {
                defer popup.end();
                _ = popup.div.bg(p.elevated).border(p.outline);
                for (entries) |entry| {
                    if (!availableTab(entry.tab, bound)) continue;
                    if (ui.button(c, i18n.tr(entry.label), .{ .size = 12, .variant = .ghost, .focusable = true }).clicked) return .{ .select = entry.tab };
                }
            }
        }
    }
    if (controls.iconButton(c, p, "xmark", i18n.tr(.close), false)) return .close;
    return null;
}

pub fn launcher(c: *ui.Context, p: Palette, bound: bool) ?Tab {
    const body = ui.div(c).column().sizeFull().grow().itemsCenter().gap(12).px(18).py(if (c.size.h < 560) 10 else 24).clip();
    c.node(body.index).style.scroll = true;
    if (c.size.h >= 650) _ = body.center();
    defer body.end();
    ui.text(c, i18n.tr(.panel_prompt), .{ .size = 12, .weight = .semibold, .color = p.hint });
    const list = ui.div(c).column().wFull().maxW(268).gap(6);
    defer list.end();
    for (entries) |entry| {
        if (!availableTab(entry.tab, bound)) continue;
        const row = ui.div(c).row().control().wFull().itemsCenter().px(12).py(10).gap(11).rounded(10).bg(c.theme.surface).border(c.theme.border);
        defer row.end();
        const it = c.interact(row.index, .{ .focusable = true });
        const label = i18n.tr(entry.label);
        const desc = i18n.tr(entry.description);
        c.addA11y(row.index, .button, label, desc, false, true);
        if (it.hovered or it.focus_visible) _ = row.bg(p.hover).border(if (it.focus_visible) p.ring else p.outline);
        const icon = ui.div(c).size(30, 30).rounded(8).center().bg(p.inset).border(c.theme.border);
        entry.icon.draw(c, 13, c.theme.text);
        icon.end();
        const text = ui.div(c).column().grow().gap(1);
        ui.text(c, label, .{ .size = 12.5, .weight = .semibold });
        ui.text(c, desc, .{ .size = 11, .leading = 1.35, .color = p.hint, .wrap = true });
        text.end();
        if (it.clicked) return entry.tab;
    }
    if (!bound) ui.text(c, i18n.tr(.panel_attach), .{ .size = 12, .wrap = true, .color = c.theme.muted });
    return null;
}
