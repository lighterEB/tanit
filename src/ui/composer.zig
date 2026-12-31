const std = @import("std");
const i18n = @import("../i18n.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Composer = @This();
const menu = @import("composer_menu.zig");
const queue = @import("composer_queue.zig");
pub const Extras = queue.Extras;

extras: ?*Extras = null,
catalog: ?*const @import("../config.zig").Catalog = null,
request_new: bool = false,
request_git: bool = false,
request_settings: bool = false,
load: ?*queue.Load = null,
cursor: usize = 0,
owner: ?*Chat = null,

model: ui.TextBuffer = .{},
local_command: bool = false,
fast: ?*bool = null,
needs_choice: bool = false,
provider_endpoint: []const u8 = "",
provider_protocol: @import("../config.zig").Protocol = .chat,
selected_choice: ?struct { provider_idx: ?usize, model: []const u8 } = null,
model_params_dirty: bool = false,
models: []const []const u8 = &.{},
send_modified: bool = false,
filter: ui.TextBuffer = .{},
triggered: bool = false,
open: bool = false,
popup_kind: enum { model, actions, access } = .model,
confirm_full: bool = false,
requested_tab: ?@import("runtime_panel.zig").Tab = null,
request_files: bool = false,
configure: bool = false,

pub fn deinit(s: *Composer) void {
    if (s.load) |load| load.destroy();
    s.model.deinit();
    s.filter.deinit();
}

fn isTrigger(text: []const u8) bool {
    return text.len == 1 and (text[0] == '/' or text[0] == '@');
}

fn sendButton(c: *ui.Context, enabled: bool, modified: bool) bool {
    const hint = c.print("{s} · {s}", .{ i18n.tr(.send), if (modified) i18n.tr(.enter_newline) else i18n.tr(.shift_newline) });
    const button = ui.div(c).size(29, 29).center().control().roundedFull().opacity(if (enabled) 1 else 0.28).tooltip(hint, .{});
    defer button.end();
    const it = c.interact(button.index, .{ .focusable = enabled });
    c.addA11y(button.index, .button, i18n.tr(.send), "", false, enabled);
    _ = button.bg(if (enabled and it.hovered) c.theme.accent_hover else c.theme.accent);
    @import("composer_icons.zig").Icon.arrowUp.draw(c, 15, c.theme.accent_text);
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
        .{ .color = .{ .a = if (dark) 0.32 else 0.065 }, .blur = 22, .y = 6 },
        .{ .color = .{ .a = if (dark) 0.22 else 0.04 }, .blur = 3, .y = 1 },
    };
    const idle = comptime &[_]ui.Shadow{
        .{ .color = .{ .a = if (dark) 0.28 else 0.05 }, .blur = if (dark) 22 else 18, .y = if (dark) 6 else 4 },
        .{ .color = .{ .a = if (dark) 0.2 else 0.03 }, .blur = 2, .y = 1 },
    };
    return if (focused) active else idle;
}

// Only the outer edges of an empty launcher are exposed beside the project dialog.
pub fn underlay(s: *Composer, c: *ui.Context, p: Palette, chat: *Chat, width: f32) void {
    const Icon = @import("composer_icons.zig").Icon;
    const shell = ui.div(c).column().w(width).h(82).px(11).pb(7).rounded(20).bg(p.elevated).border(p.outline.mix(p.divider, 0.75)).shadows(if (c.theme.dark) shellShadows(true, false) else shellShadows(false, false));
    defer shell.end();
    ui.div(c).grow().end();
    const bar = ui.div(c).row().wFull().h(29).itemsCenter().gap(5);
    defer bar.end();
    Icon.plus.draw(c, 15, c.theme.muted);
    ui.div(c).grow().end();
    if (!@import("providers.zig").brand(c, chat.config.endpoint)) Icon.cpu.draw(c, 13, c.theme.muted);
    ui.text(c, if (s.model.text().len != 0) s.model.text() else i18n.tr(.choose_model), .{ .mono = true, .size = 12, .color = c.theme.muted, .truncate = .middle });
    Icon.chevDown.draw(c, 11, p.hint);
    const send = ui.div(c).size(29, 29).roundedFull().center().bg(c.theme.text.alpha(0.28));
    defer send.end();
    Icon.arrowUp.draw(c, 14, c.theme.surface);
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
    if (s.owner != chat) {
        s.owner = chat;
        s.open = false;
    }
    const reviewing = controller.pendingApproval() != null and !chat.stopping();
    if (reviewing) {
        s.open = false;
        s.confirm_full = false;
    }
    if (!s.open and s.load != null) {
        s.load.?.destroy();
        s.load = null;
    }
    if (reviewing) {
        @import("project.zig").approval(c, p, chat, controller);
        if (controller.pendingApproval() == null or chat.stopping()) {
            draft.focus();
            c.changed = true;
        }
        return;
    }
    const running = controller.isRunning(chat);
    var local: Extras = .{};
    const extras = s.extras orelse &local;
    defer controls.deliver(&extras.notice, .danger);
    const follow_up = chat.history.items.len > 0;
    const size: f32 = 13.5;
    defer if (follow_up) metadata(c, p, chat, width);
    const shell = ui.div(c).w(width).bg(p.elevated);
    _ = shell.column().pt(12).pb(7).px(11).rounded(20).gap(6);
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
    if (s.extras != null and !s.open) extras.input(c, shell.index, chat, controller, field_id != 0 and c.focus == field_id and !composing);
    if (field_id != 0 and c.focus == field_id and !composing and !s.open) extras.history(c, chat, draft);
    extras.chips(c, p, chat, controller, s.model.text(), width);
    if (!running and controller.isRunning(chat)) return;
    const popup_was_open = s.open;
    ui.key(c, "composer-line");
    const line_row = ui.div(c).row().itemsCenter().gap(7);
    _ = line_row.wFull();
    includeLineBreak(c, draft);
    const modified = c.input.cmd or c.input.ctrl;
    const input = blk: {
        // Let NanoUI insert a line break with its normal selection and undo handling.
        const shift = c.input.shift;
        defer c.input.shift = shift;
        if (s.send_modified and !modified and has_return and !composing) c.input.shift = true;
        ui.key(c, "draft-area");
        const area = ui.div(c).column().pt(1).px(2);
        defer area.end();
        _ = area.wFull();
        const line = c.text.font(.{ .size = size }).lineHeight();
        _ = area.pb(@max(0, 27 - line));
        const hint = if (follow_up) i18n.tr(.follow_up_hint) else if (width >= 490) i18n.tr(.compose_hint) else i18n.tr(.message_placeholder);
        // NanoUI draws the placeholder at the caret origin. Inset only the hint.
        const editor = ui.textArea(c, draft, .{
            .placeholder = c.print("\u{2002}{s}", .{hint}),
            .size = size,
            .min_lines = 1,
            .max_lines = if (c.size.h < 560) 3 else @intFromFloat(@max(2, @floor(220 / line))),
            .caret_color = p.ring,
        });
        // The bare editor has no inset. Its rounded clip cuts through the
        // first-column caret, so only the surrounding shell should be rounded.
        c.node(c.node(area.index).first_child).style.radius = 0;
        break :blk editor;
    };
    line_row.end();
    if (input.changed) extras.history_cursor = null;
    if (!s.open and !composing and input.changed and isTrigger(draft.text())) {
        s.cursor = 0;
        s.triggered = true;
        s.popup_kind = .actions;
        s.open = true;
        s.filter.set(draft.text());
        s.filter.want_selection = .{ 0, 1 };
        s.filter.focus();
        c.changed = true;
    }
    _ = shell.border(p.outline.mix(p.divider, 0.75));
    _ = shell.shadows(if (c.theme.dark) shellShadows(true, input.focused) else shellShadows(false, input.focused));
    const has_text = std.mem.trim(u8, draft.text(), " \t\r\n").len != 0;
    const queued = controller.skills.queue.items.len != 0 and !running;
    const prompt = if (!has_text and extras.image_url != null) i18n.tr(.image_prompt) else if (!has_text and queued) i18n.tr(.composer_apply_skills) else draft.text();
    const message = extras.message(c.alloc(), prompt, chat) catch |err| blk: {
        if (err != error.NotReady) controls.report(i18n.tr(if (err == error.ContextTooLarge) .draft_too_long else .draft_memory), .{ .kind = .danger });
        break :blk "";
    };
    // Menu actions can replace the draft buffer. Read it before drawing
    // those actions in the stacked layout.
    if (!running) previewBudget(c, chat, message, controller.compact_results);
    const separate_mode = width < 410;
    if (separate_mode) _ = menu.modeChip(c, p, draft);
    const bar = ui.div(c).row().itemsCenter().gap(4).h(29);
    _ = bar.wFull();
    defer bar.end();
    {
        menu.actions(s, c, p, draft, chat, controller);
        menu.access(s, c, p, draft, controller, !follow_up);
        const mode = !separate_mode and menu.modeChip(c, p, draft);
        ui.div(c).grow().end();
        const access_width = c.text.width(menu.accessLabel(controller.permissions.mode), .{ .size = 12.5 }) + 20;
        const reserved = access_width + @as(f32, if (running) 148 else 112) + @as(f32, if (mode) 78 else 0);
        menu.picker(s, c, p, draft, width - reserved, chat, running or controller.mcpConnecting());
    }
    if (running) {
        const enabled = !chat.stopping();
        if (enabled and has_text and !s.open and !popup_was_open and extras.attachments.items.len == 0 and extras.image_url == null and extras.pending.items.len < 8) {
            if (controls.iconButton(c, p, "plus", i18n.tr(.queue_text), false) or (input.submitted and !composing and (!s.send_modified or modified))) {
                extras.enqueue(chat, controller, s.model.text(), draft.text()) catch {
                    extras.notice = .queue_failed;
                    return;
                };
                draft.clear();
                draft.focus();
                c.changed = true;
            }
        }
        const stop = ui.div(c).row().control().h(28).px(10).gap(6).center().roundedFull().opacity(if (enabled) 1 else 0.55);
        defer stop.end();
        c.addA11y(stop.index, .button, i18n.tr(if (enabled) .stop else .stopping), "", false, enabled);
        const it = c.interact(stop.index, .{ .focusable = enabled });
        _ = stop.bg(if (enabled and it.hovered) c.theme.danger.mix(.black, 0.1) else c.theme.danger);
        if (enabled and it.clicked) {
            controller.cancel(chat);
            c.changed = true;
        }
        const fg = c.theme.danger_text orelse c.theme.accent_text;
        ui.div(c).size(8, 8).rounded(2).bg(fg).end();
        ui.text(c, i18n.tr(if (enabled) .stop else .stopping), .{ .size = 12.5, .weight = .medium, .color = fg });
        return;
    }
    const enabled = message.len != 0 and (has_text or queued or extras.image_url != null or extras.attachments.items.len != 0) and (extras.image_url == null or chat.config.vision);
    const submit = input.submitted and (!s.send_modified or modified) and !popup_was_open and !s.open and !composing;
    if (sendButton(c, enabled, s.send_modified) or (enabled and submit)) {
        c.changed = true;
        if (s.needs_choice and s.catalog != null and s.catalog.?.firstReady() != null) {
            s.open = true;
            s.popup_kind = .model;
            s.cursor = 0;
            s.filter.clear();
            s.filter.focus();
            return;
        }
        if (chat.config.endpoint.len == 0 or s.model.text().len == 0 or (chat.config.requires_key and chat.config.key.len == 0)) {
            s.configure = true;
            return;
        }
        chat.pending_image = extras.image_url;
        defer chat.pending_image = null;
        controller.startTurn(chat, s.model.text(), message, .normal) catch |err| {
            chat.failure = err;
            return;
        };
        extras.resetDraft(chat.allocator);
        draft.clear();
        draft.focus();
        c.frameIn(0.033);
    }
}

fn previewBudget(c: *ui.Context, chat: *Chat, message: []const u8, auto_compact: bool) void {
    if (message.len > 0) {
        const preview = c.state(struct {
            hash: u64 = 0,
            count: usize = 0,
            budget: usize = 0,
            omitted: ?usize = null,
        }, "context-preview");
        const hash = std.hash.Wyhash.hash(@intFromPtr(chat) ^ (if (auto_compact) @as(usize, 2) else 0) ^ @as(usize, @intFromBool(chat.compact_history)), message);
        const budget = chat.config.budget();
        if (preview.hash != hash or preview.count != chat.history.items.len or preview.budget != budget) {
            preview.hash = hash;
            preview.count = chat.history.items.len;
            preview.budget = budget;
            const builder = @import("../core/context/builder.zig");
            const history = if (chat.compact_history) builder.compact(c.alloc(), chat.history.items.len, chat.history.items) catch chat.history.items else if (auto_compact) builder.fitHistory(c.alloc(), chat.history.items, chat.history.items.len, budget, message) catch chat.history.items else chat.history.items;
            preview.omitted = @import("../core/context.zig").preview(history, message, budget) catch null;
        }
        if (preview.omitted) |count| {
            if (count > 0) controls.report(i18n.fmt(c, .omit_messages, .{count}), .{ .kind = .info });
        } else {
            controls.report(i18n.fmt(c, .draft_limit, .{chat.config.context_kib}), .{ .kind = .warning });
        }
    }
}

fn metadata(c: *ui.Context, p: Palette, chat: *Chat, width: f32) void {
    const row = ui.div(c).row().w(width).h(21).px(10).gap(6).itemsCenter();
    defer row.end();
    if (chat.project.len > 0 and width >= 400) {
        @import("composer_icons.zig").Icon.folder.draw(c, 13, p.hint);
        const root = ui.div(c).row().maxW(width - 160).clip().tooltip(chat.project, .{});
        ui.text(c, std.fs.path.basename(chat.project), .{ .size = 11.5, .color = c.theme.muted, .truncate = .middle });
        root.end();
        ui.text(c, i18n.tr(.project_local), .{ .size = 11.5, .color = p.hint });
    }
    ui.div(c).grow().end();
    if (chat.compact_history) ui.text(c, i18n.tr(.compact_enabled), .{ .size = 11.5, .color = p.ring });
    contextRing(c, p, chat, true);
}

fn contextRing(c: *ui.Context, p: Palette, chat: *Chat, percent: bool) void {
    const budget = chat.config.budget();
    const cache = c.state(struct { owner: ?*Chat = null, count: usize = 0, budget: usize = 0, used: usize = 0, compact: bool = false }, "composer-ring");
    if (cache.owner != chat or cache.count != chat.history.items.len or cache.budget != budget or cache.compact != chat.compact_history) {
        const history = if (chat.compact_history) @import("../core/context/builder.zig").compact(c.alloc(), chat.history.items.len, chat.history.items) catch chat.history.items else chat.history.items;
        const window = @import("../core/context.zig").Window.init(history, budget) catch null;
        cache.* = .{ .compact = chat.compact_history, .owner = chat, .count = chat.history.items.len, .budget = budget, .used = if (window) |w| w.bytes else budget };
    }
    const byte_label = i18n.fmt(c, .composer_context, .{ (cache.used + 1023) / 1024, chat.config.context_kib });
    const last = chat.sent_requests.last();
    const label = if (last) |req| blk: {
        const used = if (req.usage) |u| u.prompt_tokens else null;
        const tokens = if (chat.config.context_tokens) |capacity| i18n.fmt(c, .token_capacity, .{ if (used) |n| c.print("{d}", .{n}) else "—", capacity }) else i18n.tr(.no_usage);
        break :blk c.print("{s}\n{s}\n{s}", .{ byte_label, tokens, if (req.estimatedCost()) |cost| i18n.fmt(c, .price_estimate, .{cost}) else i18n.tr(.price_missing) });
    } else byte_label;
    const box = ui.div(c).row().h(20).gap(5).itemsCenter().tooltip(label, .{});
    defer box.end();
    c.addA11y(box.index, .progress_indicator, label, "", false, true);
    const cv = ui.canvas(c, .{ .width = .{ .px = 15 }, .height = .{ .px = 15 } });
    cv.ring(.{ .x = 7.5, .y = 7.5 }, 6.67, 1.67, c.theme.track);
    const fraction = @as(f32, @floatFromInt(cache.used)) / @as(f32, @floatFromInt(@max(1, budget)));
    var arc: [25]ui.Point = undefined;
    for (&arc, 0..) |*point, i| {
        const angle = fraction * std.math.tau * @as(f32, @floatFromInt(i)) / 24;
        point.* = .{ .x = 7.5 + 5.83 * @sin(angle), .y = 7.5 - 5.83 * @cos(angle) };
    }
    cv.polyline(&arc, .{ .width = 1.67, .color = p.ring });
    if (percent) ui.text(c, c.print("{d}%", .{(cache.used * 100 + budget / 2) / @max(1, budget)}), .{ .size = 11.5, .color = p.hint });
}
