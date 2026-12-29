const std = @import("std");
const Allocator = std.mem.Allocator;
const Host = std.Io.net.HostName;
const separators = ",; \t\r\n";

pub const Proxy = struct { host: Host, port: u16 };

pub const Settings = struct {
    mode: enum { direct, system, manual } = .direct,
    host: []const u8 = "",
    port: u16 = 8080,
    bypass: []const u8 = "",
    username: []const u8 = "",
    password: []const u8 = "",

    pub fn validate(self: Settings) !void {
        if (self.mode == .direct) return;
        var tokens = std.mem.tokenizeAny(u8, self.bypass, separators);
        while (tokens.next()) |token| {
            const name = if (std.mem.startsWith(u8, token, "*."))
                token[2..]
            else if (token[0] == '.')
                token[1..]
            else
                token;
            Host.validate(name) catch return error.InvalidProxyBypass;
        }
        if (self.mode != .manual) return;
        Host.validate(self.host) catch return error.InvalidProxyHost;
        if (self.port == 0) return error.InvalidProxyPort;
        if ((self.username.len == 0) != (self.password.len == 0) or
            std.mem.findAny(u8, self.username, ":\r\n\x00") != null or
            std.mem.findAny(u8, self.password, "\r\n\x00") != null) return error.InvalidProxyCredentials;
    }

    pub fn snapshot(self: Settings, arena: Allocator) !Settings {
        var copy: Settings = .{ .mode = self.mode };
        if (self.mode != .direct) copy.bypass = try arena.dupe(u8, self.bypass);
        if (self.mode == .manual) {
            copy.host = try arena.dupe(u8, self.host);
            copy.port = self.port;
            copy.username = try arena.dupe(u8, self.username);
            copy.password = try arena.dupe(u8, self.password);
        }
        return copy;
    }

    /// Only for the worker-owned copy, before releasing its arena.
    pub fn wipeSnapshot(self: Settings) void {
        std.crypto.secureZero(u8, @constCast(self.password));
    }

    pub fn route(self: Settings, arena: Allocator, host: Host, scheme: []const u8, port: u16) !?Proxy {
        try self.validate();
        if (self.mode == .direct or bypasses(self.bypass, host)) return null;
        const proxy = if (self.mode == .manual) Proxy{
            .host = try .init(self.host),
            .port = self.port,
        } else switch (@import("builtin").target.os.tag) {
            .macos => try Mac.route(arena, host, scheme, port) orelse return null,
            .windows => try Windows.route(arena, host, scheme) orelse return null,
            else => return error.SystemProxyUnavailable,
        };
        if (host.eql(proxy.host) and proxy.port == port) return error.InvalidProxyHost;
        return proxy;
    }
};

fn bypasses(list: []const u8, host: Host) bool {
    var tokens = std.mem.tokenizeAny(u8, list, separators);
    while (tokens.next()) |token| {
        if (std.ascii.eqlIgnoreCase(token, "<local>") and std.mem.findScalar(u8, host.bytes, '.') == null) return true;
        if (std.mem.startsWith(u8, token, "*.")) {
            if (std.ascii.endsWithIgnoreCase(host.bytes, token[1..])) return true;
        } else if (token[0] == '.') {
            if (Host.sameParentDomain(.{ .bytes = token[1..] }, host)) return true;
        } else if (std.ascii.eqlIgnoreCase(token, host.bytes)) return true;
    }
    return false;
}

const Mac = struct {
    const Ref = *const anyopaque;
    extern fn CFNetworkCopySystemProxySettings() ?Ref;
    extern fn CFNetworkCopyProxiesForURL(Ref, Ref) ?Ref;
    extern fn CFURLCreateWithBytes(?Ref, [*]const u8, isize, u32, ?Ref) ?Ref;
    extern fn CFRelease(Ref) void;
    extern fn CFEqual(Ref, Ref) u8;
    extern fn CFArrayGetCount(Ref) isize;
    extern fn CFArrayGetValueAtIndex(Ref, isize) ?Ref;
    extern fn CFDictionaryGetValue(Ref, Ref) ?Ref;
    extern fn CFNumberGetValue(Ref, isize, *i32) u8;
    extern fn CFStringGetCString(Ref, [*]u8, isize, u32) u8;
    extern const kCFNetworkProxiesProxyAutoConfigEnable: Ref;
    extern const kCFNetworkProxiesProxyAutoDiscoveryEnable: Ref;
    extern const kCFProxyTypeKey: Ref;
    extern const kCFProxyTypeNone: Ref;
    extern const kCFProxyTypeHTTP: Ref;
    extern const kCFProxyTypeHTTPS: Ref;
    extern const kCFProxyHostNameKey: Ref;
    extern const kCFProxyPortNumberKey: Ref;

    fn number(value: Ref) !i32 {
        var n: i32 = 0;
        if (CFNumberGetValue(value, 3, &n) == 0) return error.SystemProxyUnavailable;
        return n;
    }

    fn route(arena: Allocator, host: Host, scheme: []const u8, port: u16) !?Proxy {
        const settings = CFNetworkCopySystemProxySettings() orelse return error.SystemProxyUnavailable;
        defer CFRelease(settings);
        for ([_]Ref{ kCFNetworkProxiesProxyAutoConfigEnable, kCFNetworkProxiesProxyAutoDiscoveryEnable }) |key| {
            const flag = CFDictionaryGetValue(settings, key) orelse continue;
            if (try number(flag) != 0) return error.UnsupportedSystemProxy;
        }
        const utf8 = 0x08000100;
        const address = try arena.print("{s}://{s}:{d}/", .{ scheme, host.bytes, port });
        const url = CFURLCreateWithBytes(null, address.ptr, @intCast(address.len), utf8, null) orelse
            return error.SystemProxyUnavailable;
        defer CFRelease(url);
        const list = CFNetworkCopyProxiesForURL(url, settings) orelse return error.SystemProxyUnavailable;
        defer CFRelease(list);
        if (CFArrayGetCount(list) < 1) return error.SystemProxyUnavailable;
        // Respect system exceptions, but never try a second route on failure.
        const first = CFArrayGetValueAtIndex(list, 0) orelse return error.SystemProxyUnavailable;
        const kind = CFDictionaryGetValue(first, kCFProxyTypeKey) orelse return error.SystemProxyUnavailable;
        if (CFEqual(kind, kCFProxyTypeNone) != 0) return null;
        if (CFEqual(kind, kCFProxyTypeHTTP) == 0 and CFEqual(kind, kCFProxyTypeHTTPS) == 0)
            return error.UnsupportedSystemProxy;
        const name = CFDictionaryGetValue(first, kCFProxyHostNameKey) orelse return error.SystemProxyUnavailable;
        const value = CFDictionaryGetValue(first, kCFProxyPortNumberKey) orelse return error.SystemProxyUnavailable;
        const n = try number(value);
        const buf = try arena.alloc(u8, Host.max_len + 1);
        if (CFStringGetCString(name, buf.ptr, @intCast(buf.len), utf8) == 0 or n <= 0 or n > 65535)
            return error.SystemProxyUnavailable;
        return .{ .host = try .init(std.mem.sliceTo(buf, 0)), .port = @intCast(n) };
    }
};

const Windows = struct {
    const Config = extern struct { auto: i32, script: ?[*:0]u16, proxy: ?[*:0]u16, bypass: ?[*:0]u16 };
    extern "winhttp" fn WinHttpGetIEProxyConfigForCurrentUser(*Config) callconv(.winapi) i32;
    extern "kernel32" fn GlobalFree(*anyopaque) callconv(.winapi) ?*anyopaque;

    fn route(arena: Allocator, host: Host, scheme: []const u8) !?Proxy {
        var config = std.mem.zeroes(Config);
        if (WinHttpGetIEProxyConfigForCurrentUser(&config) == 0) return error.SystemProxyUnavailable;
        defer for ([_]?[*:0]u16{ config.script, config.proxy, config.bypass }) |str| {
            if (str) |ptr| _ = GlobalFree(@ptrCast(ptr));
        };
        if (config.auto != 0 or config.script != null) return error.UnsupportedSystemProxy;
        const proxy = config.proxy orelse return null;
        if (config.bypass) |list| {
            if (bypasses(try std.unicode.utf16LeToUtf8Alloc(arena, std.mem.span(list)), host)) return null;
        }
        return try parse(try std.unicode.utf16LeToUtf8Alloc(arena, std.mem.span(proxy)), scheme);
    }

    fn parse(list: []const u8, scheme: []const u8) !Proxy {
        var tokens = std.mem.tokenizeAny(u8, list, "; \t");
        while (tokens.next()) |token| {
            var value = token;
            if (std.mem.findScalar(u8, token, '=')) |eq| {
                if (!std.ascii.eqlIgnoreCase(token[0..eq], scheme)) continue;
                value = token[eq + 1 ..];
            }
            if (std.ascii.startsWithIgnoreCase(value, "http://")) value = value[7..];
            var fields = std.mem.splitScalar(u8, value, ':');
            const host = Host.init(fields.first()) catch return error.UnsupportedSystemProxy;
            const port = if (fields.next()) |text|
                std.fmt.parseInt(u16, text, 10) catch return error.UnsupportedSystemProxy
            else
                80;
            if (port == 0 or fields.next() != null) return error.UnsupportedSystemProxy;
            return .{ .host = host, .port = port };
        }
        return error.UnsupportedSystemProxy;
    }
};

test "static system proxy selection rejects unsupported routes and respects domain boundaries" {
    const proxy = try Windows.parse("http=one.test:8080;https=two.test:8888", "https");
    try std.testing.expectEqualStrings("two.test", proxy.host.bytes);
    try std.testing.expectEqual(8888, proxy.port);
    try std.testing.expectError(error.UnsupportedSystemProxy, Windows.parse("socks=localhost:1080", "https"));
    try std.testing.expectError(error.UnsupportedSystemProxy, Windows.parse("socks5://localhost:1080", "https"));
    try std.testing.expect(bypasses("localhost,*.example.org", try .init("API.Example.org")));
    try std.testing.expect(!bypasses(".example.org", try .init("notexample.org")));
    try std.testing.expect(bypasses("<local>", try .init("intranet")));
}

test "read native static system policy without contacting any server" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const settings: Settings = .{ .mode = .system };
    const host = try Host.init("destination.invalid");
    const result = settings.route(arena.allocator(), host, "https", 443) catch |err| switch (err) {
        error.UnsupportedSystemProxy, error.SystemProxyUnavailable => return error.SkipZigTest,
        else => return err,
    };
    if (result) |proxy| try std.testing.expect(proxy.port != 0);
}
