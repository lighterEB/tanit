const std = @import("std");
const i18n = @import("../i18n.zig");
const ui = @import("nanoui").ui;
const Settings = @import("settings.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Protocol = @import("../config.zig").Protocol;

pub const Preset = struct {
    name: []const u8 = "",
    url: []const u8 = "",
    protocol: Protocol = .chat,
    svg: ?[]const u8 = null,
    bearer: bool = false,
    localized: ?i18n.Key = null,

    fn title(preset: Preset) []const u8 {
        return if (preset.localized) |key| i18n.tr(key) else preset.name;
    }
};

const presets = [_]Preset{
    .{ .name = "OpenAI", .url = "https://api.openai.com/v1", .svg = @embedFile("brands/openai.svg"), .bearer = true },
    .{ .name = "Anthropic", .url = "https://api.anthropic.com/v1", .protocol = .anthropic, .svg = @embedFile("brands/anthropic.svg"), .bearer = true },
    .{ .name = "Google Gemini", .url = "https://generativelanguage.googleapis.com/v1beta/models", .protocol = .gemini, .svg = @embedFile("brands/googlegemini.svg"), .bearer = true },
    .{ .name = "DeepSeek", .url = "https://api.deepseek.com/v1", .svg = @embedFile("brands/deepseek.svg"), .bearer = true },
    .{ .name = "OpenRouter", .url = "https://openrouter.ai/api/v1", .svg = @embedFile("brands/openrouter.svg"), .bearer = true },
    .{ .name = "Ollama", .url = "http://127.0.0.1:11434/v1", .svg = @embedFile("brands/ollama.svg") },
    .{ .name = "LM Studio", .url = "http://127.0.0.1:1234/v1", .svg = @embedFile("brands/lmstudio.svg") },
    .{ .name = "Mistral AI", .url = "https://api.mistral.ai/v1", .svg = @embedFile("brands/mistralai.svg"), .bearer = true },
    .{ .name = "Alibaba Cloud", .localized = .v6_alibaba, .url = "https://dashscope.aliyuncs.com/compatible-mode/v1", .svg = @embedFile("brands/alibabacloud.svg"), .bearer = true },
    .{ .localized = .custom },
};

fn matchingPreset(endpoint: []const u8) ?Preset {
    for (presets) |preset| {
        if (preset.url.len == 0) continue;
        const base = std.mem.trimEnd(u8, preset.url, "/");
        if (!std.mem.startsWith(u8, endpoint, base)) continue;
        if (endpoint.len != base.len and endpoint[base.len] != '/') continue;
        return preset;
    }
    return null;
}

pub fn brand(c: *ui.Context, endpoint: []const u8) bool {
    const preset = matchingPreset(endpoint) orelse return false;
    const bytes = preset.svg orelse return false;
    _ = ui.svg(c, .{ .key = preset.name, .bytes = bytes, .size = 14 });
    return true;
}

pub fn displayName(c: *ui.Context, profile: @import("../config.zig").Profile, index: usize) []const u8 {
    const name = std.mem.trim(u8, profile.name, " \t\r\n");
    if (name.len != 0) return name;
    if (matchingPreset(profile.endpoint)) |preset| return preset.title();
    return i18n.fmt(c, .unnamed_provider, .{index + 1});
}

const protocols = std.meta.tags(Protocol);

pub fn label(protocol: Protocol) []const u8 {
    return switch (protocol) {
        .chat => "Chat Completions",
        .responses => "Responses",
        .anthropic => "Anthropic Messages",
        .gemini => "Gemini",
    };
}

pub fn count(s: *const Settings) usize {
    return s.catalog.others.items.len + @as(usize, @intFromBool(s.catalog.active.endpoint.len != 0));
}

pub fn icon(c: *ui.Context, p: Palette, url: []const u8) void {
    const box = ui.div(c).size(30, 30).center().rounded(8).bg(p.inset).border(c.theme.border);
    defer box.end();
    if (!brand(c, url)) ui.icon(c, "cpu", .{ .size = 16, .color = c.theme.muted });
}

pub fn view(c: *ui.Context, s: *Settings, p: Palette) void {
    const bar = ui.div(c).row().wFull().justifyEnd();
    const add = ui.div(c).row().itemsCenter().control().rounded(7).gap(5).px(10).h(30).bg(c.theme.accent);
    c.addA11y(add.index, .button, i18n.tr(.add_provider), "", s.directory_open, true);
    const action = c.interact(add.index, .{ .focusable = true });
    if (action.focus_visible or action.hovered) _ = add.border(p.focused);
    ui.icon(c, "plus", .{ .size = 13, .color = c.theme.accent_text });
    ui.text(c, i18n.tr(.add_provider), .{ .size = 12.5, .weight = .medium, .color = c.theme.accent_text });
    if (action.clicked) {
        s.directory_open = true;
        c.changed = true;
    }
    add.end();
    bar.end();
    if (s.directory_open) templates(c, s, p, c.rects.get(add.id()));
    const section = ui.div(c).column().wFull().gap(7);
    ui.text(c, i18n.tr(.v6_configured), .{ .size = 12, .weight = .semibold, .color = c.theme.muted });
    const list = Settings.card(c).px(0).py(0).gap(0).clip();
    if (count(s) == 0) {
        const empty = ui.div(c).column().wFull().px(14);
        Settings.infoRow(c, i18n.tr(.v6_empty), "", null);
        empty.end();
    }
    var first = true;
    for (0..s.catalog.others.items.len + 1) |i| {
        const prof = s.catalog.get(i);
        if (prof.endpoint.len == 0) continue;
        if (!first) controls.divider(c, p);
        first = false;
        const name = displayName(c, prof, i);
        const full = c.print("{s} · {s}", .{ name, prof.endpoint });
        ui.keyInt(c, i);
        const row = ui.div(c).row().wFull().itemsCenter().control().px(14).py(11).gap(14).tooltip(full, .{});
        defer row.end();
        c.addA11y(row.index, .button, full, "", i == 0, true);
        const it = c.interact(row.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = row.bg(p.hover);
        if (it.clicked) s.navigate(c, .{ .profile = i });
        icon(c, p, prof.endpoint);
        const info = ui.div(c).column().grow().gap(2).clip();
        const head = ui.div(c).row().wFull().itemsCenter().gap(6);
        const title = ui.div(c).row().grow().clip();
        ui.text(c, name, .{ .size = 13, .weight = .medium, .truncate = .middle });
        title.end();
        if (prof.isReady()) {
            controls.badge(c, i18n.tr(.v6_ready_tag), p.success_bg, c.theme.success, null);
        } else if (prof.bearer and prof.key.len == 0) {
            controls.badge(c, i18n.tr(.v6_missing_key), p.warning_bg, c.theme.text, null);
        } else {
            controls.badge(c, i18n.tr(.v6_unavailable), p.warning_bg, c.theme.text, null);
        }
        head.end();
        const ids = std.mem.join(c.alloc(), ", ", prof.models) catch prof.model;
        ui.text(c, c.print("{s} · {s}", .{ prof.endpoint, if (ids.len > 0) ids else prof.model }), .{ .size = 11.5, .mono = true, .color = c.theme.muted, .truncate = .middle });
        info.end();
        ui.icon(c, "chevron.right", .{ .size = 12, .color = p.hint });
    }
    list.end();
    section.end();
}

fn templates(c: *ui.Context, s: *Settings, p: Palette, anchor: ?ui.Rect) void {
    const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
    const outside = shield.clicked();
    shield.end();
    if (outside) {
        s.directory_open = false;
        c.changed = true;
        return;
    }
    const popup = @import("nanoui").kit.popover(c, "provider-templates", &s.directory_open, anchor, .{ .width = @min(c.size.w - 16, 332), .placement = .bottom_end, .padding = 10, .gap = 6 }) orelse return;
    defer popup.end();
    _ = popup.div.bg(p.elevated).border(p.outline).gap(6);
    Settings.heading(c, .v6_select_tpl);
    for (0..presets.len / 2) |i| {
        const line = ui.div(c).row().wFull().gap(6);
        defer line.end();
        for (presets[i * 2 ..][0..2]) |preset| {
            const name = preset.title();
            ui.key(c, name);
            const btn = ui.div(c).row().w(153).itemsCenter().gap(8).h(32).px(9).control().rounded(8).bg(c.theme.surface).border(c.theme.border);
            defer btn.end();
            c.addA11y(btn.index, .button, name, "", false, true);
            const it = c.interact(btn.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = btn.bg(p.hover).border(p.outline);
            if (!brand(c, preset.url)) ui.icon(c, "plus", .{ .size = 14, .color = c.theme.muted });
            ui.text(c, name, .{ .size = 12, .weight = .medium });
            if (it.clicked) s.navigate(c, .{ .preset = preset });
        }
    }
}

// Keep gateway prefixes and never treat a hostname like “responses” as a path.
pub fn resolve(buf: *[4096]u8, input: []const u8, protocol: Protocol) ![]const u8 {
    const uri = std.Uri.parse(input) catch return error.InvalidConfig;
    if (uri.host == null or uri.user != null or uri.password != null or uri.query != null or uri.fragment != null) return error.InvalidConfig;
    const url = std.mem.trimEnd(u8, input, "/");
    const parts = std.mem.cut(u8, url, "://") orelse return error.InvalidConfig;
    if (std.mem.findScalar(u8, parts[1], '/') == null) return std.fmt.bufPrint(buf, "{s}/{s}{s}", .{ url, if (protocol == .gemini) @as([]const u8, "v1beta") else "v1", protocol.suffix() }) catch error.InvalidConfig;
    for (protocols) |other| {
        if (std.mem.endsWith(u8, url, other.suffix())) {
            if (protocol == other) return url;
            return std.fmt.bufPrint(buf, "{s}{s}", .{ url[0 .. url.len - other.suffix().len], protocol.suffix() }) catch error.InvalidConfig;
        }
    }
    if (std.mem.endsWith(u8, url, "/v1beta") or std.mem.endsWith(u8, url, "/v1") or std.mem.endsWith(u8, input, "/")) return std.fmt.bufPrint(buf, "{s}{s}", .{ url, protocol.suffix() }) catch error.InvalidConfig;
    return url;
}

test "protocol URL resolution preserves prefixes and explicit custom paths" {
    var buf: [4096]u8 = undefined;
    try std.testing.expectEqualStrings("https://responses/v1/messages", try resolve(&buf, "https://responses", .anthropic));
    try std.testing.expectEqualStrings("https://host/gw/v1/responses", try resolve(&buf, "https://host/gw/v1/chat/completions", .responses));
    try std.testing.expectEqualStrings("https://host/v1/messages", try resolve(&buf, "https://host/v1/", .anthropic));
    try std.testing.expectEqualStrings("https://host/v1/messages", try resolve(&buf, "https://host/v1/messages", .anthropic));
    try std.testing.expectEqualStrings("https://host/custom", try resolve(&buf, "https://host/custom", .chat));
    try std.testing.expectError(error.InvalidConfig, resolve(&buf, "https://key@host/v1", .chat));
}
