//! Per-model CLI credentials are isolated from desktop provider credentials.
const std = @import("std");
const provider = @import("provider.zig");
const storage = @import("../config/storage.zig");
const Allocator = std.mem.Allocator;
pub const max_bytes = 4096;

const provider_service = "Tanit.provider.v1";

fn validate(secret: []const u8) !void {
    if (secret.len == 0 or secret.len > max_bytes) return error.InvalidCredential;
    for (secret) |c| if (c < '!' or c > '~') return error.InvalidCredential;
}

pub const Credential = struct {
    path: []const u8,

    pub fn init(a: Allocator, settings: []const u8, endpoint: []const u8, model: []const u8, protocol: provider.Protocol) !Credential {
        const config: provider.Config = .{ .endpoint = endpoint, .protocol = protocol, .key = "" };
        _ = try config.validate();
        if (model.len == 0) return error.MissingModel;
        const dir = std.fs.path.dirname(settings) orelse return error.NoConfigDirectory;
        if (!std.fs.path.isAbsolute(dir)) return error.NoConfigDirectory;
        const id = identity(endpoint, model, protocol);
        return .{ .path = try std.fs.path.join(a, &.{ dir, "cli-credentials", &id }) };
    }

    pub fn exists(self: Credential, io: std.Io) !bool {
        std.Io.Dir.cwd().access(io, self.path, .{}) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        return true;
    }

    pub fn delete(self: Credential, io: std.Io) !void {
        std.Io.Dir.cwd().deleteFile(io, self.path) catch |err| switch (err) {
            error.FileNotFound => return error.CredentialNotFound,
            else => return err,
        };
    }

    pub fn set(self: Credential, io: std.Io, secret: []const u8) !void {
        try validate(secret);
        try storage.publish(io, self.path, secret, true);
    }

    pub fn read(self: Credential, a: Allocator, io: std.Io) !?[]u8 {
        const key = std.Io.Dir.cwd().readFileAlloc(io, self.path, a, .limited(max_bytes)) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        errdefer {
            std.crypto.secureZero(u8, key);
            a.free(key);
        }
        try validate(key);
        return key;
    }
};

// Length framing preserves exact path/model boundaries without putting URLs in metadata.
fn identity(endpoint: []const u8, model: []const u8, protocol: provider.Protocol) [64]u8 {
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    for ([_][]const u8{ endpoint, model, @tagName(protocol) }) |field| {
        var length: [8]u8 = undefined;
        std.mem.writeInt(u64, &length, field.len, .big);
        hash.update(&length);
        hash.update(field);
    }
    return std.fmt.bytesToHex(hash.finalResult(), .lower);
}

fn identityProvider(endpoint: []const u8, protocol: provider.Protocol) [64]u8 {
    return storage.credentialId(endpoint, protocol);
}

fn encodeTargetUtf16(service: []const u8, account: []const u8, out: *[128:0]u16) ![*:0]const u16 {
    if (service.len + 1 + account.len >= out.len) return error.InvalidConfig;
    var i: usize = 0;
    for (service) |b| {
        out[i] = b;
        i += 1;
    }
    out[i] = ':';
    i += 1;
    for (account) |b| {
        out[i] = b;
        i += 1;
    }
    out[i] = 0;
    return out[0..i :0].ptr;
}

test "credential identity binds exact destination, model boundaries and protocol" {
    const key = identity("https://example.com/a", "bc", .chat);
    try std.testing.expect(!std.mem.eql(u8, &key, &identity("https://example.com/ab", "c", .chat)));
    try std.testing.expect(!std.mem.eql(u8, &key, &identity("https://example.com/b", "bc", .chat)));
    try std.testing.expect(!std.mem.eql(u8, &key, &identity("https://example.com/a", "bd", .chat)));
    try std.testing.expect(!std.mem.eql(u8, &key, &identity("https://example.com/a", "bc", .responses)));
}

test "provider credential identity isolates endpoints, protocols and model keys" {
    const p1 = identityProvider("https://api.example.com/v1/chat/completions", .chat);
    const p2 = identityProvider("https://api.example.com/v1/responses", .responses);
    const p3 = identityProvider("https://other.example.com/v1/chat/completions", .chat);
    const p4 = identityProvider("https://api.example.com/v1/chat/completions", .responses);
    try std.testing.expect(!std.mem.eql(u8, &p1, &p2));
    try std.testing.expect(!std.mem.eql(u8, &p1, &p3));
    try std.testing.expect(!std.mem.eql(u8, &p1, &p4));
    try std.testing.expect(!std.mem.eql(u8, &p1, &identity("https://api.example.com/v1/chat/completions", "", .chat)));
    var buf: [128:0]u16 = undefined;
    const target = try encodeTargetUtf16(provider_service, &p1, &buf);
    try std.testing.expectEqual(@as(u16, 'T'), target[0]);
    try std.testing.expectEqual(@as(u16, ':'), target[provider_service.len]);
    try std.testing.expectEqual(@as(u16, 0), target[provider_service.len + 1 + p1.len]);
}

test "credential rejects empty, unsafe and oversized header values" {
    const oversized: [max_bytes + 1]u8 = @splat('x');
    try validate(oversized[0..max_bytes]);
    for ([_][]const u8{ "", "a\nb", "a\r", "a\x00", "a b", &oversized }) |bad| {
        try std.testing.expectError(error.InvalidCredential, validate(bad));
    }
}
