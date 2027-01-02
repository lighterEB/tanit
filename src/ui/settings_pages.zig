const std = @import("std");
const ui = @import("nanoui").ui;
const Settings = @import("settings.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const i18n = @import("../i18n.zig");
const tr = i18n.tr;
const mac = @import("builtin").os.tag == .macos;

fn badge(c: *ui.Context, p: Palette, value: []const u8) void {
    controls.badge(c, value, p.inset, c.theme.muted, c.theme.border);
}
fn group(c: *ui.Context) ui.Div {
    return Settings.card(c).py(0).gap(0);
}
fn preference(c: *ui.Context, title: i18n.Key, desc: i18n.Key) ui.Div {
    return Settings.rowInfo(c, tr(title), tr(desc));
}
fn miniature(c: *ui.Context, dark: bool) void {
    const ink: ui.Color = if (dark) .hex(0xc6cdd8) else .hex(0x46566a);
    const pane = ui.div(c).row().grow().hFull().bg(if (dark) .hex(0x16191f) else .white);
    defer pane.end();
    ui.div(c).w(10).hFull().bg(ink.alpha(0.15)).end();
    const body = ui.div(c).column().grow().gap(3).p(4);
    defer body.end();
    ui.div(c).wFull().h(3).roundedFull().bg(ink).end();
    ui.div(c).wFull().h(2).roundedFull().bg(ink.alpha(0.35)).end();
    ui.div(c).w(8).h(2).roundedFull().bg(ink.alpha(0.35)).end();
    ui.div(c).grow().end();
    ui.div(c).wFull().h(6).roundedFull().border(ink.alpha(0.4)).end();
}

fn general(s: *Settings, c: *ui.Context, p: Palette, app: anytype) void {
    const lang = Settings.section(c, .v6_sec_lang);
    const language = group(c);
    const lang_row = preference(c, .v6_lbl_lang, .v6_desc_lang);
    if (Settings.select(c, p, &s.language_picker, app.language, "ui-language", .v6_lbl_lang, 116, Settings.languageLabel)) |v| {
        app.language = v;
        c.changed = true;
    }
    lang_row.end();
    language.end();
    lang.end();
    const appearance = Settings.section(c, .v6_sec_appearance);
    const reading = group(c);
    const theme = preference(c, .v6_lbl_theme, .v6_desc_theme);
    const colors = ui.div(c).row().itemsCenter().gap(8);
    for ([_]?bool{ null, false, true }, [_]i18n.Key{ .system, .light, .dark }, 0..) |mode, key, i| {
        ui.keyInt(c, i);
        const selected = app.appearance == mode;
        const label = tr(key);
        const tile = ui.div(c).column().control().itemsCenter().gap(4);
        defer tile.end();
        const hit = c.interact(tile.index, .{ .focusable = true });
        c.addA11y(tile.index, .button, label, "", selected, true);
        if (hit.clicked) {
            app.appearance = mode;
            c.changed = true;
        }
        const preview = ui.div(c).size(66, 48).center().rounded(9).bg(if (mode == true) .hex(0x252830) else .hex(0xf2f3f5)).border(if (hit.focus_visible) p.ring else if (selected) c.theme.text else if (hit.hovered) c.theme.muted else p.outline).borderW(if (selected or hit.focus_visible) 2 else 1);
        const sample = ui.div(c).row().size(54, 36).rounded(5).clip();
        if (mode) |dark| miniature(c, dark) else {
            miniature(c, false);
            miniature(c, true);
        }
        sample.end();
        preview.end();
        ui.text(c, label, .{ .size = 11, .weight = if (selected) .semibold else .regular, .color = if (selected) c.theme.text else c.theme.muted });
    }
    colors.end();
    theme.end();
    controls.divider(c, p);
    const size = preference(c, .v6_lbl_font_size, .v6_desc_font_size);
    const sizes = controls.segmentTrack(c, p);
    for ([_]u8{ 14, 15, 17 }, [_]i18n.Key{ .small, .normal, .large }) |v, key| {
        if (controls.segmentItemCompact(c, p, tr(key), app.reading_size == v, false, 9, 12)) app.reading_size = v;
    }
    sizes.end();
    size.end();
    controls.divider(c, p);
    _ = controls.toggleRow(c, p, tr(.v6_lbl_follow), tr(.v6_desc_follow), &s.follow, false);
    reading.end();
    appearance.end();
    const input = Settings.section(c, .v6_sec_input);
    const gestures = group(c);
    const send = preference(c, .v6_lbl_send_key, .v6_desc_send_key);
    const keys = controls.segmentTrack(c, p);
    if (controls.segmentItemCompact(c, p, "Enter", !app.send_modified, false, 9, 12)) app.send_modified = false;
    if (controls.segmentItemCompact(c, p, if (mac) "⌘ + Enter" else "Ctrl + Enter", app.send_modified, false, 9, 12)) app.send_modified = true;
    keys.end();
    send.end();
    controls.divider(c, p);
    const line = preference(c, .v6_lbl_newline_key, .v6_desc_newline_key);
    badge(c, p, if (app.send_modified) "Enter" else "Shift + Enter");
    line.end();
    gestures.end();
    input.end();
}

pub fn draw(s: *Settings, c: *ui.Context, p: Palette, app: anytype) void {
    switch (s.page) {
        .appearance => general(s, c, p, app),
        .shortcuts => {
            const box = group(c);
            defer box.end();
            const keys = [_][]const u8{ if (mac) "⌘N" else "Ctrl + N", if (mac) "⌘," else "Ctrl + ,", "Esc", if (app.send_modified) (if (mac) "⌘ + Enter" else "Ctrl + Enter") else "Enter", if (app.send_modified) "Enter" else "Shift + Enter", "+  /  @" };
            for ([_]i18n.Key{ .v6_sc_new_chat, .v6_sc_settings, .v6_sc_esc, .v6_sc_send, .v6_sc_newline, .v6_sc_plus }, keys, 0..) |title, value, i| {
                if (i > 0) controls.divider(c, p);
                const row = Settings.rowInfo(c, tr(title), "");
                badge(c, p, value);
                row.end();
            }
        },
        .about => {
            const box = group(c);
            defer box.end();
            const hero = ui.div(c).row().wFull().itemsCenter().gap(14).py(11);
            controls.logo(c, 56);
            const meta = ui.div(c).column().grow().gap(2);
            ui.text(c, tr(.v6_about_name), .{ .size = 16, .weight = .medium });
            ui.text(c, tr(.v6_about_desc), .{ .size = 11.5, .color = c.theme.muted, .wrap = true });
            meta.end();
            badge(c, p, "0.1.0-dev");
            hero.end();
            controls.divider(c, p);
            Settings.infoRow(c, tr(.v6_lbl_licenses), tr(.v6_desc_licenses), null);
        },
        else => unreachable,
    }
}

pub fn permissions(c: *ui.Context, p: Palette, app: anytype) void {
    const grants = &app.threads.items[app.active].runtime.permissions;
    const sec = Settings.section(c, .grants);
    defer sec.end();
    const list = group(c);
    defer list.end();
    if (grants.entries.items.len == 0) Settings.infoRow(c, tr(.no_grants), "", null);
    for (grants.entries.items, 0..) |g, i| {
        if (i != 0) controls.divider(c, p);
        ui.keyInt(c, g.id);
        const row = Settings.rowInfo(c, c.print("{s}", .{g.value}), if (g.scope == .task) tr(.task_scope) else tr(.session_scope));
        defer row.end();
        if (ui.button(c, tr(.revoke), .{ .variant = .secondary, .size = 12 }).clicked) {
            grants.revoke(g.id) catch unreachable;
            c.changed = true;
            break;
        }
    }
}

pub fn extensions(s: *Settings, c: *ui.Context, p: Palette, app: anytype) void {
    const thread = app.threads.items[app.active];
    const controller = &thread.runtime;
    const panel = &s.extensions;
    panel.update(c, thread.id);
    if (s.loaded != s.page and !panel.busy()) {
        panel.owner = thread.id;
        panel.selectTab(c, switch (s.page) {
            .agents => .roles,
            .skills => .skills,
            .mcp => .mcp,
            else => unreachable,
        }, &thread.chat, controller);
        s.loaded = s.page;
    }
    if (s.loaded != s.page) {
        c.frameIn(0.05);
        return controls.hint(c, tr(.loading));
    }
    panel.review_draft = &thread.draft;
    panel.view(c, p, &thread.chat, controller, app.composer.model.text(), app.environ);
}
