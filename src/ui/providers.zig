const std = @import("std");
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
};

const presets = [_]Preset{
    .{},
    .{ .name = "OpenAI", .url = "https://api.openai.com/v1", .svg = @embedFile("brands/openai.svg"), .bearer = true },
    .{ .name = "Anthropic", .url = "https://api.anthropic.com/v1", .protocol = .anthropic, .bearer = true },
    .{ .name = "Ollama", .url = "http://127.0.0.1:11434/v1", .svg = @embedFile("brands/ollama.svg") },
};

const protocols = std.meta.tags(Protocol);

pub const ProtocolPicker = struct {
    open: bool = false,
    cursor: usize = 0,
    pointer: ui.Point = .{ .x = 0, .y = 0 },

    pub fn draw(self: *ProtocolPicker, c: *ui.Context, p: Palette, current: Protocol) ?Protocol {
        const row = ui.div(c).row().wFull().wrapRows(2).gap(8).itemsCenter().justifyBetween().py(6);
        defer row.end();
        ui.text(c, "请求协议", .{ .size = 13, .weight = .medium });
        const trigger = ui.div(c).row().control().w(214).h(32).px(10).gap(8).itemsCenter().rounded(7);
        // The focused trigger otherwise consumes Return before the list can.
        const accept = self.open and c.shortcut(.{ .key = ui.Shortcut.enter });
        const it = c.interact(trigger.index, .{ .focusable = true });
        c.addA11y(trigger.index, .button, "选择请求协议", label(current), self.open, true);
        _ = trigger.bg(if (it.hovered) p.hover else c.theme.surface).border(if (self.open or it.focus_visible) p.focused else c.theme.border);
        ui.text(c, label(current), .{ .size = 13, .truncate = .ellipsis });
        ui.spacer(c);
        ui.icon(c, "chevron.down", .{ .size = 11, .color = c.theme.muted });
        trigger.end();
        if (accept) {
            self.open = false;
            return protocols[self.cursor];
        }
        if (it.clicked) {
            self.open = !self.open;
            self.cursor = std.mem.findScalar(Protocol, protocols, current) orelse 0;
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
        const popup = @import("nanoui").kit.popover(c, "request-protocol", &self.open, c.rects.get(trigger.id()), .{ .width = 214, .placement = .bottom_end, .padding = 5, .gap = 4 }) orelse return null;
        defer popup.end();
        if (!self.open) return null;
        _ = popup.div.bg(p.elevated).border(p.outline);
        const moved = !std.meta.eql(self.pointer, c.input.mouse);
        self.pointer = c.input.mouse;
        if (c.shortcut(.{ .key = ui.Shortcut.down })) self.cursor = (self.cursor + 1) % protocols.len;
        if (c.shortcut(.{ .key = ui.Shortcut.up })) self.cursor = (self.cursor + protocols.len - 1) % protocols.len;
        for (protocols, 0..) |kind, i| {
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

pub fn label(protocol: Protocol) []const u8 {
    return switch (protocol) {
        .chat => "Chat Completions",
        .responses => "Responses",
        .anthropic => "Anthropic Messages",
    };
}

pub fn view(c: *ui.Context, s: *Settings, p: Palette) void {
    const disabled = s.probe != null or s.saving != null;
    const wide = c.size.w >= 1080;
    if (s.catalog.active.endpoint.len != 0 or s.catalog.others.items.len != 0) {
        controls.sectionHead(c, p, "已配置");
        const list = ui.div(c).column().wFull().gap(4);
        defer list.end();
        for (0..s.catalog.others.items.len + 1) |i| {
            const prof = s.catalog.get(i);
            if (prof.endpoint.len == 0) continue;
            const selected = s.edited == i;
            const title = if (prof.name.len != 0) prof.name else prof.model;
            const full = c.print("{s} · {s}", .{ title, prof.endpoint });
            ui.keyInt(c, i);
            const row = ui.div(c).row().control().wFull().h(60).px(10).gap(6).itemsCenter().rounded(8).tooltip(full, .{});
            defer row.end();
            c.addA11y(row.index, .button, full, "", selected, !disabled);
            const it = c.interact(row.index, .{ .focusable = !disabled });
            if (selected) {
                _ = row.bg(c.theme.surface).border(p.focused);
            } else if (!disabled and (it.hovered or it.focus_visible)) _ = row.bg(p.hover);
            if (!disabled and it.clicked) s.navigate(c, .{ .profile = i });
            const text = ui.div(c).column().grow().gap(4).clip();
            ui.text(c, title, .{ .size = 13, .weight = .medium, .truncate = .middle });
            const detail = if (prof.name.len > 0) prof.model else if (std.mem.cut(u8, prof.endpoint, "://")) |parts| parts[1] else prof.endpoint;
            ui.text(c, c.print("{s} · {s}", .{ if (prof.protocol == .chat) "Chat" else if (prof.protocol == .anthropic) "Anthropic" else "Responses", detail }), .{ .size = 11.5, .color = c.theme.muted, .truncate = .middle });
            text.end();
            if (i == 0) controls.badge(c, "当前", p.success_bg, c.theme.success, null);
        }
    }
    controls.sectionHead(c, p, "添加供应商");
    const choices = if (wide) ui.div(c).column().wFull().gap(3) else ui.div(c).row().wFull().wrapRows(4).gap(4);
    defer choices.end();
    for (presets, 0..) |preset, i| {
        const active = s.edited == null and std.mem.eql(u8, s.preset.url, preset.url);
        const name = if (preset.name.len == 0) "自定义" else preset.name;
        ui.keyInt(c, i);
        const card = ui.div(c).row().control().itemsCenter().gap(8).h(34).px(10).rounded(7);
        defer card.end();
        if (wide) _ = card.wFull();
        c.addA11y(card.index, .button, name, "", active, !disabled);
        const it = c.interact(card.index, .{ .focusable = !disabled });
        if (active) {
            _ = card.bg(p.active).border(p.focused);
        } else if (!disabled and (it.hovered or it.focus_visible)) _ = card.bg(p.hover);
        if (preset.svg) |bytes| {
            _ = ui.svg(c, .{ .key = name, .bytes = bytes, .size = 15 });
        } else ui.icon(c, "plus", .{ .size = 14, .color = c.theme.muted });
        ui.text(c, name, .{ .size = 13, .weight = if (active) .semibold else .regular });
        if (!disabled and it.clicked) s.navigate(c, .{ .preset = preset });
    }
}

// Keep gateway prefixes and never treat a hostname like “responses” as a path.
pub fn resolve(buf: *[4096]u8, input: []const u8, protocol: Protocol) ![]const u8 {
    const uri = std.Uri.parse(input) catch return error.InvalidConfig;
    if (uri.host == null or uri.user != null or uri.password != null or uri.query != null or uri.fragment != null) return error.InvalidConfig;
    const url = std.mem.trimEnd(u8, input, "/");
    const parts = std.mem.cut(u8, url, "://") orelse return error.InvalidConfig;
    if (std.mem.findScalar(u8, parts[1], '/') == null) return std.fmt.bufPrint(buf, "{s}/v1{s}", .{ url, protocol.suffix() }) catch error.InvalidConfig;
    for (protocols) |other| {
        if (std.mem.endsWith(u8, url, other.suffix())) {
            if (protocol == other) return url;
            return std.fmt.bufPrint(buf, "{s}{s}", .{ url[0 .. url.len - other.suffix().len], protocol.suffix() }) catch error.InvalidConfig;
        }
    }
    if (std.mem.endsWith(u8, url, "/v1") or std.mem.endsWith(u8, input, "/")) return std.fmt.bufPrint(buf, "{s}{s}", .{ url, protocol.suffix() }) catch error.InvalidConfig;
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
