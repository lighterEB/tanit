//! Per-model staged editor. Mutates the provider draft only on explicit confirmation.
const std = @import("std");
const ui = @import("nanoui").ui;
const i18n = @import("../i18n.zig");
const config = @import("../config.zig");
const ModelSpec = config.ModelSpec;
const ReasoningMode = config.ReasoningMode;
const controls = @import("controls.zig");
const Settings = @import("settings.zig");
const Palette = @import("theme.zig").Palette;
const Editor = @This();

const ctx_presets = [_]u32{ 32, 64, 128, 200, 256, 400, 512, 1000, 1050, 2000, 4000 };
const out_presets = [_]u32{ 0, 4, 8, 16, 32, 64, 128, 256, 512, 1000 };
const levels = [_]i18n.Key{ .v6_low, .v6_medium, .v6_high, .v6_xhigh, .reasoning_max };
const efforts = config.effort_names;
const budgets = [_][]const u8{ "4096", "8192", "16384", "32768", "65536" };

open: bool = false,
index: ?usize = null,
id: ui.TextBuffer = .{},
problem: ?i18n.Key = null,
tools: bool = false,
web_search: bool = false,
vision: bool = false,
fast: bool = false,
thinking: bool = false,
custom_ctx: ui.TextBuffer = .{},
decimal_output: bool = true,
custom_out: ui.TextBuffer = .{},
params: [3]ui.TextBuffer = @splat(.{}),
think_mode: ReasoningMode = .effort,
think_vals: [levels.len]ui.TextBuffer = @splat(.{}),
mapping_open: bool = false,

pub fn deinit(e: *Editor) void {
    e.id.deinit();
    e.custom_ctx.deinit();
    e.custom_out.deinit();
    for (&e.params) |*value| value.deinit();
    for (&e.think_vals) |*buf| buf.deinit();
}

pub fn show(e: *Editor, s: *Settings, c: *ui.Context, index: ?usize) void {
    e.index = index;
    e.open = true;
    e.problem = null;
    e.mapping_open = false;
    var num_buf: [64]u8 = undefined;
    for (&e.params) |*param| param.clear();
    if (index) |idx| {
        const spec = s.draft_models.items[idx];
        e.id.set(spec.id);
        for (&e.params, [_]?f64{ spec.input_price, spec.output_price, spec.temperature }) |*param, v| if (v) |n| param.set(std.fmt.bufPrint(&num_buf, "{d}", .{n}) catch "");
        e.tools = spec.tools;
        e.web_search = spec.web_search;
        e.vision = spec.vision;
        e.fast = spec.fast;
        e.thinking = spec.thinking;
        e.decimal_output = spec.decimal_output;
        e.custom_ctx.set(std.fmt.bufPrint(&num_buf, "{d}", .{spec.context_k}) catch "128");
        if (spec.max_out_k) |out_k| {
            e.custom_out.set(std.fmt.bufPrint(&num_buf, "{d}", .{out_k}) catch "");
        } else {
            e.custom_out.clear();
        }
        e.think_mode = spec.think_map.mode;
        e.setMap(spec.think_map);
    } else {
        e.id.clear();
        e.tools = false;
        e.web_search = false;
        e.vision = false;
        e.fast = false;
        e.thinking = false;
        e.decimal_output = true;
        e.custom_ctx.set("128");
        e.custom_out.clear();
        e.think_mode = .effort;
        for (&e.think_vals) |*buf| buf.clear();
    }
    e.id.focus();
    c.changed = true;
}

fn number(buf: *const ui.TextBuffer) ?f64 {
    const v = std.fmt.parseFloat(f64, buf.text()) catch return null;
    return if (std.math.isFinite(v) and v >= 0 and v <= 1e6) v else null;
}

fn currentSpec(e: *const Editor) ModelSpec {
    return .{
        .id = std.mem.trim(u8, e.id.text(), " \t"),
        .tools = e.tools,
        .web_search = e.web_search,
        .vision = e.vision,
        .input_price = number(&e.params[0]),
        .output_price = number(&e.params[1]),
        .temperature = number(&e.params[2]),
        .fast = e.fast,
        .thinking = e.thinking,
        .context_k = parseLimit(e.custom_ctx.text(), ModelSpec.max_context_k) orelse 0,
        .max_out_k = parseLimit(e.custom_out.text(), ModelSpec.max_output_k),
        .decimal_output = e.decimal_output,
        .think_map = .{
            .mode = e.think_mode,
            .low = std.mem.trim(u8, e.think_vals[0].text(), " \t"),
            .medium = std.mem.trim(u8, e.think_vals[1].text(), " \t"),
            .high = std.mem.trim(u8, e.think_vals[2].text(), " \t"),
            .xhigh = std.mem.trim(u8, e.think_vals[3].text(), " \t"),
            .max = std.mem.trim(u8, e.think_vals[4].text(), " \t"),
        },
    };
}

pub fn dirty(e: *const Editor, s: *Settings) bool {
    const idx = e.index orelse return e.id.text().len != 0;
    if (idx >= s.draft_models.items.len) return true;
    return !ModelSpec.eql(s.draft_models.items[idx], e.currentSpec());
}

fn setMap(e: *Editor, map: config.ThinkMap) void {
    inline for (efforts, 0..) |name, i| e.think_vals[i].set(@field(map, name));
}

fn parseLimit(raw: []const u8, limit: u32) ?u32 {
    const val = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t"), 10) catch return null;
    return if (val > 0 and val <= limit) val else null;
}

fn limitGroup(e: *Editor, c: *ui.Context, p: Palette, output: bool) void {
    const field = if (output) &e.custom_out else &e.custom_ctx;
    const presets: []const u32 = if (output) &out_presets else &ctx_presets;
    const label = i18n.tr(if (output) .v6_model_out_lbl else .v6_model_ctx_lbl);
    const group = ui.div(c).column().wFull().gap(5);
    defer group.end();
    const header = ui.div(c).row().wFull().itemsCenter().justifyBetween();
    ui.text(c, label, .{ .size = 12, .weight = .semibold });
    const custom = ui.div(c).row().w(106).itemsCenter().gap(5);
    const input = ui.textField(c, field, .{ .label = label, .placeholder = i18n.tr(if (output) .v6_default_auto else .v6_custom_k), .width = .fill, .mono = true, .size = 11.5, .select_all_on_focus = true });
    if (input.changed) {
        if (output) e.decimal_output = true;
        e.problem = null;
    }
    const raw = std.mem.trim(u8, field.text(), " \t");
    const value = if (output and raw.len == 0) @as(?u32, 0) else parseLimit(raw, if (output) ModelSpec.max_output_k else ModelSpec.max_context_k);
    ui.text(c, "K", .{ .size = 11, .mono = true, .color = if (value == null) c.theme.danger else p.hint });
    custom.end();
    header.end();
    const row = ui.div(c).row().wFull().wrapRows(5).gap(5);
    for (presets) |k| {
        const name = switch (k) {
            0 => i18n.tr(.v6_default_auto),
            1050 => "1.05M",
            1000, 2000, 4000 => c.print("{d}M", .{k / 1000}),
            else => c.print("{d}K", .{k}),
        };
        if (ui.button(c, name, .{ .size = 11.5, .variant = if (value == k) .primary else .secondary }).clicked) {
            if (k == 0) field.clear() else field.set(c.print("{d}", .{k}));
            if (output) e.decimal_output = true;
            e.problem = null;
            c.changed = true;
        }
    }
    row.end();
    if (value == null) ui.text(c, i18n.tr(if (output) .v6_invalid_out else .v6_invalid_ctx), .{ .size = 11, .wrap = true, .color = c.theme.danger });
}

fn capChip(c: *ui.Context, p: Palette, icon_name: []const u8, label: []const u8, active: bool) bool {
    const chip = ui.div(c).row().control().itemsCenter().gap(5).h(28).px(10).rounded(7).bg(if (active) c.theme.accent else c.theme.surface).border(if (active) c.theme.accent else c.theme.border);
    defer chip.end();
    c.addA11y(chip.index, .button, label, "", active, true);
    const it = c.interact(chip.index, .{ .focusable = true });
    if (!active and (it.hovered or it.focus_visible)) _ = chip.bg(p.hover).border(if (it.focus_visible) p.ring else p.outline);
    const fg = if (active) c.theme.accent_text else c.theme.text;
    ui.icon(c, icon_name, .{ .size = 12, .color = fg });
    ui.text(c, label, .{ .size = 11.5, .weight = if (active) .semibold else .medium, .color = fg });
    return it.clicked;
}

pub fn draw(e: *Editor, s: *Settings, c: *ui.Context, p: Palette) void {
    defer controls.deliver(&e.problem, .danger);
    const max_h: f32 = if (e.mapping_open and e.thinking) 696 else if (e.thinking) 570 else 480;
    const modal = ui.div(c).column().w(@min(504, c.size.w - 32)).h(@min(max_h, c.size.h - 44)).p(18).gap(13).rounded(13).bg(p.elevated).border(p.outline).shadowLg();
    defer modal.end();

    const head = ui.div(c).row().wFull().itemsCenter().justifyBetween();
    ui.text(c, if (e.index == null) i18n.tr(.v6_add_model_title) else i18n.tr(.v6_edit_model_title), .{ .size = 14.5, .weight = .semibold });
    const close_model = controls.iconButton(c, p, "xmark", i18n.tr(.close), false);
    head.end();

    const field = ui.div(c).column().wFull().gap(5);
    const line = ui.div(c).row().wFull().justifyBetween();
    ui.text(c, i18n.tr(.v6_model_id_lbl), .{ .size = 12, .weight = .semibold });
    ui.text(c, i18n.tr(.v6_model_id_req), .{ .size = 11, .color = p.hint });
    line.end();
    const marked = Settings.composing(c);
    const input = ui.textField(c, &e.id, .{ .placeholder = i18n.tr(.enter_id), .label = i18n.tr(.v6_model_id_lbl), .width = .fill, .mono = true, .select_all_on_focus = true });
    field.end();
    if (input.changed) e.problem = null;

    {
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 13, .padding = .{ .right = 4 } });
        defer ui.end(c);

        // Capabilities
        const caps = ui.div(c).column().wFull().gap(6);
        ui.text(c, i18n.tr(.v6_model_caps_lbl), .{ .size = 12, .weight = .semibold });
        const chips = ui.div(c).row().wFull().wrapRows(6).gap(6);
        if (capChip(c, p, "wrench.and.screwdriver", i18n.tr(.v6_cap_tools), e.tools)) {
            e.tools = !e.tools;
            c.changed = true;
        }
        if (capChip(c, p, "globe", i18n.tr(.v6_cap_web), e.web_search)) {
            e.web_search = !e.web_search;
            c.changed = true;
        }
        if (capChip(c, p, "photo", i18n.tr(.image_input), e.vision)) {
            e.vision = !e.vision;
            c.changed = true;
        }
        if (s.protocol.metadata().priority and capChip(c, p, "bolt", i18n.tr(.v6_cap_fast), e.fast)) {
            e.fast = !e.fast;
            c.changed = true;
        }
        if (capChip(c, p, "sparkles", i18n.tr(.v6_cap_think), e.thinking)) {
            e.thinking = !e.thinking;
            if (!e.thinking) e.mapping_open = false;
            c.changed = true;
        }
        chips.end();
        ui.text(c, i18n.tr(.v6_web_hint), .{ .size = 11, .color = p.hint, .wrap = true });
        caps.end();

        e.limitGroup(c, p, false);
        e.limitGroup(c, p, true);

        for (&e.params, [_]i18n.Key{ .price_input, .price_output, .temperature_label }) |*param, key| {
            const label = i18n.tr(key);
            ui.text(c, label, .{ .size = 12, .color = c.theme.muted });
            _ = ui.textField(c, param, .{ .label = label, .width = .fill, .size = 12 });
        }

        // Collapsible thinking mapping
        if (e.thinking) {
            const think = ui.div(c).column().wFull().px(11).py(8).gap(8).rounded(8).bg(p.inset).border(c.theme.border);
            defer think.end();
            ui.text(c, i18n.tr(.reasoning_available), .{ .size = 12, .weight = .semibold });
            const choices = ui.div(c).row().wFull().wrapRows(5).gap(5);
            const spec = e.currentSpec();
            const defaults = ModelSpec.defaultEffort(spec.id);
            const automatic = !spec.think_map.hasAny() and e.think_mode == .effort;
            const map = if (automatic) defaults else spec.think_map;
            inline for (levels, efforts, 0..) |key, name, i| {
                const active = @field(map, name).len != 0;
                if (ui.button(c, i18n.tr(key), .{ .size = 11.5, .variant = if (active) .primary else .secondary }).clicked) {
                    if (automatic) e.setMap(defaults);
                    if (active) {
                        e.think_vals[i].clear();
                        if (!e.currentSpec().think_map.hasAny()) {
                            e.thinking = false;
                            e.mapping_open = false;
                            e.think_mode = .effort;
                        }
                    } else e.think_vals[i].set(if (e.think_mode == .effort) name else budgets[i]);
                    e.problem = null;
                    c.changed = true;
                }
            }
            choices.end();
            const header = ui.div(c).row().control().wFull().itemsCenter().h(20).gap(6);
            const label = i18n.tr(.v6_think_map_section);
            c.addA11y(header.index, .button, label, "", e.mapping_open, true);
            const hit = c.interact(header.index, .{ .focusable = true });
            if (hit.clicked) {
                e.mapping_open = !e.mapping_open;
                c.changed = true;
            }
            ui.icon(c, "slider.horizontal.3", .{ .size = 11, .color = p.hint });
            ui.text(c, label, .{ .size = 12, .weight = .semibold });
            ui.div(c).grow().end();
            ui.text(c, if (e.think_mode == .budget) "budget" else "effort", .{ .size = 10.5, .mono = true, .color = p.hint });
            ui.icon(c, if (e.mapping_open) "chevron.down" else "chevron.right", .{ .size = 10, .color = if (hit.focus_visible) p.ring else p.hint });
            header.end();
            if (e.mapping_open) {
                const presets = ui.div(c).row().gap(6).itemsCenter();
                if (ui.button(c, i18n.tr(.v6_think_map_preset_effort), .{ .size = 11, .variant = if (e.think_mode == .effort) .primary else .secondary }).clicked) {
                    e.think_mode = .effort;
                    for (&e.think_vals, efforts) |*buf, val| buf.set(val);
                    e.problem = null;
                    c.changed = true;
                }
                if (ui.button(c, i18n.tr(.v6_think_map_preset_budget), .{ .size = 11, .variant = if (e.think_mode == .budget) .primary else .secondary }).clicked) {
                    e.think_mode = .budget;
                    for (&e.think_vals, budgets) |*buf, val| buf.set(val);
                    e.problem = null;
                    c.changed = true;
                }
                presets.end();
                for (0..(levels.len + 1) / 2) |r| {
                    const row = ui.div(c).row().wFull().itemsCenter().gap(8);
                    defer row.end();
                    for (0..2) |col| {
                        const idx = r * 2 + col;
                        if (idx >= levels.len) break;
                        const cell = ui.div(c).row().grow().itemsCenter().gap(6);
                        const lbl = ui.div(c).row().w(48).itemsCenter();
                        ui.text(c, i18n.tr(levels[idx]), .{ .size = 11, .color = p.hint });
                        lbl.end();
                        if (ui.textField(c, &e.think_vals[idx], .{ .label = i18n.tr(levels[idx]), .placeholder = "—", .width = .fill, .mono = true, .size = 11.5 }).changed) e.problem = null;
                        cell.end();
                    }
                }
                ui.text(c, i18n.tr(.v6_think_map_hint), .{ .size = 11, .color = p.hint, .wrap = true });
            }
        }
    }

    const actions = ui.div(c).row().wFull().justifyEnd().gap(8);
    defer actions.end();
    const outside = if (c.rects.get(modal.id())) |r| c.input.pressed and !r.contains(c.input.mouse) else false;
    if (ui.button(c, i18n.tr(.cancel), .{ .variant = .secondary }).clicked or close_model or (!marked and controls.escape(c)) or outside) {
        e.id.clear();
        e.open = false;
        c.changed = true;
        return;
    }
    if (ui.button(c, i18n.tr(.v6_save_model), .{}).clicked or (!marked and input.submitted)) {
        const spec = e.currentSpec();
        if (spec.context_k == 0 or (spec.max_out_k == null and std.mem.trim(u8, e.custom_out.text(), " \t").len != 0)) return;
        for (&e.params, 0..) |*param, i| {
            if (param.text().len == 0) continue;
            if (number(param) == null or (i == 2 and number(param).? > if (s.protocol == .anthropic) @as(f64, 1) else 2)) {
                e.problem = if (i == 2) .temperature_invalid else .price_invalid;
                c.changed = true;
                return;
            }
        }
        if (!spec.validOutput()) {
            e.problem = .model_output_limit;
            c.changed = true;
            return;
        }
        if (spec.id.len == 0 or spec.id.len > 512 or std.mem.findAny(u8, spec.id, "\r\n\x00") != null) {
            e.problem = .v6_invalid_id;
            c.changed = true;
            return;
        }
        if (spec.thinking and e.think_mode == .budget and !spec.think_map.hasAny()) {
            e.problem = .reasoning_mapping_error;
            c.changed = true;
            return;
        }
        inline for (efforts) |name| {
            const val = @field(spec.think_map, name);
            if (val.len > 64 or std.mem.findAny(u8, val, "\r\n\x00") != null or
                (spec.thinking and e.think_mode == .budget and val.len > 0 and (parseLimit(val, std.math.maxInt(u32) - 1024) orelse 0) < 1024))
            {
                e.problem = .reasoning_mapping_error;
                c.changed = true;
                return;
            }
        }
        for (s.draft_models.items, 0..) |other, i| {
            if (e.index != null and e.index.? == i) continue;
            if (std.mem.eql(u8, other.id, spec.id)) {
                e.problem = .v6_invalid_id;
                c.changed = true;
                return;
            }
        }
        const a = std.heap.c_allocator;
        const cloned = config.cloneModelSpec(a, spec) catch {
            e.problem = .system_memory;
            return;
        };
        if (e.index) |idx| {
            config.freeModelSpec(a, s.draft_models.items[idx]);
            s.draft_models.items[idx] = cloned;
        } else {
            if (s.draft_models.items.len >= 256) {
                config.freeModelSpec(a, cloned);
                e.problem = .model_limit;
                return;
            }
            s.draft_models.append(a, cloned) catch {
                config.freeModelSpec(a, cloned);
                e.problem = .system_memory;
                return;
            };
        }
        e.open = false;
        e.id.clear();
        s.notice = null;
        c.changed = true;
    }
}
