const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const i18n = @import("../i18n.zig");
const tr = i18n.tr;
const Palette = @import("theme.zig").Palette;
const Composer = @import("composer.zig");
const controls = @import("controls.zig");
const runtime = @import("../runtime.zig");
const Icon = @import("composer_icons.zig").Icon;
const Text = []const u8;

fn close(s: *Composer, c: *ui.Context, draft: *ui.TextBuffer) void {
    s.open = false;
    draft.focus();
    c.changed = true;
}

pub fn accessLabel(mode: runtime.permissions.Mode) Text {
    return tr(switch (mode) {
        .ask => .approve_each,
        .automatic => .access_auto,
        .full => .access_full,
    });
}

pub fn access(s: *Composer, c: *ui.Context, p: Palette, draft: *ui.TextBuffer, ctrl: *runtime.Controller, launcher: bool) void {
    const permissions = &ctrl.permissions;
    const current = permissions.mode;
    const active = s.open and s.popup_kind == .access;
    const label = accessLabel(current);
    const hint = tr(.access_picker);
    const trigger = ui.div(c).row().control().itemsCenter().h(27).px(8).roundedFull().tooltip(hint, .{});
    const hit = c.interact(trigger.index, .{ .focusable = true });
    c.addA11y(trigger.index, .button, hint, label, active, true);
    if (active or hit.hovered or hit.focus_visible) _ = trigger.bg(p.hover);
    if (hit.focus_visible) _ = trigger.border(p.ring);
    const color = if (current == .full) p.warning else c.theme.muted;
    ui.text(c, label, .{ .size = 12.5, .color = color });
    trigger.end();
    if (hit.clicked) {
        s.open = true;
        s.popup_kind = .access;
        s.confirm_full = false;
        c.changed = true;
    }
    if (!active) return;
    const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
    const dismiss = shield.clicked() or controls.escape(c);
    shield.end();
    if (dismiss) return close(s, c, draft);
    const popup = nanoui.kit.popover(c, "access-options", &s.open, c.rects.get(trigger.id()), .{
        .placement = if (launcher) .bottom_start else .top_start,
        .width = @min(306, c.size.w - 24),
        .padding = 8,
        .dismissable = false,
    }) orelse return;
    defer popup.end();
    _ = popup.div.glass(.{ .style = .frost, .blur = 5, .tint = p.elevated.alpha(if (c.theme.dark) 0.49 else 0.62) }).border(p.divider.alpha(0.7)).rounded(16).gap(2);
    if (s.confirm_full) {
        ui.key(c, "full-warning");
        ui.text(c, tr(.access_warning), .{ .size = 12.5, .wrap = true, .leading = 1.45 });
        const buttons = ui.div(c).row().wFull().justifyEnd().gap(6).pt(6);
        defer buttons.end();
        if (ui.button(c, tr(.cancel), .{ .variant = .secondary, .size = 12, .focusable = true }).clicked) return close(s, c, draft);
        if (ui.button(c, tr(.access_confirm), .{ .size = 12, .focusable = true }).clicked) {
            permissions.setMode(.full);
            close(s, c, draft);
        }
        return;
    }
    for ([_]runtime.permissions.Mode{ .ask, .automatic, .full }) |mode| {
        const selected = current == mode;
        const detail = tr(switch (mode) {
            .ask => .access_ask_detail,
            .automatic => .access_auto_detail,
            .full => .access_full_detail,
        });
        ui.key(c, @tagName(mode));
        const row = ui.div(c).row().control().wFull().itemsCenter().gap(8).px(7).py(5).rounded(9);
        defer row.end();
        c.addA11y(row.index, .button, accessLabel(mode), detail, selected, true);
        const it = c.interact(row.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = row.bg(p.hover);
        if (it.focus_visible) _ = row.border(p.ring);
        const body = ui.div(c).column().grow().gap(3);
        ui.text(c, accessLabel(mode), .{ .size = 13, .weight = .medium, .color = if (mode == .full) p.warning else c.theme.text });
        ui.text(c, detail, .{ .size = 11.5, .wrap = true, .leading = 1.4, .color = c.theme.muted });
        body.end();
        if (selected) Icon.check.draw(c, 14, if (mode == .full) p.warning else c.theme.text);
        if (it.clicked) {
            if (mode == .full and !selected) {
                s.confirm_full = true;
                c.changed = true;
            } else {
                permissions.setMode(mode);
                close(s, c, draft);
            }
            return;
        }
    }
}
