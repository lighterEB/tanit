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
fn general(s: *Settings, c: *ui.Context, p: Palette, app: anytype) void {
    const lang = Settings.section(c, .v6_sec_lang);
    const language = group(c);
    const lang_row = preference(c, .v6_lbl_lang, .v6_desc_lang);
    if (Settings.select(c, p, &s.language_picker, app.language, "ui-language", .v6_lbl_lang, 90, Settings.languageLabel)) |v| {
        app.language = v;
        c.changed = true;
    }
    lang_row.end();
    language.end();
    lang.end();
    const appearance = Settings.section(c, .v6_sec_appearance);
    const reading = group(c);
    const theme = preference(c, .v6_lbl_theme, .v6_desc_theme);
    const colors = controls.segmentTrack(c, p);
    if (controls.segmentItemCompact(c, p, tr(.light), !c.theme.dark, false, 9, 12)) app.appearance = false;
    if (controls.segmentItemCompact(c, p, tr(.dark), c.theme.dark, false, 9, 12)) app.appearance = true;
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
    if (controls.segmentItemCompact(c, p, "⌘ / Ctrl + Enter", app.send_modified, false, 9, 12)) app.send_modified = true;
    keys.end();
    send.end();
    controls.divider(c, p);
    const line = preference(c, .v6_lbl_newline_key, .v6_desc_newline_key);
    badge(c, p, if (app.send_modified) "Enter" else "Shift + Enter");
    line.end();
    gestures.end();
    input.end();
    if (app.store == null) {
        if (app.storage_warning) |key| controls.banner(c, p, tr(key), .warning);
    } else if (app.store.?.failed) controls.banner(c, p, tr(.session_failed), .danger);
}

pub fn draw(s: *Settings, c: *ui.Context, p: Palette, app: anytype) void {
    switch (s.page) {
        .appearance => general(s, c, p, app),
        .shortcuts => {
            const box = group(c);
            defer box.end();
            const keys = [_][]const u8{ if (mac) "⌘N" else "Ctrl + N", if (mac) "⌘," else "Ctrl + ,", "Esc", if (app.send_modified) "⌘ / Ctrl + Enter" else "Enter", if (app.send_modified) "Enter" else "Shift + Enter", "+  /  @" };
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
        .agents, .skills, .mcp => extensions(s, c, p, app),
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

fn extensions(s: *Settings, c: *ui.Context, p: Palette, app: anytype) void {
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
    if (s.page == .mcp) {
        const bar = ui.div(c).row().wFull().justifyEnd().gap(8);
        defer bar.end();
        if (ui.button(c, tr(.v6_manage), .{ .size = 12, .variant = .secondary, .disabled = app.runtime_panel.busy() }).clicked) {
            app.files.owner = null;
            app.runtime_panel.owner = thread.id;
            app.runtime_panel.selectTab(c, .mcp, &thread.chat, controller);
            app.workspace.activate(thread.id, .workflow);
            s.navigate(c, .exit);
            return;
        }
    }
    if (panel.busy() or s.loaded != s.page) {
        c.frameIn(0.05);
        return controls.banner(c, p, tr(.loading), .neutral);
    }
    if (panel.notice) |key| return controls.banner(c, p, tr(key), .danger);
    const job = panel.job orelse return controls.banner(c, p, tr(.load_failed), .danger);
    if (job.failure != null) return controls.banner(c, p, tr(.load_failed), .danger);
    if (s.page == .agents) Settings.heading(c, .v6_agent_roles);
    const box = group(c);
    defer box.end();
    if (s.notice) |key| controls.banner(c, p, tr(key), .danger);
    switch (job.kind) {
        .roles_list => {
            const idle = !controller.isRunning(&thread.chat) and thread.chat.history.items.len == 0;
            if (controller.role) |role| {
                const row = Settings.rowInfo(c, i18n.fmt(c, .role_name, .{role}), "");
                defer row.end();
                if (ui.button(c, tr(.clear_role), .{ .variant = .ghost, .size = 12, .disabled = !idle }).clicked) controller.setRole(&thread.chat, null) catch {
                    s.notice = .clear_role_failed;
                };
            } else Settings.infoRow(c, tr(.role_none), "", null);
            for (job.names) |name| {
                controls.divider(c, p);
                ui.key(c, name);
                const row = Settings.rowInfo(c, name, "");
                defer row.end();
                if (controller.role != null and std.mem.eql(u8, name, controller.role.?)) badge(c, p, tr(.current)) else if (ui.button(c, tr(.choose), .{ .variant = .secondary, .size = 12, .disabled = !idle }).clicked) controller.setRole(&thread.chat, name) catch {
                    s.notice = .role_select_failed;
                };
            }
        },
        .skills_list => {
            var any = false;
            for (job.catalog.sources) |src| {
                if (!src.skill) continue;
                if (any) controls.divider(c, p);
                any = true;
                ui.key(c, src.path);
                var enabled = !controller.skills.disabled.contains(src.path);
                if (controls.toggleRow(c, p, c.print("{s} · {s}", .{ src.name, @tagName(src.scope) }), src.path, &enabled, false)) controller.skills.setEnabled(src.path, enabled) catch {
                    s.notice = .skill_update_failed;
                };
            }
            if (!any) Settings.infoRow(c, tr(.skills_empty), "", null);
        },
        .mcp_list => {
            if (job.names.len == 0) Settings.infoRow(c, tr(.mcp_empty), "", null);
            for (job.names, 0..) |name, i| {
                if (i > 0) controls.divider(c, p);
                const row = Settings.rowInfo(c, name, "");
                defer row.end();
                if (thread.chat.mcp) |client| if (client.connected() and std.mem.eql(u8, controller.mcp_name orelse "", name)) badge(c, p, tr(.mcp_online));
            }
        },
        else => unreachable,
    }
}
