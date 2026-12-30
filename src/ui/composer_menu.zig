const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const i18n = @import("../i18n.zig");
const tr = i18n.tr;
const Palette = @import("theme.zig").Palette;
const Composer = @import("composer.zig");
const controls = @import("controls.zig");
const runtime = @import("../runtime.zig");
const queue = @import("composer_queue.zig");
const providers = @import("providers.zig");
const Icon = @import("composer_icons.zig").Icon;
const Text = []const u8;

fn close(s: *Composer, c: *ui.Context, draft: *ui.TextBuffer) void {
    s.open = false;
    draft.focus();
    c.changed = true;
}

fn toggle(s: *Composer, c: *ui.Context, model: bool) void {
    s.open = true;
    s.triggered = false;
    s.popup_kind = if (model) .model else .actions;
    s.filter.clear();
    s.filter.focus();
    s.cursor = 0;
    c.changed = true;
}

const Search = struct {
    popup: nanoui.kit.Popover,
    query: Text,
    accept: bool,
    down: bool,
    up: bool,
    reset: bool,
    height: f32,
    width: f32,

    fn navigate(search: Search, s: *Composer, c: *ui.Context, count: usize) void {
        if (search.reset or s.cursor >= count) s.cursor = 0;
        if (count == 0) return;
        if (search.down) s.cursor = (s.cursor + 1) % count;
        if (search.up) s.cursor = (s.cursor + count - 1) % count;
        if (search.up or search.down) c.changed = true;
    }

    fn scroll(search: Search, c: *ui.Context, id: u64, y: f32, height: f32) void {
        if (search.reset) ui.setScrollOffset(c, id, .y, 0);
        if (!search.down and !search.up) return;
        const offset = ui.scrollOffset(c, id, .y);
        if (y < offset or y + 30 > offset + height) ui.setScrollOffset(c, id, .y, @max(0, y - height / 2));
    }
};

fn searchBox(s: *Composer, c: *ui.Context, p: Palette, draft: *ui.TextBuffer, anchor: u64) ?Search {
    const model = s.popup_kind == .model;
    const id = s.filter.last_id;
    var marked = if (c.edits.getPtr(id)) |e| e.marked != null else false;
    var down = c.input.key == .down;
    var up = c.input.key == .up;
    var tab = c.input.key == .tab and !c.input.shift;
    for (c.input.opsFor(id)) |op| switch (op) {
        .set_marked, .unmark => marked = true,
        .command => |cmd| switch (cmd) {
            .move_up => up = true,
            .move_down => down = true,
            .insert_tab => tab = true,
            else => {},
        },
        else => {},
    };
    const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
    const dismiss = shield.clicked() or (!marked and controls.escape(c));
    shield.end();
    if (dismiss) {
        close(s, c, draft);
        return null;
    }
    const width = if (model) @min(356, c.size.w - 36) else @min(444, c.size.w - 40);
    const height = @min(368, @round(c.size.h * 0.46));
    const popup = nanoui.kit.popover(c, if (model) "model-picker" else "composer-actions", &s.open, c.rects.get(anchor), .{ .placement = if (model) .top_end else .top_start, .width = width, .padding = 8, .gap = 8, .dismissable = false }) orelse return null;
    _ = popup.div.bg(p.elevated).border(p.outline).rounded(12).h(height).gap(2);
    const box = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(28).rounded(7).bg(p.inset).border(p.divider);
    Icon.search.draw(c, 13, p.hint);
    const focused = c.focus == id and id != 0 and !marked;
    const enter = focused and c.shortcut(.{ .key = ui.Shortcut.enter });
    if (focused) {
        up = up or c.shortcut(.{ .key = ui.Shortcut.up });
        down = down or c.shortcut(.{ .key = ui.Shortcut.down });
        tab = tab or (!model and c.shortcut(.{ .key = ui.Shortcut.tab }));
    }
    const field = ui.textField(c, &s.filter, .{ .placeholder = tr(if (model) .composer_model_search else .composer_search), .size = 12, .width = .fill, .bare = true, .placeholder_color = p.hint });
    if (field.focused and c.focus_indicated) _ = box.border(p.ring);
    box.end();
    ui.div(c).h(1).end();
    controls.divider(c, p);
    return .{ .query = std.mem.trim(u8, s.filter.text(), " \t"), .popup = popup, .accept = !marked and (field.submitted or enter or (!model and focused and tab)), .down = focused and down, .up = focused and up, .reset = field.changed, .height = height - 52, .width = width - 16 };
}

const Mode = enum {
    plan,
    goal,
    fn name(m: Mode) Text {
        return tr(if (m == .plan) .composer_plan else .composer_goal);
    }
    fn prompt(m: Mode) Text {
        return tr(if (m == .plan) .composer_plan_prompt else .composer_goal_prompt);
    }
    fn icon(m: Mode) Icon {
        return if (m == .plan) .plan else .target;
    }
    fn tint(m: Mode, p: Palette) ui.Color {
        return if (m == .plan) p.ring else p.warning;
    }
    fn current(draft: *ui.TextBuffer) ?Mode {
        for (std.meta.tags(Mode)) |m| if (std.mem.startsWith(u8, draft.text(), m.prompt()) and (draft.text().len == m.prompt().len or draft.text()[m.prompt().len] == '\n')) return m;
        return null;
    }
    // These are visible, editable instructions, not a permission or execution mode.
    fn togglePrompt(m: Mode, c: *ui.Context, draft: *ui.TextBuffer) void {
        const prev = current(draft);
        const end = if (prev) |old| @min(draft.text().len, old.prompt().len + 1) else 0;
        _ = draft.replace(0, end, if (prev == m) "" else c.print("{s}\n", .{m.prompt()}));
        draft.want_caret = draft.text().len;
        draft.focus();
    }
};

pub fn modeChip(c: *ui.Context, p: Palette, draft: *ui.TextBuffer) bool {
    const m = Mode.current(draft) orelse return false;
    const fg = m.tint(p);
    const box = ui.div(c).row().itemsCenter().gap(4).h(24).pl(7).pr(5).rounded(7).bg(if (m == .plan) p.ring.alpha(0.1) else p.warning_bg).tooltip(m.prompt(), .{});
    defer box.end();
    m.icon().draw(c, 11, fg);
    ui.text(c, m.name(), .{ .size = 11.5, .weight = .medium, .color = fg });
    if (queue.remove(c, p, m.name(), fg)) m.togglePrompt(c, draft);
    return true;
}

const Item = struct {
    group: i18n.Key,
    code: Text,
    desc: Text,
    icon: Icon,
    action: union(enum) { mode: Mode, attach: Text, new, files, git, settings, tab: @import("runtime_panel.zig").Tab, skill: Text, prompt: i18n.Key },

    fn run(item: Item, s: *Composer, c: *ui.Context, draft: *ui.TextBuffer, chat: *runtime.Chat, ctrl: *runtime.Controller) void {
        if (s.triggered and draft.text().len == 1 and (draft.text()[0] == '/' or draft.text()[0] == '@')) draft.clear();
        if (s.extras) |e| e.notice = null;
        switch (item.action) {
            .mode => |m| m.togglePrompt(c, draft),
            .new => s.request_new = true,
            .files => s.request_files = true,
            .git => s.request_git = true,
            .settings => s.request_settings = true,
            .tab => |t| {
                s.local_command = std.mem.eql(u8, item.code, "/terminal");
                s.requested_tab = t;
            },
            .attach => |path| if (s.extras) |e| {
                e.attach(chat, ctrl, path) catch {
                    e.notice = .read_start;
                };
            },
            .skill => |name| ctrl.skills.select(name, null) catch |err| {
                if (s.extras) |e| e.notice = runtime.Workflow.errorKey(err) orelse .queue_failed;
            },
            .prompt => |key| {
                const text = draft.text();
                _ = draft.insert(text.len, c.print("{s}{s}", .{ if (text.len == 0 or text[text.len - 1] == '\n') "" else "\n", tr(key) }));
                draft.want_caret = draft.text().len;
            },
        }
        close(s, c, draft);
    }
};

fn matches(text: Text, q: Text) bool {
    return std.ascii.findIgnoreCase(text, q) != null;
}

fn plusItems(s: *Composer, c: *ui.Context, chat: *runtime.Chat, ctrl: *runtime.Controller, q: Text) ![]Item {
    const a = c.alloc();
    var list: std.ArrayList(Item) = .empty;
    for (std.meta.tags(Mode)) |m| try list.append(a, .{ .group = .composer_modes, .code = m.name(), .desc = m.prompt(), .icon = m.icon(), .action = .{ .mode = m } });
    const loaded = if (s.load) |l| if (l.done.isSet() and std.mem.eql(u8, l.roots.project, chat.project)) l else null else null;
    if (loaded) |l| for (l.files) |path| {
        if (s.extras == null) continue;
        try list.append(a, .{ .group = .composer_references, .code = c.print("@{s}", .{path}), .desc = tr(.composer_reference), .icon = .file, .action = .{ .attach = path } });
        if (q.len == 0 and list.items.len == 4) break;
    };
    const project = chat.project.len > 0;
    try list.append(a, .{ .group = .composer_commands, .code = "/new", .desc = tr(.composer_new), .icon = .newChat, .action = .new });
    if (project) {
        try list.append(a, .{ .group = .composer_commands, .code = "/review", .desc = tr(.composer_review), .icon = .review, .action = .{ .tab = .changes } });
        try list.append(a, .{ .group = .composer_commands, .code = "/files", .desc = tr(.composer_files), .icon = .folder, .action = .files });
        if (q.len != 0) try list.append(a, .{ .group = .composer_commands, .code = "/git", .desc = tr(.composer_git), .icon = .branch, .action = .git });
    }
    if (project and q.len != 0) try list.append(a, .{ .group = .composer_commands, .code = "/terminal", .desc = tr(.composer_terminal), .icon = .terminal, .action = .{ .tab = .jobs } });
    if (!project or q.len != 0) try list.append(a, .{ .group = .composer_commands, .code = "/settings", .desc = tr(.composer_settings), .icon = .settings, .action = .settings });
    if (q.len != 0) {
        try list.append(a, .{ .group = .composer_commands, .code = "/roles", .desc = tr(.roles), .icon = .bot, .action = .{ .tab = .roles } });
        try list.append(a, .{ .group = .composer_commands, .code = "/jobs", .desc = tr(.jobs), .icon = .cpu, .action = .{ .tab = .jobs } });
    }
    if (loaded) |l| for (l.sources) |src| {
        if (ctrl.isRunning(chat) or !src.skill or ctrl.skills.disabled.contains(src.path)) continue;
        for (ctrl.skills.queue.items) |queued| {
            if (std.mem.eql(u8, queued.path, src.path)) break;
        } else {
            const name = c.print("{s}:{s}", .{ @tagName(src.scope), src.name });
            try list.append(a, .{ .group = .composer_skills, .code = c.print("/{s}", .{if (src.requires_scope) name else src.name}), .desc = src.path, .icon = .spark, .action = .{ .skill = name } });
        }
    };
    try list.append(a, .{ .group = .composer_skills, .code = "/skills", .desc = tr(.skills), .icon = .spark, .action = .{ .tab = .skills } });
    try list.append(a, .{ .group = .composer_extensions, .code = "/mcp", .desc = ctrl.mcp_name orelse "MCP", .icon = .plug, .action = .{ .tab = .mcp } });
    if (q.len != 0) {
        for ([_]i18n.Key{ .review_code, .debug_build, .plan_architecture, .write_docs }, [_]i18n.Key{ .review_prompt, .build_prompt, .architecture_prompt, .docs_prompt }) |label, key| try list.append(a, .{ .group = .quick_prompts, .code = tr(label), .desc = "", .icon = .file, .action = .{ .prompt = key } });
        var n: usize = 0;
        for (list.items) |item| {
            if (!matches(item.code, q) and !matches(item.desc, q) and !matches(tr(item.group), q)) continue;
            if ((q[0] == '/' or q[0] == '@') and item.code[0] != q[0]) continue;
            list.items[n] = item;
            n += 1;
        }
        list.shrinkRetainingCapacity(n);
    }
    return list.items;
}

fn groupLabel(c: *ui.Context, p: Palette, label: Text, endpoint: ?Text) void {
    const row = ui.div(c).row().itemsCenter().wFull().h(21).px(8).pt(3).gap(5);
    defer row.end();
    if (endpoint) |url| if (!providers.brand(c, url)) Icon.cpu.draw(c, 12, p.hint);
    ui.text(c, label, .{ .size = 10.5, .weight = .semibold, .color = p.hint, .truncate = .middle });
}

pub fn actions(s: *Composer, c: *ui.Context, p: Palette, draft: *ui.TextBuffer, chat: *runtime.Chat, ctrl: *runtime.Controller) void {
    const active = s.open and s.popup_kind == .actions;
    const trigger = ui.div(c).size(27, 27).center().roundedFull().control().tooltip(tr(.composer_actions), .{});
    const it = c.interact(trigger.index, .{ .focusable = true });
    c.addA11y(trigger.index, .button, tr(.composer_actions), "", active, true);
    const lit = it.hovered or it.focus_visible or active;
    if (lit) _ = trigger.bg(p.hover).shadow(.{ .color = c.theme.shadow, .blur = 3, .y = 1 });
    if (it.focus_visible) _ = trigger.border(p.ring);
    Icon.plus.draw(c, 13, if (lit) c.theme.text else c.theme.muted);
    trigger.end();
    if (it.clicked) toggle(s, c, false);
    if (!s.open or s.popup_kind != .actions) return;
    if (s.load == null and (chat.project.len > 0 or ctrl.skills.roots.home != null)) s.load = queue.Load.start(chat, ctrl, "") catch {
        if (s.extras) |e| e.notice = .load_failed;
        return close(s, c, draft);
    };
    const search = searchBox(s, c, p, draft, trigger.id()) orelse return;
    defer search.popup.end();
    const items = plusItems(s, c, chat, ctrl, search.query) catch return controls.banner(c, p, tr(.draft_memory), .danger);
    search.navigate(s, c, items.len);
    const id = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = search.height }, .gap = 1 }, "action-list");
    defer ui.end(c);
    var last: ?i18n.Key = null;
    var y: f32 = 0;
    for (items, 0..) |item, i| {
        if (last != item.group) {
            groupLabel(c, p, tr(item.group), null);
            last = item.group;
            y += 22;
        }
        const selected = s.cursor == i;
        if (selected) search.scroll(c, id, y, search.height);
        y += 30;
        ui.key(c, c.print("{s}:{s}", .{ @tagName(item.action), item.code }));
        const row = ui.div(c).row().control().wFull().h(29).px(8).gap(7).itemsCenter().rounded(7).clip();
        defer row.end();
        const choice = c.interact(row.index, .{});
        const current = item.action == .mode and Mode.current(draft) == item.action.mode;
        c.addA11y(row.index, .button, item.code, item.desc, current, true);
        if (choice.hovered or selected) _ = row.bg(p.hover);
        const icon = ui.div(c).size(22, 22).rounded(6).center();
        if (current) _ = icon.bg(if (item.action.mode == .plan) p.ring.alpha(0.1) else p.warning_bg) else _ = icon.bg(p.inset).border(p.divider);
        item.icon.draw(c, 11, if (current) item.action.mode.tint(p) else c.theme.muted);
        icon.end();
        const code = ui.div(c).maxW(search.width * 0.57);
        ui.text(c, item.code, .{ .size = 11.5, .weight = .semibold, .mono = item.action != .mode, .truncate = .middle });
        code.end();
        if (item.action == .mode) {
            const badge = ui.div(c).px(5).h(16).center().rounded(4).bg(p.ring.alpha(0.1));
            ui.text(c, tr(.composer_prompt_tag), .{ .size = 9.5, .color = p.ring });
            badge.end();
        }
        const desc = ui.div(c).row().grow().justifyEnd();
        ui.text(c, item.desc, .{ .size = 11, .color = p.hint, .truncate = .ellipsis });
        desc.end();
        if (current) Icon.check.draw(c, 11, p.ring);
        if (choice.clicked or (selected and search.accept)) return item.run(s, c, draft, chat, ctrl);
    }
    if (s.load) |l| {
        if (!l.done.isSet()) {
            c.frameIn(0.033);
            return ui.text(c, tr(.loading), .{ .size = 12, .color = p.hint });
        }
        if (l.partial) ui.text(c, tr(.composer_partial), .{ .size = 11, .color = p.warning });
    }
    if (items.len == 0) ui.text(c, tr(.no_matches), .{ .size = 12, .color = p.hint });
}

const config = @import("../config.zig");
const Reasoning = config.Reasoning;
const ModelSpec = config.ModelSpec;

fn levelLabel(level: ?Reasoning) i18n.Key {
    return switch (level orelse return .v6_default_auto) {
        .low => .reasoning_low,
        .medium => .reasoning_medium,
        .high => .reasoning_high,
        .xhigh => .reasoning_xhigh,
        .max => .reasoning_max,
    };
}

const Stops = [1 + config.effort_names.len]?Reasoning;

fn buildStops(spec: ?ModelSpec, buf: *Stops) usize {
    buf[0] = null;
    var n: usize = 1;
    const sp = spec orelse return n;
    const map = if (sp.think_map.hasAny()) sp.think_map else ModelSpec.defaultEffort(sp.id);
    inline for (config.effort_names) |name| {
        const level = @field(Reasoning, name);
        if (map.valueFor(level).len != 0) {
            buf[n] = level;
            n += 1;
        }
    }
    return n;
}

fn bottomControls(s: *Composer, c: *ui.Context, p: Palette, chat: *runtime.Chat, spec: ?ModelSpec, show_fast: bool, show_think: bool, width: f32, disabled: bool) void {
    var stops: Stops = undefined;
    const stop_count = buildStops(spec, &stops);
    var current: usize = 0;
    if (chat.config.reasoning) |lvl| {
        for (stops[1..stop_count], 1..) |stop, idx| {
            if (stop == lvl) {
                current = idx;
                break;
            }
        }
    }
    const section = ui.div(c).column().wFull().px(8).pt(7).pb(6).gap(6).opacity(if (disabled) 0.55 else 1);
    defer section.end();

    // Header row: conditional Fast toggle (left) + centered stop label + balanced right spacer (no reset button).
    const header = ui.div(c).row().wFull().itemsCenter().h(24);
    const left_slot = ui.div(c).row().w(30).itemsCenter();
    if (show_fast) {
        const fast_on = if (s.fast) |fp| fp.* else chat.config.fast;
        const fast_btn = ui.div(c).size(24, 24).center().control().rounded(6).tooltip(tr(.v6_fast_mode), .{});
        c.addA11y(fast_btn.index, .button, tr(.v6_fast_mode), "", fast_on, !disabled);
        const fit = c.interact(fast_btn.index, .{ .focusable = !disabled });
        if (fast_on) {
            _ = fast_btn.bg(p.warning_bg).border(p.warning.alpha(0.45));
        } else if (!disabled and (fit.hovered or fit.focus_visible)) {
            _ = fast_btn.bg(p.hover);
        }
        Icon.bolt.draw(c, 13, if (fast_on) p.warning else p.hint);
        fast_btn.end();
        if (!disabled and fit.clicked) {
            const next = !fast_on;
            if (s.fast) |fp| fp.* = next;
            chat.config.fast = next;
            s.model_params_dirty = true;
            c.changed = true;
        }
    }
    left_slot.end();
    const title = ui.div(c).row().grow().center();
    const title_text = if (show_think) tr(levelLabel(stops[current])) else tr(.v6_fast_mode);
    const title_color = if (show_think and current > 0) p.ring else if (!show_think and chat.config.fast) p.warning else c.theme.muted;
    ui.text(c, title_text, .{ .size = 12.5, .weight = .semibold, .color = title_color });
    title.end();
    ui.div(c).w(30).end();
    header.end();

    if (!show_think or stop_count < 2) return;

    const max_idx: usize = stop_count - 1;
    const step = (width - 16) / @as(f32, @floatFromInt(stop_count));
    const rail = ui.div(c).wFull().px(@max(0, (step - 26) / 2));
    const track = ui.div(c).wFull().h(26).roundedFull().bg(p.subtle).control();
    const it = c.interact(track.index, .{ .focusable = !disabled });
    c.adjustable(track.index, .{ .label = tr(.reasoning_level), .value = tr(levelLabel(stops[current])), .enabled = !disabled });
    if (it.focus_visible) _ = track.border(p.ring);
    var next = current;
    if (!disabled) {
        if (it.a11y_step > 0 or (it.focused and (c.input.key == .right or c.shortcut(.{ .key = ui.Shortcut.right })))) next = @min(max_idx, current + 1);
        if (it.a11y_step < 0 or (it.focused and (c.input.key == .left or c.shortcut(.{ .key = ui.Shortcut.left })))) next = current -| 1;
        if (it.pressed or (it.clicked and c.input.released)) if (it.rect) |rect| {
            next = @intFromFloat(@round(std.math.clamp((c.input.mouse.x - rect.x - 13) / step, 0, @as(f32, @floatFromInt(max_idx)))));
        };
    }
    const pos = step * @as(f32, @floatFromInt(current));
    if (current > 0) ui.div(c).absolute().size(26 + pos, 26).roundedFull().bg(p.ring).end();
    for (0..stop_count) |i| {
        const x = step * @as(f32, @floatFromInt(i));
        ui.div(c).absolute().offset(x + 10.75, 10.75).size(4.5, 4.5).roundedFull().bg(if (i < current) ui.Color.white.alpha(0.62) else c.theme.text.alpha(0.24)).end();
    }
    ui.div(c).absolute().offset(pos + 2, 2).size(22, 22).roundedFull().bg(.white).shadow(.{ .color = ui.Color.black.alpha(0.22), .blur = 4, .y = 1 }).end();
    track.end();
    rail.end();

    const ticks = ui.div(c).row().wFull().h(24);
    for (stops[0..stop_count], 0..) |stop, i| {
        const label = tr(levelLabel(stop));
        const tick = ui.div(c).w(step).h(24).center().control().rounded(6);
        defer tick.end();
        const ti = c.interact(tick.index, .{ .focusable = !disabled });
        c.addA11y(tick.index, .button, label, "", current == i, !disabled);
        if (current == i) _ = tick.bg(p.ring.alpha(0.12)) else if (ti.hovered and !disabled) _ = tick.bg(p.hover);
        if (ti.focus_visible) _ = tick.border(p.ring);
        ui.text(c, label, .{ .size = 10.5, .weight = if (i == current) .semibold else .regular, .color = if (ti.hovered or current == i) c.theme.text else p.hint });
        if (ti.clicked and !disabled) next = i;
    }
    ticks.end();

    if (next != current) {
        chat.config.reasoning = stops[next];
        if (spec) |sp| {
            chat.config.reasoning_mode = sp.think_map.mode;
            chat.config.reasoning_value = sp.think_map.valueFor(stops[next]);
        } else {
            chat.config.reasoning_mode = .effort;
            chat.config.reasoning_value = "";
        }
        s.model_params_dirty = true;
        c.changed = true;
    }
}

const Model = struct {
    name: Text,
    group: ?usize,
    provider: Text,
    endpoint: Text,
    tools: bool,
    web_search: bool,
    fast: bool,
    context_k: u32,
    custom: bool = false,
};

fn currentProviderIndex(s: *Composer, chat: *runtime.Chat) ?usize {
    if (s.needs_choice) return null;
    const cat = s.catalog orelse return null;
    if (chat.history.items.len > 0) {
        if (chat.origin) |origin| return cat.findByOrigin(origin);
    }
    if (s.provider_endpoint.len != 0) {
        if (cat.findByEndpoint(s.provider_protocol, s.provider_endpoint)) |idx| {
            if (cat.get(idx).isReady()) return idx;
        }
    }
    return cat.firstReady();
}

fn activeName(s: *Composer, c: *ui.Context, chat: *runtime.Chat) Text {
    if (s.catalog) |cat| {
        if (currentProviderIndex(s, chat)) |idx| return providers.displayName(c, cat.get(idx), idx);
    }
    return providers.label(chat.config.protocol);
}

fn currentSpec(s: *Composer, chat: *runtime.Chat) ?ModelSpec {
    const cat = s.catalog orelse return null;
    const idx = currentProviderIndex(s, chat) orelse return null;
    return cat.get(idx).findModel(s.model.text());
}

fn models(s: *Composer, c: *ui.Context, chat: *runtime.Chat, q: Text) ![]Model {
    var list: std.ArrayList(Model) = .empty;
    const a = c.alloc();
    if (s.catalog) |cat| {
        for (0..cat.slotCount()) |i| {
            const prof = cat.get(i);
            if (!prof.isReady()) continue;
            const pname = providers.displayName(c, prof, i);
            if (prof.model_specs.len > 0) {
                for (prof.model_specs) |spec| {
                    if (!matches(pname, q) and !matches(spec.id, q)) continue;
                    try list.append(a, .{
                        .name = spec.id,
                        .group = i,
                        .provider = pname,
                        .endpoint = prof.endpoint,
                        .tools = spec.tools,
                        .web_search = spec.web_search,
                        .fast = spec.fast,
                        .context_k = spec.context_k,
                    });
                }
            } else if (prof.model.len > 0) {
                if (!matches(pname, q) and !matches(prof.model, q)) continue;
                try list.append(a, .{
                    .name = prof.model,
                    .group = i,
                    .provider = pname,
                    .endpoint = prof.endpoint,
                    .tools = prof.tools,
                    .web_search = false,
                    .fast = false,
                    .context_k = prof.context_kib,
                });
            }
        }
        // Keep test catalogs with empty endpoint selectable for unit tests.
        if (list.items.len == 0 and q.len == 0 and cat.active.endpoint.len == 0 and cat.slotCount() == 1 and cat.active.models.len > 0) {
            const pname = providers.displayName(c, cat.active, 0);
            for (cat.active.models) |id| {
                try list.append(a, .{ .name = id, .group = 0, .provider = pname, .endpoint = "", .tools = false, .web_search = false, .fast = false, .context_k = cat.active.context_kib });
            }
        }
    } else {
        for (s.models) |id| {
            if (!matches(id, q)) continue;
            try list.append(a, .{ .name = id, .group = null, .provider = providers.label(chat.config.protocol), .endpoint = chat.config.endpoint, .tools = std.mem.eql(u8, id, chat.config.tool_model), .web_search = false, .fast = false, .context_k = chat.config.context_kib });
        }
    }
    if (!s.needs_choice and list.items.len == 0 and q.len > 0 and q.len <= 512 and std.mem.findAny(u8, q, "\r\n") == null) {
        const cur_idx = currentProviderIndex(s, chat);
        try list.append(a, .{ .name = q, .provider = tr(.custom_model), .group = cur_idx, .custom = true, .endpoint = chat.config.endpoint, .tools = false, .web_search = false, .fast = false, .context_k = chat.config.context_kib });
    }
    return list.items;
}

pub fn picker(s: *Composer, c: *ui.Context, p: Palette, draft: *ui.TextBuffer, width: f32, chat: *runtime.Chat, running: bool) void {
    const active = s.open and s.popup_kind == .model;
    const empty = if (s.catalog) |cat| cat.firstReady() == null and (cat.active.endpoint.len != 0 or cat.active.models.len == 0) and chat.history.items.len == 0 else false;
    const first = if (s.catalog) |cat| cat.active.endpoint.len == 0 and cat.others.items.len == 0 else false;
    const setup = tr(if (first) .add_provider else .composer_providers);
    const name = if (empty) setup else if (!s.needs_choice and s.model.text().len > 0) s.model.text() else tr(.choose_model);
    if (chat.changedEndpoint()) {
        if (s.open and s.popup_kind == .model) close(s, c, draft);
        const locked = ui.div(c).row().itemsCenter().gap(5).maxW(@min(280, @max(60, width))).px(7).h(27).clip();
        defer locked.end();
        c.addA11y(locked.index, .button, name, tr(.endpoint_changed), false, false);
        Icon.cpu.draw(c, 13, c.theme.muted);
        ui.text(c, name, .{ .size = 12, .mono = true, .color = c.theme.muted, .truncate = .middle });
        return;
    }
    const cur_idx = currentProviderIndex(s, chat);
    const cur_spec = currentSpec(s, chat);
    const label = c.print("{s}", .{name});
    var ready_matches: usize = 0;
    if (s.catalog) |cat| {
        for (0..cat.slotCount()) |i| {
            const prof = cat.get(i);
            if (!prof.isReady()) continue;
            if (prof.findModel(name) != null) ready_matches += 1;
        }
    }
    const duplicate = ready_matches >= 2;
    const fast_on = if (cur_spec) |sp| sp.fast and (if (s.fast) |fp| fp.* else chat.config.fast) else false;
    const trigger = ui.div(c).row().control().itemsCenter().gap(5).maxW(@min(296, @max(60, width))).px(7).h(27).rounded(7).clip().tooltip(label, .{});
    const it = c.interact(trigger.index, .{ .focusable = true });
    c.addA11y(trigger.index, .button, tr(.choose_model), c.print("{s} · {s}", .{ label, activeName(s, c, chat) }), active, true);
    if (active or it.hovered or it.focus_visible) _ = trigger.bg(p.hover);
    if (it.focus_visible) _ = trigger.border(p.ring);
    const fg = if (active or it.hovered) c.theme.text else c.theme.muted;
    const icon_ep = if (s.catalog) |cat| (if (cur_idx) |idx| cat.get(idx).endpoint else chat.config.endpoint) else chat.config.endpoint;
    if (width >= 105 and !providers.brand(c, icon_ep)) Icon.cpu.draw(c, 13, fg);
    ui.text(c, label, .{ .size = 12, .mono = true, .color = fg, .weight = .medium, .truncate = .middle });
    if (duplicate and width > 170) {
        const identity = ui.div(c).maxW(96);
        ui.text(c, c.print("· {s}", .{activeName(s, c, chat)}), .{ .size = 11, .color = p.hint, .truncate = .middle });
        identity.end();
    }
    if (fast_on and width > 130) Icon.bolt.draw(c, 12, p.warning);
    if (chat.config.reasoning) |level| if (width > 130) {
        const badge = ui.div(c).px(5).py(1).rounded(4).bg(p.ring.alpha(0.1));
        ui.text(c, tr(levelLabel(level)), .{ .size = 10.5, .weight = .semibold, .color = p.ring });
        badge.end();
    };
    Icon.chevDown.draw(c, 11, p.hint);
    trigger.end();
    if (it.clicked) toggle(s, c, true);
    if (!s.open or s.popup_kind != .model) return;
    if (empty) {
        const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
        const dismiss = shield.clicked() or controls.escape(c);
        shield.end();
        if (dismiss) return close(s, c, draft);
        const popup = nanoui.kit.popover(c, "provider-start", &s.open, c.rects.get(trigger.id()), .{ .placement = .top_end, .width = @min(310, c.size.w - 32), .padding = 14, .gap = 12, .dismissable = false }) orelse return;
        defer popup.end();
        _ = popup.div.bg(p.elevated).border(p.outline).rounded(12);
        ui.text(c, tr(if (first) .first_provider_hint else .composer_no_ready), .{ .size = 13, .wrap = true });
        if (ui.button(c, setup, .{ .variant = .primary, .size = 12, .focusable = true }).clicked) {
            s.configure = true;
            close(s, c, draft);
        }
        return;
    }
    const search = searchBox(s, c, p, draft, trigger.id()) orelse return;
    defer search.popup.end();
    const items = models(s, c, chat, search.query) catch return controls.banner(c, p, tr(.draft_memory), .danger);
    const show_fast = if (cur_spec) |sp| sp.fast else false;
    const show_think = if (cur_spec) |sp| sp.thinking else false;
    const has_bottom = show_fast or show_think;
    const bottom_h: f32 = if (show_think) 102 else if (show_fast) 40 else 0;
    const h = @max(24, search.height - 34 - bottom_h);
    const history_locked = chat.history.items.len > 0;
    var available: usize = 0;
    for (items) |item| {
        const enabled = !history_locked or item.custom or (cur_idx != null and item.group == cur_idx);
        if (enabled) available += 1;
    }
    search.navigate(s, c, available);
    {
        const id = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = h }, .gap = 1 }, "saved-models");
        defer ui.end(c);
        var y: f32 = 0;
        var last_group: ?usize = null;
        var has_last = false;
        var index: usize = 0;
        for (items) |item| {
            const enabled = !history_locked or item.custom or (cur_idx != null and item.group == cur_idx);
            if (!has_last or last_group != item.group) {
                groupLabel(c, p, item.provider, item.endpoint);
                last_group = item.group;
                has_last = true;
                y += 22;
            }
            const selected = (item.group == cur_idx or item.group == null) and std.mem.eql(u8, item.name, s.model.text());
            const focus = enabled and index == s.cursor;
            if (enabled) index += 1;
            if (focus) search.scroll(c, id, y, h);
            y += 27;
            ui.key(c, c.print("{d}:{s}", .{ item.group orelse 9999, item.name }));
            const tip = if (enabled) c.print("{s} · {s}", .{ item.provider, item.name }) else tr(.composer_locked_provider);
            const row = ui.div(c).row().wFull().h(26).px(8).gap(4).itemsCenter().rounded(7).opacity(if (enabled) 1 else 0.5).tooltip(tip, .{});
            defer row.end();
            const choice = c.interact(row.index, .{});
            c.addA11y(row.index, .button, item.name, item.provider, selected, enabled and !running);
            if (selected) _ = row.bg(p.active) else if (enabled and (choice.hovered or focus)) _ = row.bg(p.hover);
            const text = ui.div(c).row().grow();
            ui.text(c, item.name, .{ .size = 12, .mono = true, .weight = .medium, .truncate = .middle });
            text.end();
            if (item.web_search) {
                const cap = ui.div(c).size(16, 16).center().bg(p.ring.alpha(0.1)).rounded(4).tooltip(tr(.v6_cap_web), .{});
                Icon.globe.draw(c, 10, p.ring);
                cap.end();
            }
            if (item.fast) {
                const cap = ui.div(c).size(16, 16).center().bg(p.warning_bg).rounded(4).tooltip(tr(.v6_cap_fast), .{});
                Icon.bolt.draw(c, 10, p.warning);
                cap.end();
            }
            if (item.tools) {
                const cap = ui.div(c).size(16, 16).center().bg(p.inset).rounded(4).tooltip(tr(.tools_enabled), .{});
                Icon.wrench.draw(c, 10, c.theme.muted);
                cap.end();
            }
            ui.text(c, c.print("{d}K", .{item.context_k}), .{ .size = 10, .mono = true, .color = p.hint });
            if (selected) Icon.check.draw(c, 11, p.ring);
            if (enabled and !running and (choice.clicked or (search.accept and focus))) {
                s.selected_choice = .{ .provider_idx = item.group, .model = item.name };
                s.model.set(item.name);
                return close(s, c, draft);
            }
        }
        if (items.len == 0) {
            const msg = if (search.query.len == 0) tr(.composer_no_ready) else tr(.no_matches);
            ui.text(c, msg, .{ .size = 12, .color = p.hint, .wrap = true });
        }
    }
    if (has_bottom) {
        controls.divider(c, p);
        bottomControls(s, c, p, chat, cur_spec, show_fast, show_think, search.width, running);
    }
    controls.divider(c, p);
    const settings = ui.div(c).row().control().wFull().h(28).px(8).gap(8).itemsCenter().rounded(7);
    defer settings.end();
    const sit = c.interact(settings.index, .{ .focusable = true });
    c.addA11y(settings.index, .button, tr(.composer_providers), "", false, true);
    if (sit.hovered or sit.focus_visible) _ = settings.bg(p.hover);
    Icon.settings.draw(c, 15, c.theme.muted);
    ui.text(c, tr(.composer_providers), .{ .size = 12 });
    if (sit.clicked) {
        s.configure = true;
        s.open = false;
        c.changed = true;
    }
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
