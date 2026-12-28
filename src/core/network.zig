const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Host = Io.net.HostName;
const Tls = std.crypto.tls.Client;
const Head = std.http.Client.Response.Head;
const separators = ",; \t\r\n";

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
            const name = if (std.mem.startsWith(u8, token, "*.")) token[2..] else if (token[0] == '.') token[1..] else token;
            Host.validate(name) catch return error.InvalidProxyBypass;
        }
        if (self.mode != .manual) return;
        Host.validate(self.host) catch return error.InvalidProxyHost;
        if (self.port == 0) return error.InvalidProxyPort;
        if ((self.username.len == 0) != (self.password.len == 0) or std.mem.findAny(u8, self.username, ":\r\n\x00") != null or std.mem.findAny(u8, self.password, "\r\n\x00") != null) return error.InvalidProxyCredentials;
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

    fn route(self: Settings, arena: Allocator, host: Host, scheme: []const u8, port: u16) !?Proxy {
        try self.validate();
        if (self.mode == .direct or bypasses(self.bypass, host)) return null;
        const proxy = if (self.mode == .manual) Proxy{ .host = try .init(self.host), .port = self.port } else switch (@import("builtin").target.os.tag) {
            .macos => try Mac.route(arena, host, scheme, port) orelse return null,
            .windows => try Windows.route(arena, host, scheme) orelse return null,
            else => return error.SystemProxyUnavailable,
        };
        if (host.eql(proxy.host) and proxy.port == port) return error.InvalidProxyHost;
        return proxy;
    }
};

const Proxy = struct { host: Host, port: u16 };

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
            if (CFDictionaryGetValue(settings, key)) |flag| if (try number(flag) != 0) return error.UnsupportedSystemProxy;
        }
        const utf8 = 0x08000100;
        const address = try arena.print("{s}://{s}:{d}/", .{ scheme, host.bytes, port });
        const url = CFURLCreateWithBytes(null, address.ptr, @intCast(address.len), utf8, null) orelse return error.SystemProxyUnavailable;
        defer CFRelease(url);
        const list = CFNetworkCopyProxiesForURL(url, settings) orelse return error.SystemProxyUnavailable;
        defer CFRelease(list);
        if (CFArrayGetCount(list) < 1) return error.SystemProxyUnavailable;
        // Respect system exceptions, but never try a second route on failure.
        const first = CFArrayGetValueAtIndex(list, 0) orelse return error.SystemProxyUnavailable;
        const kind = CFDictionaryGetValue(first, kCFProxyTypeKey) orelse return error.SystemProxyUnavailable;
        if (CFEqual(kind, kCFProxyTypeNone) != 0) return null;
        if (CFEqual(kind, kCFProxyTypeHTTP) == 0 and CFEqual(kind, kCFProxyTypeHTTPS) == 0) return error.UnsupportedSystemProxy;
        const name = CFDictionaryGetValue(first, kCFProxyHostNameKey) orelse return error.SystemProxyUnavailable;
        const n = try number(CFDictionaryGetValue(first, kCFProxyPortNumberKey) orelse return error.SystemProxyUnavailable);
        const buf = try arena.alloc(u8, Host.max_len + 1);
        if (CFStringGetCString(name, buf.ptr, @intCast(buf.len), utf8) == 0 or n <= 0 or n > 65535) return error.SystemProxyUnavailable;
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
            const port = if (fields.next()) |text| std.fmt.parseInt(u16, text, 10) catch return error.UnsupportedSystemProxy else 80;
            if (port == 0 or fields.next() != null) return error.UnsupportedSystemProxy;
            return .{ .host = host, .port = port };
        }
        return error.UnsupportedSystemProxy;
    }
};

// Zig 0.17.1 Client.connectProxied returns a plain connection for an HTTP
// proxy, and Client.connect may retry as a forward proxy. Instead own exactly
// one stream and negotiate verified origin TLS only after a successful CONNECT.
pub const Request = struct {
    allocator: Allocator,
    io: Io,
    forward: bool,
    stream: Io.net.Stream,
    input: Io.net.Stream.Reader,
    output: Io.net.Stream.Writer,
    http: std.http.Reader,
    tls: Tls,
    read_buf: [Tls.min_buffer_len]u8,
    write_buf: [Tls.min_buffer_len]u8,
    tls_read: [Tls.min_buffer_len + 8192]u8,
    tls_write: [4096]u8,

    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(10) } };

    pub fn destroy(self: *Request) void {
        const a = self.allocator;
        self.stream.close(self.io);
        std.crypto.secureZero(u8, std.mem.asBytes(self));
        a.destroy(self);
    }

    pub fn send(a: Allocator, io: Io, settings: Settings, uri: std.Uri, protocol: @import("provider.zig").Protocol, key: []const u8, body: ?[]const u8) !*Request {
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        var buf: [Host.max_len]u8 = undefined;
        const host = try Host.fromUri(uri, &buf);
        const secure = std.mem.eql(u8, uri.scheme, "https");
        const port = uri.port orelse @as(u16, if (secure) 443 else 80);
        const proxy = try settings.route(arena.allocator(), host, uri.scheme, port);
        if (proxy == null) return transmit(a, io, settings, uri, protocol, key, body, host, port, secure, null, null);
        var done: Io.Event = .unset;
        var task = try io.concurrent(transmit, .{ a, io, settings, uri, protocol, key, body, host, port, secure, proxy, &done });
        done.waitTimeout(io, timeout) catch |err| {
            if (task.cancel(io)) |req| req.destroy() else |_| {}
            return if (err == error.Canceled) error.Canceled else error.ProxyTimeout;
        };
        return task.await(io);
    }

    fn transmit(a: Allocator, io: Io, settings: Settings, uri: std.Uri, protocol: @import("provider.zig").Protocol, key: []const u8, body: ?[]const u8, host: Host, port: u16, secure: bool, proxy: ?Proxy, done: ?*Io.Event) !*Request {
        defer if (done) |event| event.set(io);
        const peer = proxy orelse Proxy{ .host = host, .port = port };
        try io.checkCancel();
        const self = try a.create(Request);
        self.allocator = a;
        self.io = io;
        self.forward = !secure and proxy != null;
        self.stream = peer.host.connect(io, peer.port, .{ .mode = .stream }) catch |err| {
            a.destroy(self);
            if (proxy != null and err != error.Canceled) return error.ProxyConnectionFailed;
            return err;
        };
        errdefer self.destroy();
        self.input = self.stream.reader(io, &self.read_buf);
        self.output = self.stream.writer(io, &self.write_buf);
        var writer = &self.output.interface;
        self.http = httpReader(&self.input.interface);
        if (secure) {
            if (proxy != null) try self.tunnel(settings, host, port);
            try self.startTls(host);
            writer = &self.tls.writer;
            self.http = httpReader(&self.tls.reader);
        }
        try io.checkCancel();
        try writer.writeAll(if (body == null) "GET " else "POST ");
        try uri.writeToStream(writer, .{ .scheme = self.forward, .authority = self.forward, .path = true });
        try writer.writeAll(" HTTP/1.1\r\nHost: ");
        try uri.writeToStream(writer, .{ .authority = true });
        try writer.writeAll("\r\nConnection: close\r\nAccept-Encoding: identity\r\n");
        if (self.forward) try self.proxyAuth(settings);
        if (protocol == .anthropic) {
            try writer.writeAll("anthropic-version: 2023-06-01\r\n");
            if (key.len != 0) try writer.print("x-api-key: {s}\r\n", .{key});
        } else if (key.len != 0) try writer.print("Authorization: Bearer {s}\r\n", .{key});
        if (body) |payload| {
            try writer.print("Content-Type: application/json\r\nAccept: text/event-stream\r\nContent-Length: {d}\r\n\r\n", .{payload.len});
            try writer.writeAll(payload);
        } else try writer.writeAll("\r\n");
        if (secure) try writer.flush();
        try self.output.interface.flush();
        return self;
    }

    fn httpReader(input: *Io.Reader) std.http.Reader {
        return .{ .in = input, .state = .ready, .interface = undefined, .max_head_len = 8192, .side = .response };
    }

    fn proxyAuth(self: *Request, settings: Settings) !void {
        if (settings.mode != .manual or settings.username.len == 0) return;
        const raw = try self.allocator.print("{s}:{s}", .{ settings.username, settings.password });
        defer self.allocator.free(raw);
        defer std.crypto.secureZero(u8, raw);
        const w = &self.output.interface;
        try w.writeAll("Proxy-Authorization: Basic ");
        try w.printBase64(raw);
        try w.writeAll("\r\n");
    }

    fn tunnel(self: *Request, settings: Settings, host: Host, port: u16) !void {
        const w = &self.output.interface;
        try w.print("CONNECT {s}:{d} HTTP/1.1\r\nHost: {s}:{d}\r\n", .{ host.bytes, port, host.bytes, port });
        try self.proxyAuth(settings);
        try w.writeAll("\r\n");
        try w.flush();
        const head = try self.receiveHead();
        if (head.status != .ok) return error.ProxyTunnelRejected;
    }

    fn startTls(self: *Request, host: Host) !void {
        const now = Io.Clock.real.now(self.io);
        var roots: std.crypto.Certificate.Bundle = .empty;
        defer roots.deinit(self.allocator);
        try roots.rescan(self.allocator, self.io, now);
        var lock: Io.RwLock = .init;
        var entropy: [Tls.Options.entropy_len]u8 = undefined;
        self.io.random(&entropy);
        defer std.crypto.secureZero(u8, &entropy);
        self.tls = Tls.init(&self.input.interface, &self.output.interface, .{
            .host = .{ .explicit = host.bytes },
            .ca = .{ .bundle = .{ .gpa = self.allocator, .io = self.io, .lock = &lock, .bundle = &roots } },
            .entropy = &entropy,
            .realtime_now = now,
            .read_buffer = &self.tls_read,
            .write_buffer = &self.tls_write,
            .ssl_key_log = null,
        }) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => return error.TlsInitializationFailed,
        };
    }

    pub fn receiveHead(self: *Request) !Head {
        // After CONNECT the response is from the model, not the proxy. Do not
        // impose the forward proxy deadline on encrypted model generation.
        if (!self.forward) return self.readHead(null);
        var done: Io.Event = .unset;
        var task = try self.io.concurrent(readHead, .{ self, &done });
        done.waitTimeout(self.io, timeout) catch |err| {
            _ = task.cancel(self.io) catch {};
            return if (err == error.Canceled) error.Canceled else error.ProxyTimeout;
        };
        return task.await(self.io);
    }

    fn readHead(self: *Request, done: ?*Io.Event) !Head {
        defer if (done) |event| event.set(self.io);
        const head = try Head.parse(try self.http.receiveHead());
        if (head.status == .proxy_auth_required) return error.ProxyAuthenticationFailed;
        return head;
    }

    pub fn reader(self: *Request, head: Head, buffer: []u8) *Io.Reader {
        return self.http.bodyReader(buffer, head.transfer_encoding, head.content_length);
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
    const result = settings.route(arena.allocator(), try .init("destination.invalid"), "https", 443) catch |err| switch (err) {
        error.UnsupportedSystemProxy, error.SystemProxyUnavailable => return error.SkipZigTest,
        else => return err,
    };
    if (result) |proxy| try std.testing.expect(proxy.port != 0);
}

test "CONNECT sends only proxy credentials; rejection is final and success starts TLS" {
    const io = std.testing.io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    const settings: Settings = .{ .mode = .manual, .host = "127.0.0.1", .port = server.socket.address.getPort(), .username = "u", .password = "p" };
    const Fixture = struct {
        fn serve(listener: *Io.net.Server, ok: bool) !void {
            const stream = try listener.accept(std.testing.io);
            defer stream.close(std.testing.io);
            var in: [8192]u8 = undefined;
            var out: [128]u8 = undefined;
            var r = stream.reader(std.testing.io, &in);
            var w = stream.writer(std.testing.io, &out);
            var http = Request.httpReader(&r.interface);
            const head = try http.receiveHead();
            try std.testing.expectEqualStrings("CONNECT example.invalid:443 HTTP/1.1\r\nHost: example.invalid:443\r\nProxy-Authorization: Basic dTpw\r\n\r\n", head);
            try w.interface.writeAll(if (ok) "HTTP/1.1 200 OK\r\n\r\n" else "HTTP/1.1 407 Denied\r\n\r\n");
            try w.interface.flush();
            if (ok) try std.testing.expectEqual(0x16, try r.interface.takeByte());
        }
    };
    for ([_]bool{ false, true }) |ok| {
        var fixture = try io.concurrent(Fixture.serve, .{ &server, ok });
        defer fixture.cancel(io) catch {};
        const result = Request.send(std.testing.allocator, io, settings, try std.Uri.parse("https://example.invalid/models"), .chat, "origin-only", null);
        if (result) |req| req.destroy() else |_| {}
        try std.testing.expectError(if (ok) error.TlsInitializationFailed else error.ProxyAuthenticationFailed, result);
        try fixture.await(io);
    }
}

test "forward HTTP uses absolute form; bypass and direct omit proxy credentials" {
    const io = std.testing.io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    const port = server.socket.address.getPort();
    const manual: Settings = .{ .mode = .manual, .host = "127.0.0.1", .port = port, .username = "u", .password = "p" };
    var bypass = manual;
    bypass.bypass = "127.0.0.1";
    var missing = manual;
    missing.password = "";
    try std.testing.expectError(error.InvalidProxyCredentials, missing.validate());
    var url: [100]u8 = undefined;
    const direct = try std.Uri.parse(try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/models", .{port}));
    for ([_]Settings{ .{}, bypass, manual }, 0..) |settings, i| {
        const forward = i == 2;
        const uri = if (forward) try std.Uri.parse("http://localhost:1234/models") else direct;
        const req = try Request.send(std.testing.allocator, io, settings, uri, .chat, "origin", null);
        defer req.destroy();
        const stream = try server.accept(io);
        defer stream.close(io);
        var in: [8192]u8 = undefined;
        var r = stream.reader(io, &in);
        var http = Request.httpReader(&r.interface);
        const head = try http.receiveHead();
        try std.testing.expect(std.mem.startsWith(u8, head, if (forward) "GET http://localhost:1234/models HTTP/1.1" else "GET /models HTTP/1.1"));
        try std.testing.expectEqual(forward, std.mem.find(u8, head, "Proxy-Authorization: Basic dTpw\r\n") != null);
        try std.testing.expect(std.mem.find(u8, head, "Authorization: Bearer origin\r\n") != null);
        if (forward) {
            var task = try io.concurrent(Request.receiveHead, .{req});
            try std.testing.expectError(error.Canceled, task.cancel(io));
        } else {
            var out: [128]u8 = undefined;
            var w = stream.writer(io, &out);
            try w.interface.writeAll("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\n\r\n");
            try w.interface.flush();
            var buf: [128]u8 = undefined;
            const bytes = try req.reader(try req.receiveHead(), &buf).allocRemaining(std.testing.allocator, .limited(128));
            defer std.testing.allocator.free(bytes);
            try std.testing.expectEqualStrings("ok", bytes);
        }
    }
}
