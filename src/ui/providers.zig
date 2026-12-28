const std = @import("std");
const ui = @import("nanoui").ui;
const Settings = @import("settings.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");

const Preset = struct {
    name: []const u8,
    url: []const u8,
    svg: ?[]const u8 = null,
    bearer: bool = false,
};

const presets = [_]Preset{
    .{ .name = "自定义", .url = "" },
    .{ .name = "OpenAI", .url = "https://api.openai.com/v1/chat/completions", .svg = @embedFile("brands/openai.svg"), .bearer = true },
    .{ .name = "Ollama", .url = "http://127.0.0.1:11434/v1/chat/completions", .svg = @embedFile("brands/ollama.svg") },
};

pub fn view(c: *ui.Context, s: *Settings, p: Palette) void {
    const disabled = s.probe != null;
    if (s.catalog.active.endpoint.len != 0 or s.catalog.others.items.len != 0) {
        const list = ui.div(c).column().wFull().gap(5);
        defer list.end();
        for (0..s.catalog.others.items.len + 1) |i| {
            const prof = if (i == 0) s.catalog.active else s.catalog.others.items[i - 1];
            const selected = s.edited == i;
            ui.keyInt(c, i);
            const label = c.print("{s} · {s}", .{ prof.model, prof.endpoint });
            const row = ui.div(c).row().control().wFull().h(32).px(10).gap(8).itemsCenter().rounded(8).border(if (selected) p.focused else c.theme.border).opacity(if (disabled) 0.5 else 1);
            defer row.end();
            c.addA11y(row.index, .button, label, "", selected, !disabled);
            const it = c.interact(row.index, .{ .focusable = !disabled });
            if (selected) {
                _ = row.bg(p.inset);
            } else if (!disabled and (it.hovered or it.focus_visible)) {
                _ = row.bg(p.hover);
            } else {
                _ = row.bg(c.theme.surface);
            }
            if (!disabled and it.clicked) {
                s.selectProfile(i, prof);
                c.changed = true;
            }
            ui.div(c).size(6, 6).roundedFull().bg(if (i == 0) c.theme.success else p.hint.alpha(0.45)).end();
            const text_wrap = ui.div(c).row().grow().itemsCenter().clip();
            ui.text(c, label, .{
                .size = 12.5,
                .weight = if (selected) .medium else .regular,
                .color = if (selected or (!disabled and it.hovered)) c.theme.text else c.theme.muted,
                .truncate = .middle,
            });
            text_wrap.end();
            if (prof.bearer) ui.icon(c, "lock", .{ .size = 11, .color = p.hint });
            controls.badge(c, c.print("{d}K", .{prof.context_kib}), p.subtle, c.theme.muted, null);
            if (i == 0) controls.badge(c, "当前", p.success_bg, c.theme.success, null);
        }
    }

    const row = ui.div(c).row().itemsCenter().wFull().wrapRows(6).gap(8);
    defer row.end();
    ui.text(c, "添加供应商", .{ .size = 12, .weight = .medium, .color = c.theme.muted });
    for (presets) |preset| {
        const active = s.edited == null and std.mem.eql(u8, s.url.text(), preset.url);
        const card = ui.div(c).row().control().itemsCenter().gap(6).h(30).px(11).rounded(8).border(if (active) p.focused else c.theme.border).opacity(if (disabled) 0.5 else 1);
        defer card.end();
        c.addA11y(card.index, .button, preset.name, "", active, !disabled);
        const it = c.interact(card.index, .{ .focusable = !disabled });
        if (active) {
            _ = card.bg(p.inset);
        } else if (!disabled and (it.hovered or it.focus_visible)) {
            _ = card.bg(p.hover);
        } else {
            _ = card.bg(c.theme.surface);
        }
        if (preset.svg) |bytes| {
            _ = ui.svg(c, .{ .key = preset.name, .bytes = bytes, .size = 15 });
        } else {
            ui.icon(c, "plus", .{ .size = 12, .color = c.theme.muted });
        }
        ui.text(c, preset.name, .{
            .size = 12.5,
            .weight = if (active) .semibold else .medium,
            .color = if (active or (!disabled and it.hovered)) c.theme.text else c.theme.muted,
        });
        if (!disabled and it.clicked) {
            if (s.discovery) |d| d.cancel();
            s.edited = null;
            s.url.set(preset.url);
            s.key.clear();
            s.model.clear();
            s.bearer = preset.bearer;
            s.tools = false;
            s.include_usage = false;
            s.context_kib = @import("../core/context.zig").default_kib;
            s.notice = "";
            c.changed = true;
        }
    }
}
