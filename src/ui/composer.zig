const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Composer = @This();

model: ui.TextBuffer = .{},
models: []const []const u8 = &.{},
send_modified: bool = false,
editing: ui.TextBuffer = .{},
open: bool = false,
popup_kind: enum { model, access } = .model,
confirm_full: bool = false,
show_workflow: bool = false,
configure: bool = false,

pub fn deinit(s: *Composer) void {
    s.model.deinit();
    s.editing.deinit();
}

fn picker(s: *Composer, c: *ui.Context, p: Palette, empty: bool, width: f32) void {
    const active = s.open and s.popup_kind == .model;
    const label = if (s.model.text().len == 0) "选择模型" else s.model.text();
    const trigger = ui.div(c).row().itemsCenter().gap(5).maxW(@max(64, width - 218)).px(8).h(28).rounded(7).control();
    const it = c.interact(trigger.index, .{ .focusable = true });
    c.addA11y(trigger.index, .button, label, "", active, true);
    if (it.hovered or active or it.focus_visible) _ = trigger.bg(p.hover);
    if (it.clicked) {
        s.open = !active;
        s.popup_kind = .model;
        if (s.open) {
            s.editing.set(s.model.text());
            s.editing.focus();
        }
        c.changed = true;
    }
    const fg = if (it.hovered or active) c.theme.text else c.theme.muted;
    if (width >= 410) ui.icon(c, "cpu", .{ .size = 13, .color = fg });
    ui.text(c, label, .{ .size = 12.5, .weight = .medium, .color = fg, .truncate = .middle });
    ui.icon(c, "chevron.down", .{ .size = 9, .color = p.hint });
    trigger.end();
    if (!s.open or s.popup_kind != .model) return;
    if (s.open) {
        // Consume the outside press before it can activate the workbench.
        const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
        if (shield.clicked() or controls.escape(c)) {
            s.open = false;
            c.changed = true;
        }
        shield.end();
    }
    if (nanoui.kit.popover(c, "model-picker", &s.open, c.rects.get(trigger.id()), .{ .placement = if (empty) .bottom_start else .top_start, .width = 280 })) |popup| {
        defer popup.end();
        _ = popup.div.bg(p.elevated).border(p.outline).gap(8);
        if (s.models.len != 0) {
            const height = @as(f32, @floatFromInt(@min(s.models.len, 4))) * 28;
            _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = height } }, "saved-models");
            defer ui.end(c);
            for (s.models) |model| {
                const row = ui.div(c).row().control().wFull().h(28).px(8).gap(6).itemsCenter().rounded(7);
                defer row.end();
                const item = c.interact(row.index, .{ .focusable = true });
                const selected = std.mem.eql(u8, model, s.model.text());
                c.addA11y(row.index, .button, model, "", selected, true);
                if (item.hovered or item.focus_visible or selected) _ = row.bg(p.hover);
                if (selected) ui.icon(c, "checkmark", .{ .size = 11, .color = c.theme.accent });
                ui.text(c, model, .{ .size = 12.5, .truncate = .middle });
                if (item.clicked) {
                    s.model.set(model);
                    s.open = false;
                    c.changed = true;
                }
            }
        }
        ui.text(c, "自定义模型 ID", .{ .size = 11.5, .weight = .semibold, .color = p.hint });
        const field = ui.textField(c, &s.editing, .{
            .placeholder = "输入模型名称",
            .width = .fill,
            .mono = true,
            .size = 12.5,
            .select_all_on_focus = true,
        });
        const name = std.mem.trim(u8, s.editing.text(), " \t\r\n");
        {
            const buttons = ui.div(c).row().wFull().justifyEnd().gap(6);
            defer buttons.end();
            if (ui.button(c, "取消", .{ .variant = .ghost, .size = 12 }).clicked) s.open = false;
            if ((ui.button(c, "应用", .{ .variant = .primary, .size = 12, .disabled = name.len == 0 }).clicked or field.submitted) and name.len > 0) {
                s.model.set(name);
                s.open = false;
                c.changed = true;
            }
        }
        controls.divider(c, p);
        const settings_row = ui.div(c).row().control().wFull().h(30).px(8).gap(8).itemsCenter().rounded(7);
        defer settings_row.end();
        const sit = c.interact(settings_row.index, .{ .focusable = true });
        c.addA11y(settings_row.index, .button, "供应商与模型", "", false, true);
        if (sit.hovered or sit.focus_visible) _ = settings_row.bg(p.hover);
        ui.icon(c, "gearshape", .{ .size = 13, .color = if (sit.hovered) c.theme.text else c.theme.muted });
        ui.text(c, "供应商与模型", .{ .size = 12.5, .weight = .medium, .color = if (sit.hovered) c.theme.text else c.theme.muted });
        ui.div(c).grow().end();
        ui.icon(c, "chevron.right", .{ .size = 10, .color = p.hint });
        if (sit.clicked) {
            s.configure = true;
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
    _ = button.bg(if (enabled and it.hovered) c.theme.accent_hover else c.theme.accent);
    ui.icon(c, "arrow.up", .{ .size = 15, .weight = .semibold, .color = c.theme.accent_text });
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

// NanoUI borrows the slice until paint, after draw has returned.
fn shellShadows(comptime dark: bool, focused: bool) []const ui.Shadow {
    const active = comptime &[_]ui.Shadow{
        .{ .color = .{ .a = if (dark) 0.42 else 0.08 }, .blur = 28, .y = 8 },
        .{ .color = .{ .a = if (dark) 0.28 else 0.045 }, .blur = 4, .y = 1 },
    };
    const idle = comptime &[_]ui.Shadow{
        .{ .color = .{ .a = if (dark) 0.32 else 0.055 }, .blur = 22, .y = 6 },
        .{ .color = .{ .a = if (dark) 0.22 else 0.035 }, .blur = 3, .y = 1 },
    };
    return if (focused) active else idle;
}

pub fn draw(
    s: *Composer,
    c: *ui.Context,
    p: Palette,
    chat: *Chat,
    controller: *@import("../runtime.zig").Controller,
    draft: *ui.TextBuffer,
    width: f32,
) void {
    const shell = ui.div(c).column().w(width).pt(12).pb(7).px(11).rounded(20).bg(p.elevated).gap(6);
    defer shell.end();
    // Committing a candidate clears the marked range before textArea returns.
    // A Return delivered in that same input batch belongs to the IME.
    const field_id = draft.last_id;
    var composing = if (c.edits.getPtr(field_id)) |edit| edit.marked != null else false;
    var has_return = c.input.key == .enter;
    for (c.input.opsFor(field_id)) |op| {
        if (op == .set_marked or op == .unmark) composing = true;
        if (op == .command and op.command == .insert_newline) has_return = true;
    }
    includeLineBreak(c, draft);
    const modified = c.input.cmd or c.input.ctrl;
    const input = blk: {
        // Let NanoUI insert a line break with its normal selection and undo handling.
        const shift = c.input.shift;
        defer c.input.shift = shift;
        if (s.send_modified and !modified and has_return and !composing) c.input.shift = true;
        const area = ui.div(c).column().wFull().pb(@max(0, 25 - c.text.font(.{ .size = p.reading_size }).lineHeight()));
        defer area.end();
        const editor = ui.textArea(c, draft, .{ .placeholder = "输入消息", .size = p.reading_size, .min_lines = 1, .max_lines = if (c.size.h < 540) 3 else 7, .caret_color = p.ring });
        c.node(c.node(area.index).first_child).style.radius = 0;
        break :blk editor;
    };
    _ = shell.border(p.outline.mix(p.divider, 0.75));
    _ = shell.shadows(if (c.theme.dark) shellShadows(true, input.focused) else shellShadows(false, input.focused));
    const running = controller.isRunning(chat);
    if (!running and draft.text().len > 0) {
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
            if (count > 0) {
                const warn = ui.div(c).row().wFull().itemsCenter().gap(6).px(9).py(5).rounded(7).bg(p.inset);
                defer warn.end();
                ui.icon(c, "info.circle", .{ .size = 12, .color = c.theme.muted });
                ui.text(c, c.print("将省略最早 {d} 条消息，本地历史不变。", .{count}), .{ .size = 12, .color = c.theme.muted, .wrap = true });
            }
        } else {
            const warn = ui.div(c).row().wFull().itemsCenter().gap(6).px(9).py(5).rounded(7).bg(p.danger_bg);
            defer warn.end();
            ui.icon(c, "exclamationmark.triangle", .{ .size = 12, .color = c.theme.danger });
            ui.text(c, c.print("草稿超过 {d} KiB 发送上限。", .{chat.config.context_kib}), .{ .size = 12, .color = c.theme.danger, .wrap = true });
        }
    }
    const bar = ui.div(c).row().wFull().itemsCenter().gap(6).h(32);
    defer bar.end();
    const workflow = ui.div(c).control().size(26, 26).center().roundedFull();
    const hit = c.interact(workflow.index, .{ .focusable = true });
    c.addA11y(workflow.index, .button, @import("../i18n.zig").tr(.workflow), "", false, true);
    if (hit.hovered or hit.focus_visible) _ = workflow.bg(p.hover);
    @import("composer_icons.zig").Icon.plus.draw(c, 16, c.theme.text);
    workflow.end();
    if (hit.clicked) {
        s.show_workflow = true;
        c.changed = true;
    }
    @import("composer_menu.zig").access(s, c, p, draft, controller, chat.history.items.len == 0);
    ui.div(c).grow().end();
    s.picker(c, p, chat.history.items.len == 0, width);
    if (running) {
        const enabled = !chat.stopping();
        const stop = ui.div(c).row().control().h(32).px(13).gap(6).center().roundedFull().opacity(if (enabled) 1 else 0.55);
        defer stop.end();
        c.addA11y(stop.index, .button, "停止", "", false, enabled);
        const it = c.interact(stop.index, .{ .focusable = enabled });
        _ = stop.bg(if (enabled and it.hovered) c.theme.danger.mix(.black, 0.1) else c.theme.danger);
        if (enabled and it.clicked) {
            controller.cancel(chat);
            c.changed = true;
        }
        const fg = c.theme.danger_text orelse c.theme.accent_text;
        ui.div(c).size(9, 9).rounded(2).bg(fg).end();
        ui.text(c, "停止", .{ .size = 12.5, .weight = .medium, .color = fg });
        return;
    }
    const enabled = std.mem.trim(u8, draft.text(), " \t\r\n").len != 0;
    const submit = input.submitted and (!s.send_modified or modified) and !s.open and !composing;
    if (sendButton(c, enabled) or (enabled and submit)) {
        c.changed = true;
        if (chat.config.endpoint.len == 0 or s.model.text().len == 0) {
            s.configure = true;
            return;
        }
        controller.startTurn(chat, s.model.text(), draft.text(), .normal) catch |err| {
            chat.failure = err;
            return;
        };
        draft.clear();
        draft.focus();
        c.frameIn(0.033);
    }
}
