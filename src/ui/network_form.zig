const std = @import("std");
const ui = @import("nanoui").ui;
const controls = @import("controls.zig");
const Palette = @import("theme.zig").Palette;
const Network = @import("../core/network.zig").Settings;
const Form = @This();
const Mode = @FieldType(Network, "mode");

mode: Mode = .direct,
host: ui.TextBuffer = .{},
port: ui.TextBuffer = .{},
bypass: ui.TextBuffer = .{},
username: ui.TextBuffer = .{},
password: ui.TextBuffer = .{},
auth: bool = false,

pub fn load(s: *Form, n: Network) void {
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

fn field(c: *ui.Context, buffer: *ui.TextBuffer, title: []const u8, hint: []const u8, secret: bool) bool {
    const group = ui.div(c).column().wFull().gap(5);
    defer group.end();
    ui.text(c, title, .{ .size = 13, .weight = .medium });
    return ui.textField(c, buffer, .{ .width = .fill, .password = secret, .label = title, .placeholder = hint, .size = 13, .select_all_on_focus = true }).changed;
}

pub fn draw(s: *Form, c: *ui.Context, p: Palette, applied: Network) bool {
    var edited = false;
    controls.sectionHead(c, p, "连接方式");
    const row = ui.div(c).row().wFull().itemsCenter().wrapRows(2).gap(10).justifyBetween();
    ui.text(c, switch (applied.mode) {
        .direct => "当前：直连",
        .system => "当前：跟随系统",
        .manual => c.print("当前：{s}:{d}", .{ applied.host, applied.port }),
    }, .{ .size = 13, .color = c.theme.muted, .truncate = .middle });
    const seg = controls.segmentTrack(c, p);
    for ([_]Mode{ .direct, .system, .manual }, [_][]const u8{ "直连", "跟随系统", "手动代理" }) |mode, name| {
        if (controls.segmentItem(c, p, name, s.mode == mode, false) and s.mode != mode) {
            s.mode = mode;
            edited = true;
        }
    }
    seg.end();
    row.end();
    if (s.mode == .manual) {
        controls.sectionHead(c, p, "HTTP 代理");
        const host = field(c, &s.host, "代理主机", "proxy.example.com", false);
        const port = field(c, &s.port, "端口", "1–65535", false);
        const toggled = controls.toggleRow(c, p, "代理认证", "仅向可信代理提供凭据。密码只在本次运行有效。", &s.auth, false);
        if (host or port or toggled) {
            s.password.clear();
            edited = true;
        }
        if (s.auth) {
            if (field(c, &s.username, "用户名", "代理用户名", false)) {
                s.password.clear();
                edited = true;
            }
            if (field(c, &s.password, "密码", "代理密码", true)) edited = true;
        }
    } else if (s.mode == .system) controls.banner(c, p, "使用系统静态代理。不支持自动配置脚本或自动发现，无法确定路径时会停止请求。", .neutral);
    if (s.mode != .direct and field(c, &s.bypass, "绕过代理 · 用逗号分隔主机名", "localhost, 127.0.0.1", false)) edited = true;
    return edited;
}

pub fn failure(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.InvalidProxyHost => "请输入有效的代理主机，不含协议或端口。",
        error.InvalidProxyPort => "代理端口必须在 1 到 65535 之间。",
        error.InvalidProxyBypass => "请检查绕过代理的主机名。",
        error.InvalidProxyCredentials, error.ProxyAuthenticationFailed => "请在网络与代理中检查用户名并重新输入代理密码。",
        error.SystemProxyUnavailable, error.UnsupportedSystemProxy => "无法使用系统代理。请在网络与代理中手动配置 HTTP 代理。",
        error.ProxyTimeout => "代理响应超时，未尝试直连。请检查代理或重试。",
        error.ProxyTunnelRejected, error.ProxyConnectionFailed => "代理连接失败，未尝试直连。请检查网络与代理。",
        else => null,
    };
}
