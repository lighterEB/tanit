const std = @import("std");
const i18n = @import("../i18n.zig");
const ui = @import("nanoui").ui;
const controls = @import("controls.zig");
const Palette = @import("theme.zig").Palette;
const Network = @import("../core/network.zig").Settings;
const Settings = @import("settings.zig");
const Form = @This();
const Mode = @FieldType(Network, "mode");

mode: Mode = .direct,
picker: controls.Picker = .{},
host: ui.TextBuffer = .{},
port: ui.TextBuffer = .{},
bypass: ui.TextBuffer = .{},
username: ui.TextBuffer = .{},
password: ui.TextBuffer = .{},
auth: bool = false,

pub fn load(s: *Form, n: Network) void {
    s.picker.open = false;
    s.mode = n.mode;
    s.host.set(n.host);
    var port: [5]u8 = undefined;
    s.port.set(std.fmt.bufPrint(&port, "{d}", .{n.port}) catch unreachable);
    s.bypass.set(n.bypass);
    s.auth = n.username.len != 0;
    s.username.set(n.username);
    s.password.set(n.password);
}

pub fn deinit(s: *Form) void {
    s.host.deinit();
    s.port.deinit();
    s.bypass.deinit();
    s.username.deinit();
    s.password.deinit();
}

pub fn value(s: *Form) !Network {
    var n: Network = .{ .mode = s.mode };
    if (s.mode != .direct) n.bypass = s.bypass.text();
    if (s.mode == .manual) {
        n.host = std.mem.trim(u8, s.host.text(), " \t");
        n.port = std.fmt.parseInt(u16, s.port.text(), 10) catch return error.InvalidProxyPort;
        if (s.auth) {
            n.username = s.username.text();
            n.password = s.password.text();
            if (n.username.len == 0 or n.password.len == 0) return error.InvalidProxyCredentials;
        }
    }
    try n.validate();
    return n;
}

pub fn changed(s: *Form, n: Network) bool {
    if (s.mode != n.mode or !std.mem.eql(u8, s.bypass.text(), n.bypass)) return true;
    var port: [5]u8 = undefined;
    return !std.mem.eql(u8, s.host.text(), n.host) or !std.mem.eql(u8, s.port.text(), std.fmt.bufPrint(&port, "{d}", .{n.port}) catch unreachable) or s.auth != (n.username.len != 0) or !std.mem.eql(u8, s.username.text(), n.username) or !std.mem.eql(u8, s.password.text(), n.password);
}

fn label(m: Mode) []const u8 {
    return switch (m) {
        .direct => i18n.tr(.v6_net_direct),
        .manual => i18n.tr(.v6_net_manual),
        .system => i18n.tr(.v6_net_system),
    };
}
fn field(c: *ui.Context, buffer: *ui.TextBuffer, title: []const u8, hint: []const u8, secret: bool, width: f32) bool {
    const box = ui.div(c).column().w(width);
    defer box.end();
    return ui.textField(c, buffer, .{ .width = .fill, .mono = true, .size = 12.5, .password = secret, .label = title, .placeholder = hint, .select_all_on_focus = true }).changed;
}
pub fn draw(s: *Form, c: *ui.Context, p: Palette, applied: Network) bool {
    var edited = false;
    const active = Settings.section(c, .v6_sec_active_route);
    const summary = Settings.card(c).py(0);
    Settings.infoRow(c, label(applied.mode), if (applied.mode == .manual) c.print("{s}:{d}", .{ applied.host, applied.port }) else i18n.tr(.v6_net_desc), .{ .text = i18n.tr(.v6_applied), .bg = p.success_bg, .fg = c.theme.success });
    summary.end();
    active.end();
    const config = Settings.section(c, .v6_sec_route_config);
    defer config.end();
    const group = Settings.card(c).py(0).gap(0);
    defer group.end();
    const mode_row = ui.div(c).row().wFull().itemsCenter().justifyBetween().py(11);
    const caption = ui.div(c).row().control().itemsCenter().grow().h(32);
    ui.text(c, i18n.tr(.v6_lbl_proxy_mode), .{ .size = 13, .weight = .medium });
    if (caption.clicked()) {
        s.picker.open = true;
        s.picker.cursor = std.mem.findScalar(Mode, std.meta.tags(Mode), s.mode).?;
        c.changed = true;
    }
    caption.end();
    const width = @max(128, ui.measureText(c, label(.manual), .{ .size = 12.5 }, null).w + 40, ui.measureText(c, label(.system), .{ .size = 12.5 }, null).w + 40);
    if (Settings.select(c, p, &s.picker, s.mode, "proxy-mode", .v6_lbl_proxy_mode, width, label)) |m| {
        edited = m != s.mode;
        s.mode = m;
    }
    mode_row.end();
    if (s.mode == .manual) {
        controls.divider(c, p);
        const address = Settings.rowInfo(c, i18n.tr(.v6_lbl_proxy_addr), "").py(11);
        const host = field(c, &s.host, i18n.tr(.proxy_host), "127.0.0.1", false, 140);
        const port = field(c, &s.port, i18n.tr(.port), "1–65535", false, 72);
        address.end();
        controls.divider(c, p);
        const toggled = controls.toggleRow(c, p, i18n.tr(.proxy_auth), i18n.tr(.proxy_trust), &s.auth, false);
        if (host or port or toggled) {
            s.password.clear();
            edited = true;
        }
        if (s.auth) {
            controls.divider(c, p);
            const user = Settings.rowInfo(c, i18n.tr(.username), "").py(11);
            if (field(c, &s.username, i18n.tr(.username), i18n.tr(.proxy_username), false, 180)) {
                s.password.clear();
                edited = true;
            }
            user.end();
            controls.divider(c, p);
            const pass = Settings.rowInfo(c, i18n.tr(.password), "").py(11);
            if (field(c, &s.password, i18n.tr(.password), i18n.tr(.proxy_password), true, 180)) edited = true;
            pass.end();
        }
    } else if (s.mode == .system) controls.banner(c, p, i18n.tr(.static_proxy), .neutral);
    if (s.mode != .direct) {
        controls.divider(c, p);
        const bypass = Settings.rowInfo(c, i18n.tr(.bypass), i18n.tr(.v6_desc_proxy_bypass));
        defer bypass.end();
        if (field(c, &s.bypass, i18n.tr(.bypass), "localhost, 127.0.0.1", false, 190)) edited = true;
    }
    return edited;
}

pub fn failure(err: anyerror) ?i18n.Key {
    return switch (err) {
        error.InvalidProxyHost => i18n.Key.invalid_proxy_host,
        error.InvalidProxyPort => i18n.Key.invalid_proxy_port,
        error.InvalidProxyBypass => i18n.Key.invalid_bypass,
        error.InvalidProxyCredentials, error.ProxyAuthenticationFailed => i18n.Key.invalid_proxy_credentials,
        error.SystemProxyUnavailable, error.UnsupportedSystemProxy => i18n.Key.no_system_proxy,
        error.ProxyTimeout => i18n.Key.proxy_timeout,
        error.ProxyTunnelRejected, error.ProxyConnectionFailed => i18n.Key.proxy_failed,
        else => null,
    };
}
