const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const Composer = @This();

model: ui.TextBuffer = .{},
editing: ui.TextBuffer = .{},
open: bool = false,
configure: bool = false,

pub fn deinit(s: *Composer) void {
    s.model.deinit();
    s.editing.deinit();
}

fn picker(s: *Composer, c: *ui.Context, p: Palette, empty: bool, width: f32) void {
    const label = if (s.model.text().len == 0) "选择模型" else s.model.text();
    const trigger = ui.div(c).row().itemsCenter().gap(6).maxW(width - 115).px(6).h(28).rounded(7).control();
    const it = c.interact(trigger.index, .{ .focusable = true });
    c.addA11y(trigger.index, .button, label, "", s.open, true);
    if (it.hovered or s.open) _ = trigger.bg(c.theme.background);
    if (it.clicked) {
        s.open = !s.open;
        if (s.open) {
            s.editing.set(s.model.text());
            s.editing.focus();
        }
        c.changed = true;
    }
    ui.icon(c, "cpu", .{ .size = 14, .color = c.theme.muted });
    ui.text(c, label, .{ .size = 13, .color = c.theme.muted, .truncate = .ellipsis });
    ui.icon(c, "chevron.down", .{ .size = 9, .color = c.theme.muted });
    trigger.end();
    if (nanoui.kit.popover(c, "model-picker", &s.open, c.rects.get(trigger.id()), .{ .placement = if (empty) .bottom_start else .top_start, .width = 274 })) |popup| {
        defer popup.end();
        _ = popup.div.bg(p.elevated).border(p.outline).gap(10);
        if (ui.button(c, "模型与端点", .{ .icon = "gearshape", .variant = .ghost, .size = 13 }).clicked) {
            s.configure = true;
            s.open = false;
        }
        const field = ui.textField(c, &s.editing, .{ .placeholder = "输入模型名称", .width = .fill, .select_all_on_focus = true });
        const name = std.mem.trim(u8, s.editing.text(), " \t\r\n");
        const buttons = ui.div(c).row().wFull().justifyEnd().gap(6);
        defer buttons.end();
        if (ui.button(c, "取消", .{ .variant = .ghost, .size = 12 }).clicked) s.open = false;
        if ((ui.button(c, "应用", .{ .variant = .primary, .size = 12, .disabled = name.len == 0 }).clicked or field.submitted) and name.len > 0) {
            s.model.set(name);
            s.open = false;
            c.changed = true;
        }
    }
}

fn sendButton(c: *ui.Context, enabled: bool) bool {
    const button = ui.div(c).size(32, 32).center().control().roundedFull().opacity(if (enabled) 1 else 0.32).tooltip("发送", .{});
    defer button.end();
    const it = c.interact(button.index, .{ .focusable = enabled });
    c.addA11y(button.index, .button, "发送", "", false, enabled);
    _ = button.bg(if (it.hovered) c.theme.accent_hover else c.theme.accent);
    ui.icon(c, "arrow.up", .{ .size = 16, .weight = .semibold, .color = c.theme.accent_text });
    return enabled and it.clicked;
}

// Extend a whole-line selection before NanoUI deletes it, so the separator
// participates in the same edit (including undo and caret placement).
fn includeLineBreak(c: *ui.Context, draft: *ui.TextBuffer) void {
    const id = draft.last_id;
    if (id == 0 or c.focus != id or draft.want_caret != null or draft.want_selection != null) return;
    const ops = c.input.opsFor(id);
    if (ops.len != 0) {
        if (ops[0] != .command) return;
        switch (ops[0].command) {
            .delete_backward, .delete_forward => {},
            else => return,
        }
    } else if (c.input.key != .backspace and c.input.key != .delete) return;

    const edit = c.edits.getPtr(id) orelse return;
    if (edit.marked != null or edit.anchor == edit.caret) return;
    const text = draft.text();
    const lo = @min(edit.anchor, edit.caret);
    const hi = @max(edit.anchor, edit.caret);
    if (hi > text.len or (lo > 0 and text[lo - 1] != '\n')) return;
    if (text[lo] == '\n' or text[hi - 1] == '\n') return;
    if (hi < text.len) {
        if (text[hi] == '\n') draft.want_selection = .{ lo, hi + 1 };
    } else if (lo > 0) {
        draft.want_selection = .{ lo - 1, hi };
    }
}

pub fn draw(s: *Composer, c: *ui.Context, p: Palette, chat: *Chat, draft: *ui.TextBuffer, width: f32) void {
    const shell = ui.div(c).column().w(width).p(13).rounded(18).bg(p.elevated).gap(12).shadows(&.{
        .{ .color = .{ .a = 0.055 }, .blur = 22, .y = 6 },
        .{ .color = .{ .a = 0.04 }, .blur = 4, .y = 1 },
    });
    defer shell.end();
    // Committing a candidate clears the marked range before textArea returns.
    // A Return delivered in that same input batch belongs to the IME.
    const field_id = draft.last_id;
    var composing = if (c.edits.getPtr(field_id)) |edit| edit.marked != null else false;
    for (c.input.opsFor(field_id)) |op| {
        if (op == .set_marked or op == .unmark) composing = true;
    }
    includeLineBreak(c, draft);
    const input = ui.textArea(c, draft, .{ .placeholder = "输入消息", .size = 15, .min_lines = 2, .max_lines = if (c.size.h < 540) 3 else 7, .caret_color = p.ring });
    _ = shell.border(if (!input.focused) p.outline else if (c.focus_indicated) p.ring else p.focused);
    if (chat.job == null and draft.text().len > 0) {
        const preview = c.state(struct {
            hash: u64 = 0,
            count: usize = 0,
            budget: usize = 0,
            omitted: ?usize = null,
        }, "context-preview");
        const hash = std.hash.Wyhash.hash(0, draft.text());
        const budget = chat.config.budget();
        if (preview.hash != hash or preview.count != chat.history.items.len or preview.budget != budget) {
            preview.hash = hash;
            preview.count = chat.history.items.len;
            preview.budget = budget;
            preview.omitted = @import("../core/context.zig").preview(chat.history.items, draft.text(), budget) catch null;
        }
        if (preview.omitted) |count| {
            if (count > 0) ui.text(c, c.print("将省略最早 {d} 条消息，本地历史不变。", .{count}), .{ .size = 12, .color = c.theme.muted, .wrap = true });
        } else ui.text(c, c.print("草稿超过 {d} KiB 发送上限。", .{chat.config.context_kib}), .{ .size = 12, .color = c.theme.danger, .wrap = true });
    }
    const bar = ui.div(c).row().wFull().itemsCenter().gap(6);
    defer bar.end();
    s.picker(c, p, chat.history.items.len == 0, width);
    ui.div(c).grow().end();
    if (chat.job != null) {
        const stop = ui.div(c).control().h(32).px(14).center().roundedFull().bg(c.theme.danger);
        defer stop.end();
        const enabled = !chat.stopping();
        c.addA11y(stop.index, .button, "停止", "", false, enabled);
        const it = c.interact(stop.index, .{ .focusable = enabled });
        if (enabled and it.clicked) {
            chat.cancel();
            c.changed = true;
        }
        ui.text(c, "停止", .{ .size = 13, .weight = .medium, .color = .white });
        return;
    }
    const enabled = std.mem.trim(u8, draft.text(), " \t\r\n").len != 0;
    if (sendButton(c, enabled) or (enabled and input.submitted and !s.open and !composing)) {
        c.changed = true;
        if (chat.config.endpoint.len == 0 or s.model.text().len == 0) {
            s.configure = true;
            return;
        }
        chat.send(s.model.text(), draft.text()) catch |err| {
            chat.failure = err;
            return;
        };
        draft.clear();
        draft.focus();
        c.frameIn(0.033);
    }
}
