const ui = @import("nanoui").ui;
const Settings = @import("settings.zig");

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

pub fn view(c: *ui.Context, s: *Settings) void {
    if (s.catalog.active.endpoint.len != 0 or s.catalog.others.items.len != 0) {
        const saved = ui.div(c).row().wFull().wrapRows(6).gap(6);
        defer saved.end();
        for (0..s.catalog.others.items.len + 1) |i| {
            const p = if (i == 0) s.catalog.active else s.catalog.others.items[i - 1];
            ui.keyInt(c, i);
            const label = c.print("{s}{s} · {s}", .{ if (i == 0) "当前：" else "", p.model, p.endpoint });
            if (ui.button(c, label, .{ .size = 12, .variant = if (s.edited == i) .secondary else .ghost, .disabled = s.probe != null }).clicked) s.selectProfile(i, p);
        }
    }
    const row = ui.div(c).row().itemsCenter().wFull().wrapRows(6).gap(8);
    defer row.end();
    ui.text(c, "添加供应商", .{ .size = 13, .color = c.theme.muted });
    for (presets) |preset| {
        const item = ui.div(c).row().itemsCenter().gap(3);
        defer item.end();
        if (preset.svg) |bytes| _ = ui.svg(c, .{ .key = preset.name, .bytes = bytes, .size = 18 });
        if (ui.button(c, preset.name, .{ .variant = .ghost, .disabled = s.probe != null }).clicked) {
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
        }
    }
}
