const std = @import("std");
const ui = @import("nanoui").ui;
const Palette = @import("theme.zig").Palette;

const notifications = @import("notifications.zig");
pub const notify = notifications.emit;
pub const report = notifications.report;

pub fn deliver(key: *?@import("../i18n.zig").Key, kind: @import("nanoui").kit.Status) void {
    const message = key.* orelse return;
    key.* = null;
    notify(@import("../i18n.zig").tr(message), kind);
}

pub fn escape(c: *ui.Context) bool {
    if (c.edits.getPtr(c.focus)) |edit| if (edit.marked != null) return false;
    for (c.input.opsFor(c.focus)) |op| switch (op) {
        .set_marked, .unmark => return false,
        else => {},
    };
    return c.shortcut(.{ .key = ui.Shortcut.escape }) or c.input.key == .escape;
}

pub fn logo(c: *ui.Context, size: f32) void {
    _ = ui.image(c, .{
        .key = if (c.theme.dark) "tanit-dark" else "tanit",
        .bytes = if (c.theme.dark) @embedFile("tanit-dark") else @embedFile("tanit-logo"),
        .box = .{ .w = size, .h = size },
        .radius = 0,
    });
}

pub fn divider(c: *ui.Context, p: Palette) void {
    ui.div(c).wFull().h(1).bg(p.divider).end();
}

pub fn vDivider(c: *ui.Context, p: Palette, height: f32) void {
    ui.div(c).size(1, height).bg(p.divider).end();
}

pub fn sectionHead(c: *ui.Context, p: Palette, title: []const u8) void {
    const head = ui.div(c).column().wFull().gap(8);
    defer head.end();
    ui.text(c, title, .{ .size = 12, .weight = .semibold, .color = c.theme.muted });
    divider(c, p);
}

pub fn badge(c: *ui.Context, label: []const u8, bg: ui.Color, fg: ui.Color, border: ?ui.Color) void {
    var pill = ui.div(c).row().itemsCenter().justifyCenter().h(22).px(8).roundedFull().bg(bg);
    if (border) |b| pill = pill.border(b);
    defer pill.end();
    ui.text(c, label, .{ .size = 11, .weight = .medium, .color = fg });
}

pub fn disclosure(c: *ui.Context, p: Palette, title: []const u8, open: bool) bool {
    const row = ui.div(c).row().control().itemsCenter().h(26).gap(5).px(5).rounded(6);
    defer row.end();
    const hit = c.interact(row.index, .{ .focusable = true });
    c.addA11y(row.index, .button, title, "", open, true);
    if (hit.hovered) _ = row.bg(p.hover);
    if (hit.focus_visible) _ = row.border(p.ring);
    const Icon = @import("composer_icons.zig").Icon;
    const glyph: Icon = if (open) .chevDown else .chevRight;
    glyph.draw(c, 11, p.hint);
    ui.text(c, title, .{ .size = 12, .weight = .semibold, .color = c.theme.muted });
    if (hit.clicked) c.changed = true;
    return hit.clicked;
}

pub fn iconButton(c: *ui.Context, p: Palette, icon: []const u8, label: []const u8, active: bool) bool {
    const button = ui.div(c).control().size(28, 28).center().rounded(7).tooltip(label, .{});
    defer button.end();
    c.addA11y(button.index, .button, label, "", active, true);
    const it = c.interact(button.index, .{ .focusable = true });
    if (active or it.hovered or it.focus_visible) _ = button.bg(p.hover);
    if (it.clicked) {
        if (!it.focus_visible and std.mem.startsWith(u8, icon, "sidebar.")) c.focus = 0;
        c.changed = true;
    }
    const Icon = @import("composer_icons.zig").Icon;
    const fg = if (active or it.hovered) c.theme.text else c.theme.muted;
    const glyph: ?Icon = if (std.mem.eql(u8, icon, "sidebar.left")) .sidebar else if (std.mem.eql(u8, icon, "sidebar.right")) .panelRight else if (std.mem.eql(u8, icon, "sidebar.right.open")) .panelRightOpen else if (std.mem.eql(u8, icon, "xmark")) .x else if (std.mem.eql(u8, icon, "plus")) .plus else if (std.mem.eql(u8, icon, "gearshape")) .settings else null;
    if (glyph) |g| g.draw(c, if (g == .x or g == .plus) 13 else 15, fg) else ui.icon(c, icon, .{ .size = 14, .color = fg });
    return it.clicked;
}

pub fn segmentTrack(c: *ui.Context, p: Palette) ui.Div {
    return ui.div(c).row().itemsCenter().gap(2).p(2).rounded(8).bg(p.subtle).border(c.theme.border);
}

pub fn segmentItemCompact(c: *ui.Context, p: Palette, label: []const u8, active: bool, disabled: bool, pad_x: f32, font_size: f32) bool {
    const item = ui.div(c).row().control().itemsCenter().justifyCenter().h(25).px(pad_x).rounded(6).opacity(if (disabled) 0.45 else 1);
    defer item.end();
    c.addA11y(item.index, .button, label, "", active, !disabled);
    const it = c.interact(item.index, .{ .focusable = !disabled });
    if (!disabled and it.focus_visible) _ = item.border(p.ring);
    if (active) {
        _ = item.bg(p.active).shadow(.{
            .color = c.theme.shadow.alpha(if (c.theme.dark) 0.8 else 0.75),
            .blur = 3,
            .y = 1,
        });
    } else if (!disabled and (it.hovered or it.focus_visible)) {
        _ = item.bg(p.hover);
    }
    ui.text(c, label, .{
        .size = font_size,
        .weight = if (active) .semibold else .medium,
        .color = if (active or (!disabled and it.hovered)) c.theme.text else c.theme.muted,
    });
    if (!disabled and it.clicked) {
        c.changed = true;
        return true;
    }
    return false;
}

pub fn segmentItem(c: *ui.Context, p: Palette, label: []const u8, active: bool, disabled: bool) bool {
    return segmentItemCompact(c, p, label, active, disabled, 11, 12);
}

pub fn toggleRow(c: *ui.Context, p: Palette, title: []const u8, desc: []const u8, value: *bool, disabled: bool) bool {
    const row = ui.div(c).row().control().wFull().itemsCenter().justifyBetween().gap(16).py(9).opacity(if (disabled) 0.5 else 1);
    defer row.end();
    const it = c.interact(row.index, .{ .focusable = !disabled });
    c.addA11y(row.index, .switch_toggle, title, desc, value.*, !disabled);
    var toggled = false;
    if (!disabled and it.clicked) {
        value.* = !value.*;
        toggled = true;
        c.changed = true;
    }
    const info = ui.div(c).column().grow().gap(3);
    ui.text(c, title, .{ .size = 13.5, .weight = .medium, .color = c.theme.text });
    if (desc.len > 0) ui.text(c, desc, .{ .size = 12, .color = c.theme.muted, .wrap = true, .leading = 1.4 });
    info.end();

    const t = c.animate(it.id, 0, if (value.*) 1 else 0, 18);
    const hover = c.animate(it.id, 1, if (!disabled and it.hovered) 1 else 0, 20);
    const base_track = c.theme.track.mix(c.theme.accent, t);
    const track_bg = base_track.mix(p.focused, hover * (1 - t) * 0.45);
    const track = ui.div(c).row().size(34, 20).roundedFull().circular().bg(track_bg).pl(2 + t * 14).pt(2);
    defer track.end();
    const knob_color = ui.Color.white.mix(c.theme.accent_text, t);
    ui.div(c).size(16, 16).roundedFull().circular().bg(knob_color).shadow(.{ .color = .{ .a = 0.22 }, .blur = 2, .y = 1 }).end();
    return toggled;
}

// Loading states, empty lists and instructions remain part of the layout.
pub fn hint(c: *ui.Context, text: []const u8) void {
    ui.text(c, text, .{ .size = 12.5, .color = c.theme.muted, .wrap = true, .leading = 1.4 });
}

pub const Picker = struct {
    open: bool = false,
    cursor: usize = 0,
    pointer: ui.Point = .{ .x = 0, .y = 0 },

    pub fn draw(self: *Picker, c: *ui.Context, p: Palette, current: anytype, comptime id: []const u8, title: []const u8, accessible: []const u8, comptime label: fn (@TypeOf(current)) []const u8) ?@TypeOf(current) {
        const options = std.meta.tags(@TypeOf(current));
        const row = ui.div(c).row().wFull().wrapRows(2).gap(8).itemsCenter().justifyBetween().py(6);
        defer row.end();
        ui.text(c, title, .{ .size = 13, .weight = .medium });
        const trigger = ui.div(c).row().control().w(214).h(32).px(10).gap(8).itemsCenter().rounded(7);
        // The focused trigger otherwise consumes Return before the list can.
        const accept = self.open and c.shortcut(.{ .key = ui.Shortcut.enter });
        const it = c.interact(trigger.index, .{ .focusable = true });
        c.addA11y(trigger.index, .button, accessible, label(current), self.open, true);
        _ = trigger.bg(if (it.hovered) p.hover else c.theme.surface).border(if (self.open or it.focus_visible) p.focused else c.theme.border);
        ui.text(c, label(current), .{ .size = 13, .truncate = .ellipsis });
        ui.spacer(c);
        ui.icon(c, "chevron.down", .{ .size = 11, .color = c.theme.muted });
        trigger.end();
        if (accept) {
            self.open = false;
            return options[self.cursor];
        }
        if (it.clicked) {
            self.open = !self.open;
            self.cursor = std.mem.findScalar(@TypeOf(current), options, current) orelse 0;
            c.changed = true;
        }
        if (!self.open) return null;
        const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
        const outside = shield.clicked();
        shield.end();
        if (outside) {
            self.open = false;
            c.changed = true;
            return null;
        }
        const popup = @import("nanoui").kit.popover(c, id, &self.open, c.rects.get(trigger.id()), .{ .width = 214, .placement = .bottom_end, .padding = 5, .gap = 4 }) orelse return null;
        defer popup.end();
        if (!self.open) return null;
        _ = popup.div.bg(p.elevated).border(p.outline);
        const moved = !std.meta.eql(self.pointer, c.input.mouse);
        self.pointer = c.input.mouse;
        if (c.shortcut(.{ .key = ui.Shortcut.down })) self.cursor = (self.cursor + 1) % options.len;
        if (c.shortcut(.{ .key = ui.Shortcut.up })) self.cursor = (self.cursor + options.len - 1) % options.len;
        for (options, 0..) |kind, i| {
            ui.keyInt(c, i);
            const option = ui.div(c).row().control().wFull().h(30).px(8).itemsCenter().rounded(5);
            defer option.end();
            c.addA11y(option.index, .button, label(kind), "", current == kind, true);
            const item = option.interaction();
            if (moved and item.hovered) self.cursor = i;
            if (self.cursor == i) _ = option.bg(p.hover);
            ui.text(c, label(kind), .{ .size = 13, .truncate = .ellipsis });
            ui.spacer(c);
            if (current == kind) ui.icon(c, "checkmark", .{ .size = 12, .color = c.theme.accent });
            if (item.clicked) {
                self.open = false;
                c.changed = true;
                return kind;
            }
        }
        return null;
    }
};
