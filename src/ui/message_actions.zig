//! Desktop-only message metadata and actions. Local clock values never enter model requests.
const std = @import("std");
const ui = @import("nanoui").ui;
const i18n = @import("../i18n.zig");
const Palette = @import("theme.zig").Palette;

pub fn record(times: *std.ArrayList(?u16), a: std.mem.Allocator, count: usize) !void {
    const previous = times.items.len;
    if (previous >= count) return;
    try times.resize(a, count);
    const now = @import("../core/local_time.zig").now();
    @memset(times.items[previous..], if (now) |t| t.hour * 60 + t.minute else null);
}

pub const Feedback = struct { id: u64, until: f64 };

pub const Action = enum { none, branch, edit, regenerate };
pub fn draw(c: *ui.Context, p: Palette, block: ui.Div, feedback: *?Feedback, content: []const u8, user: bool, minute: ?u16, model: ?[]const u8, can_branch: bool) Action {
    const bar = ui.div(c).row().wFull().h(24).gap(4).itemsCenter();
    defer bar.end();
    if (user) _ = bar.justifyEnd();
    const copied = if (feedback.*) |f| f.id == block.id() and f.until > c.time else false;
    if (copied) c.frameIn(@floatCast(feedback.*.?.until - c.time));
    var visible = copied or if (c.rects.get(block.id())) |rect| rect.contains(c.input.mouse) else false;
    const label = i18n.tr(if (copied) .message_copied else if (user) .copy_message else .copied_markdown);
    const copy = ui.div(c).control().size(24, 24).center().rounded(6).tooltip(label, .{});
    c.addA11y(copy.index, .button, label, "", false, true);
    const hit = c.interact(copy.index, .{ .focusable = true });
    if (hit.hovered or hit.focus_visible) {
        visible = true;
        _ = copy.bg(p.hover);
    }
    if (hit.clicked) {
        c.clipboard.write(c.clipboard.ctx, content);
        feedback.* = .{ .id = block.id(), .until = c.time + 1.5 };
        c.changed = true;
    }
    ui.icon(c, if (copied) "checkmark" else "doc.on.doc", .{ .size = 12, .color = if (copied or hit.hovered) c.theme.text else c.theme.muted });
    copy.end();

    var action: Action = .none;
    if (can_branch) {
        const hint = i18n.tr(.branch_from_reply);
        const button = ui.div(c).control().size(24, 24).center().rounded(6).tooltip(hint, .{});
        defer button.end();
        c.addA11y(button.index, .button, hint, "", false, true);
        const it = c.interact(button.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) {
            visible = true;
            _ = button.bg(p.hover);
        }
        @import("composer_icons.zig").Icon.branch.draw(c, 14, if (it.hovered) c.theme.text else c.theme.muted);
        if (it.clicked) action = .branch;
    }
    if (user or can_branch) {
        const hint = i18n.tr(if (user) .edit_in_branch else .regenerate_in_branch);
        const button = ui.div(c).control().size(24, 24).center().rounded(6).tooltip(hint, .{});
        defer button.end();
        c.addA11y(button.index, .button, hint, "", false, true);
        const it = c.interact(button.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) {
            visible = true;
            _ = button.bg(p.hover);
        }
        ui.icon(c, if (user) "pencil" else "arrow.clockwise", .{ .size = 12, .color = if (it.hovered) c.theme.text else c.theme.muted });
        if (it.clicked) action = if (user) .edit else .regenerate;
    }
    if (minute) |m| ui.text(c, c.print("{d:0>2}:{d:0>2}", .{ m / 60, m % 60 }), .{ .size = 11.5, .color = c.theme.muted });
    if (model) |name| {
        const caption = ui.div(c).row().grow().pl(4).tooltip(name, .{});
        defer caption.end();
        ui.text(c, name, .{ .size = 11.5, .color = c.theme.muted, .truncate = .middle });
    }
    if (!visible) _ = bar.opacity(0);
    return action;
}
