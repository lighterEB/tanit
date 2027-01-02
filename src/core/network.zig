const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Host = Io.net.HostName;
const Tls = std.crypto.tls.Client;
const Head = std.http.Client.Response.Head;
const Protocol = @import("provider.zig").Protocol;
const Proxy = @import("network/proxy.zig").Proxy;
pub const Settings = @import("network/proxy.zig").Settings;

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

    pub fn send(
        a: Allocator,
        io: Io,
        settings: Settings,
        uri: std.Uri,
        protocol: Protocol,
        key: []const u8,
        body: ?[]const u8,
    ) !*Request {
        return sendOnce(a, io, settings, uri, .{ .provider = protocol }, key, body);
    }

    pub const Kind = union(enum) {
        web,
        search,
        gemini,
        provider: Protocol,
        mcp: struct { version: ?[]const u8, session: ?[]const u8 },
    };

    pub fn sendOnce(
        a: Allocator,
        io: Io,
        settings: Settings,
        uri: std.Uri,
        kind: Kind,
        key: []const u8,
        body: ?[]const u8,
    ) !*Request {
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        var buf: [Host.max_len]u8 = undefined;
        const host = try Host.fromUri(uri, &buf);
        const secure = std.mem.eql(u8, uri.scheme, "https");
        const port = uri.port orelse @as(u16, if (secure) 443 else 80);
        const proxy = try settings.route(arena.allocator(), host, uri.scheme, port);
        if (proxy == null) return transmit(a, io, settings, uri, kind, key, body, host, port, secure, null, null);
        var done: Io.Event = .unset;
        var task = try io.concurrent(transmit, .{
            a, io, settings, uri, kind, key, body, host, port, secure, proxy, &done,
        });
        done.waitTimeout(io, timeout) catch |err| {
            if (task.cancel(io)) |req| req.destroy() else |_| {}
            return if (err == error.Canceled) error.Canceled else error.ProxyTimeout;
        };
        return task.await(io);
    }

    fn transmit(
        a: Allocator,
        io: Io,
        settings: Settings,
        uri: std.Uri,
        kind: Kind,
        key: []const u8,
        body: ?[]const u8,
        host: Host,
        port: u16,
        secure: bool,
        proxy: ?Proxy,
        done: ?*Io.Event,
    ) !*Request {
        defer if (done) |event| event.set(io);
        // Search destinations come from the application or user settings. Keep their
        // names for the selected resolver. Pin model-supplied page URLs to public IPs.
        const address = if (kind == .web) try pageAddress(io, host, proxy == null) else null;
        const peer = proxy orelse Proxy{ .host = host, .port = port };
        try io.checkCancel();
        const self = try a.create(Request);
        self.allocator = a;
        self.io = io;
        self.forward = !secure and proxy != null;
        self.stream = (if (proxy == null and address != null)
            address.?.connect(io, .{ .mode = .stream })
        else
            peer.host.connect(io, peer.port, .{ .mode = .stream })) catch |err| {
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
            if (proxy != null) {
                var buf: [Host.max_len + 8]u8 = undefined;
                const authority = if (address) |ip| try std.fmt.bufPrint(&buf, "{f}", .{ip}) else try std.fmt.bufPrint(&buf, "{s}:{d}", .{ host.bytes, port });
                try self.tunnel(settings, authority);
            }
            try self.startTls(host, kind == .mcp);
            writer = &self.tls.writer;
            self.http = httpReader(&self.tls.reader);
        }
        try io.checkCancel();
        try writer.writeAll(if (body != null) "POST " else if (kind == .mcp) "DELETE " else "GET ");
        try uri.writeToStream(writer, .{ .scheme = self.forward, .authority = self.forward, .path = true, .query = kind == .web or kind == .search or kind == .gemini });
        try writer.writeAll(" HTTP/1.1\r\nHost: ");
        try uri.writeToStream(writer, .{ .authority = true });
        try writer.writeAll("\r\nConnection: close\r\nAccept-Encoding: identity\r\n");
        if (kind == .web or kind == .search) try writer.writeAll("User-Agent: Tanit/1.0\r\n");
        if (self.forward) try self.proxyAuth(settings);
        if (kind == .mcp) {
            if (kind.mcp.version) |v| try writer.print("MCP-Protocol-Version: {s}\r\n", .{v});
            if (kind.mcp.session) |id| try writer.print("Mcp-Session-Id: {s}\r\n", .{id});
        }
        if (kind == .gemini or (kind == .provider and kind.provider == .gemini)) {
            if (key.len != 0) try writer.print("x-goog-api-key: {s}\r\n", .{key});
        } else if (kind == .provider and kind.provider == .anthropic) {
            try writer.writeAll("anthropic-version: 2023-06-01\r\n");
            if (key.len != 0) try writer.print("x-api-key: {s}\r\n", .{key});
        } else if (key.len != 0) try writer.print("Authorization: Bearer {s}\r\n", .{key});
        if (body) |payload| {
            try writer.print(
                "Content-Type: application/json\r\nAccept: {s}\r\nContent-Length: {d}\r\n\r\n",
                .{ if (kind == .mcp) "application/json, text/event-stream" else "text/event-stream", payload.len },
            );
            try writer.writeAll(payload);
        } else try writer.writeAll("\r\n");
        if (secure) try writer.flush();
        try self.output.interface.flush();
        return self;
    }

    // Pin the validated address for both TCP and CONNECT. TLS and Host use the original name.
    fn pageAddress(io: Io, host: Host, direct: bool) !Io.net.IpAddress {
        const target = try resolvePage(io, host);
        if (!target.synthetic) return target.ip;
        // The target alone cannot establish that the local resolver synthesizes
        // addresses. Never forward local routing tokens to a CONNECT proxy.
        if (!direct) return error.NoPublicAddress;
        const first = try resolvePage(io, try Host.init("example.com"));
        if (!first.synthetic) return error.NoPublicAddress;
        const second = try resolvePage(io, try Host.init("example.org"));
        if (!second.synthetic or first.ip.eql(&second.ip)) return error.NoPublicAddress;
        return target.ip;
    }

    const PageAddress = struct { ip: Io.net.IpAddress, synthetic: bool = false };

    fn resolvePage(io: Io, host: Host) !PageAddress {
        var storage: [32]Host.LookupResult = undefined;
        var answers: Io.Queue(Host.LookupResult) = .init(&storage);
        var lookup = try io.concurrent(Host.lookup, .{ host, io, &answers, .{ .port = 443 } });
        defer lookup.cancel(io) catch {};
        var v6: ?Io.net.IpAddress = null;
        var synthetic: ?Io.net.IpAddress = null;
        while (answers.getOne(io)) |answer| switch (answer) {
            .canonical_name => continue,
            .address => |address| {
                const ip4 = Io.net.Ip4Address.fromAny(address) orelse {
                    const b = address.ip6.bytes;
                    // Global unicast only, excluding transition, special and documentation ranges.
                    if (b[0] & 0xe0 != 0x20 or (b[0] == 0x20 and b[1] == 0x02) or
                        (b[0] == 0x20 and b[1] == 1 and (b[2] < 2 or (b[2] == 0x0d and b[3] == 0xb8))) or
                        (b[0] == 0x3f and b[1] & 0xf0 == 0xf0)) continue;
                    if (v6 == null) v6 = address;
                    continue;
                };
                const b = ip4.bytes;
                switch (b[0]) {
                    0, 10, 127, 224...255 => continue,
                    100 => if (b[1] >= 64 and b[1] <= 127) continue,
                    169 => if (b[1] == 254) continue,
                    172 => if (b[1] >= 16 and b[1] <= 31) continue,
                    192 => if (b[1] == 168 or b[1] == 0 or (b[1] == 88 and b[2] == 99)) continue,
                    198 => {
                        if (b[1] == 18 or b[1] == 19) {
                            synthetic = .{ .ip4 = ip4 };
                            continue;
                        }
                        if (b[1] == 51 and b[2] == 100) continue;
                    },
                    203 => if (b[1] == 0 and b[2] == 113) continue,
                    else => {},
                }
                return .{ .ip = .{ .ip4 = ip4 } };
            },
        } else |err| switch (err) {
            error.Canceled => return err,
            error.Closed => try lookup.await(io),
        }
        if (v6) |ip| return .{ .ip = ip };
        if (synthetic) |ip| return .{ .ip = ip, .synthetic = true };
        return error.NoPublicAddress;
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

    fn tunnel(self: *Request, settings: Settings, authority: []const u8) !void {
        const w = &self.output.interface;
        try w.print("CONNECT {s} HTTP/1.1\r\nHost: {s}\r\n", .{ authority, authority });
        try self.proxyAuth(settings);
        try w.writeAll("\r\n");
        try w.flush();
        const head = try self.receiveHead();
        if (head.status != .ok) return error.ProxyTunnelRejected;
    }

    fn startTls(self: *Request, host: Host, diagnose: bool) !void {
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
            error.CertificateHostMismatch, error.CertificateExpired, error.TlsCertificateNotVerified => return if (diagnose) err else error.TlsInitializationFailed,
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

test "CONNECT sends only proxy credentials; rejection is final and success starts TLS" {
    const io = std.testing.io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    const settings: Settings = .{
        .mode = .manual,
        .host = "127.0.0.1",
        .port = server.socket.address.getPort(),
        .username = "u",
        .password = "p",
    };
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
            try std.testing.expectEqualStrings(
                "CONNECT example.invalid:443 HTTP/1.1\r\n" ++
                    "Host: example.invalid:443\r\n" ++
                    "Proxy-Authorization: Basic dTpw\r\n\r\n",
                head,
            );
            try w.interface.writeAll(if (ok) "HTTP/1.1 200 OK\r\n\r\n" else "HTTP/1.1 407 Denied\r\n\r\n");
            try w.interface.flush();
            if (ok) try std.testing.expectEqual(0x16, try r.interface.takeByte());
        }
    };
    for ([_]bool{ false, true }) |ok| {
        var fixture = try io.concurrent(Fixture.serve, .{ &server, ok });
        defer fixture.cancel(io) catch {};
        const uri = try std.Uri.parse("https://example.invalid/models");
        const result = Request.send(std.testing.allocator, io, settings, uri, .chat, "origin-only", null);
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
        const line = if (forward) "GET http://localhost:1234/models HTTP/1.1" else "GET /models HTTP/1.1";
        try std.testing.expect(std.mem.startsWith(u8, head, line));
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
            const body = req.reader(try req.receiveHead(), &buf);
            const bytes = try body.allocRemaining(std.testing.allocator, .limited(128));
            defer std.testing.allocator.free(bytes);
            try std.testing.expectEqualStrings("ok", bytes);
        }
    }
}
