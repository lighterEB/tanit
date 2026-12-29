//! Explicit model credentials only. No environment or file lookup.
const std = @import("std");
const provider = @import("provider.zig");

pub const max_bytes = 4096;

fn validate(secret: []const u8) !void {
    if (secret.len == 0 or secret.len > max_bytes) return error.InvalidCredential;
    for (secret) |c| if (c < '!' or c > '~') return error.InvalidCredential;
}

pub const Credential = struct {
    account: [64]u8,

    pub fn init(endpoint: []const u8, model: []const u8, protocol: provider.Protocol) !Credential {
        if (@import("builtin").target.os.tag != .macos) return error.KeychainUnsupported;
        const config: provider.Config = .{ .endpoint = endpoint, .protocol = protocol, .key = "" };
        _ = try config.validate();
        if (model.len == 0) return error.InvalidConfig;
        return .{ .account = identity(endpoint, model, protocol) };
    }

    pub fn exists(self: Credential) !bool {
        const query = try Mac.query(&self.account);
        defer Mac.CFRelease(query);
        const status = Mac.SecItemCopyMatching(query, null);
        if (status == Mac.not_found) return false;
        try Mac.check(status);
        return true;
    }

    pub fn delete(self: Credential) !void {
        const query = try Mac.query(&self.account);
        defer Mac.CFRelease(query);
        try Mac.check(Mac.SecItemDelete(query));
    }

    pub fn set(self: Credential, secret: []const u8) !void {
        try validate(secret);
        const query = try Mac.query(&self.account);
        defer Mac.CFRelease(query);
        const data = Mac.CFDataCreateWithBytesNoCopy(null, secret.ptr, @intCast(secret.len), Mac.kCFAllocatorNull) orelse return error.OutOfMemory;
        defer Mac.CFRelease(data);
        const changes = try Mac.dictionary();
        defer Mac.CFRelease(changes);
        Mac.CFDictionarySetValue(changes, Mac.kSecValueData, data);
        const status = Mac.SecItemUpdate(query, changes);
        if (status != Mac.not_found) return Mac.check(status);
        Mac.CFDictionarySetValue(query, Mac.kSecValueData, data);
        try Mac.check(Mac.SecItemAdd(query, null));
    }

    /// The caller must wipe the returned allocation before freeing it.
    pub fn read(self: Credential, a: std.mem.Allocator) ![]u8 {
        const query = try Mac.query(&self.account);
        defer Mac.CFRelease(query);
        Mac.CFDictionarySetValue(query, Mac.kSecReturnData, Mac.kCFBooleanTrue);
        var result: ?Mac.Ref = null;
        try Mac.check(Mac.SecItemCopyMatching(query, &result));
        const data = result orelse return error.KeychainFailure;
        defer Mac.CFRelease(data);
        const len = Mac.CFDataGetLength(data);
        if (len <= 0 or len > max_bytes) return error.InvalidCredential;
        const secret = Mac.CFDataGetBytePtr(data)[0..@intCast(len)];
        try validate(secret);
        return a.dupe(u8, secret);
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

const Mac = struct {
    const Ref = *const anyopaque;
    const Dict = *anyopaque;
    const not_found = -25300;
    extern fn CFRelease(Ref) void;
    extern fn CFStringCreateWithBytes(?Ref, [*]const u8, isize, u32, u8) ?Ref;
    extern fn CFDictionaryCreateMutable(?Ref, isize, Ref, Ref) ?Dict;
    extern fn CFDictionarySetValue(Dict, Ref, Ref) void;
    extern fn CFDataCreateWithBytesNoCopy(?Ref, [*]const u8, isize, Ref) ?Ref;
    extern fn CFDataGetLength(Ref) isize;
    extern fn CFDataGetBytePtr(Ref) [*]const u8;
    extern const kCFTypeDictionaryKeyCallBacks: anyopaque;
    extern const kCFTypeDictionaryValueCallBacks: anyopaque;
    extern const kCFAllocatorNull: Ref;
    extern const kCFBooleanTrue: Ref;
    extern const kSecClass: Ref;
    extern const kSecClassGenericPassword: Ref;
    extern const kSecAttrService: Ref;
    extern const kSecAttrAccount: Ref;
    extern const kSecValueData: Ref;
    extern const kSecReturnData: Ref;
    extern fn SecItemCopyMatching(Ref, ?*?Ref) i32;
    extern fn SecItemUpdate(Ref, Ref) i32;
    extern fn SecItemAdd(Ref, ?*?Ref) i32;
    extern fn SecItemDelete(Ref) i32;

    fn check(status: i32) !void {
        switch (status) {
            0 => {},
            not_found => return error.CredentialNotFound,
            -128, -25293, -25308 => return error.KeychainAccessDenied,
            else => return error.KeychainFailure,
        }
    }

    fn dictionary() !Dict {
        return CFDictionaryCreateMutable(null, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) orelse error.OutOfMemory;
    }

    fn string(bytes: []const u8) !Ref {
        return CFStringCreateWithBytes(null, bytes.ptr, @intCast(bytes.len), 0x08000100, 0) orelse error.OutOfMemory;
    }

    fn query(account: []const u8) !Dict {
        const service = try string("Tanit.model.v1");
        defer CFRelease(service);
        const name = try string(account);
        defer CFRelease(name);
        const dict = try dictionary();
        CFDictionarySetValue(dict, kSecClass, kSecClassGenericPassword);
        CFDictionarySetValue(dict, kSecAttrService, service);
        CFDictionarySetValue(dict, kSecAttrAccount, name);
        return dict;
    }
};

test "credential identity binds exact destination, model boundaries and protocol" {
    const key = identity("https://example.com/a", "bc", .chat);
    try std.testing.expect(!std.mem.eql(u8, &key, &identity("https://example.com/ab", "c", .chat)));
    try std.testing.expect(!std.mem.eql(u8, &key, &identity("https://example.com/b", "bc", .chat)));
    try std.testing.expect(!std.mem.eql(u8, &key, &identity("https://example.com/a", "bd", .chat)));
    try std.testing.expect(!std.mem.eql(u8, &key, &identity("https://example.com/a", "bc", .responses)));
}

test "credential rejects empty, unsafe and oversized header values" {
    const oversized: [max_bytes + 1]u8 = @splat('x');
    try validate(oversized[0..max_bytes]);
    for ([_][]const u8{ "", "a\nb", "a\r", "a\x00", "a b", &oversized }) |bad| {
        try std.testing.expectError(error.InvalidCredential, validate(bad));
    }
}
