//! Explicit model and provider credentials stored in the OS keychain.
//! Never falls back to plaintext files or environment variables.
const std = @import("std");
const provider = @import("provider.zig");
const builtin = @import("builtin");

pub const max_bytes = 4096;
const model_service = "Tanit.model.v1";
const provider_service = "Tanit.provider.v1";

fn validate(secret: []const u8) !void {
    if (secret.len == 0 or secret.len > max_bytes) return error.InvalidCredential;
    for (secret) |c| if (c < '!' or c > '~') return error.InvalidCredential;
}

pub const Credential = struct {
    service: []const u8 = model_service,
    account: [64]u8,

    pub fn isSupported() bool {
        return builtin.target.os.tag == .macos or builtin.target.os.tag == .windows;
    }

    pub fn init(endpoint: []const u8, model: []const u8, protocol: provider.Protocol) !Credential {
        if (builtin.target.os.tag != .macos) return error.KeychainUnsupported;
        const config: provider.Config = .{ .endpoint = endpoint, .protocol = protocol, .key = "" };
        _ = try config.validate();
        if (model.len == 0) return error.InvalidConfig;
        return .{ .service = model_service, .account = identity(endpoint, model, protocol) };
    }

    pub fn initProvider(endpoint: []const u8, protocol: provider.Protocol) !Credential {
        if (!isSupported()) return error.KeychainUnsupported;
        const config: provider.Config = .{ .endpoint = endpoint, .protocol = protocol, .key = "" };
        _ = try config.validate();
        return .{ .service = provider_service, .account = identityProvider(endpoint, protocol) };
    }

    pub fn exists(self: Credential) !bool {
        return switch (builtin.target.os.tag) {
            .macos => Mac.exists(self.service, &self.account),
            .windows => Win.exists(self.service, &self.account),
            else => error.KeychainUnsupported,
        };
    }

    pub fn delete(self: Credential) !void {
        return switch (builtin.target.os.tag) {
            .macos => Mac.delete(self.service, &self.account),
            .windows => Win.delete(self.service, &self.account),
            else => error.KeychainUnsupported,
        };
    }

    pub fn set(self: Credential, secret: []const u8) !void {
        try validate(secret);
        return switch (builtin.target.os.tag) {
            .macos => Mac.set(self.service, &self.account, secret),
            .windows => Win.set(self.service, &self.account, secret),
            else => error.KeychainUnsupported,
        };
    }

    /// The caller must wipe the returned allocation before freeing it.
    pub fn read(self: Credential, a: std.mem.Allocator) ![]u8 {
        return switch (builtin.target.os.tag) {
            .macos => Mac.read(a, self.service, &self.account),
            .windows => Win.read(a, self.service, &self.account),
            else => error.KeychainUnsupported,
        };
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
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    for ([_][]const u8{ endpoint, @tagName(protocol) }) |field| {
        var length: [8]u8 = undefined;
        std.mem.writeInt(u64, &length, field.len, .big);
        hash.update(&length);
        hash.update(field);
    }
    return std.fmt.bytesToHex(hash.finalResult(), .lower);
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

    fn exists(service: []const u8, account: []const u8) !bool {
        const q = try query(service, account);
        defer CFRelease(q);
        const status = SecItemCopyMatching(q, null);
        if (status == not_found) return false;
        try check(status);
        return true;
    }

    fn delete(service: []const u8, account: []const u8) !void {
        const q = try query(service, account);
        defer CFRelease(q);
        try check(SecItemDelete(q));
    }

    fn set(service: []const u8, account: []const u8, secret: []const u8) !void {
        const q = try query(service, account);
        defer CFRelease(q);
        const data = CFDataCreateWithBytesNoCopy(null, secret.ptr, @intCast(secret.len), kCFAllocatorNull) orelse return error.OutOfMemory;
        defer CFRelease(data);
        const changes = try dictionary();
        defer CFRelease(changes);
        CFDictionarySetValue(changes, kSecValueData, data);
        const status = SecItemUpdate(q, changes);
        if (status != not_found) return check(status);
        CFDictionarySetValue(q, kSecValueData, data);
        try check(SecItemAdd(q, null));
    }

    fn read(a: std.mem.Allocator, service: []const u8, account: []const u8) ![]u8 {
        const q = try query(service, account);
        defer CFRelease(q);
        CFDictionarySetValue(q, kSecReturnData, kCFBooleanTrue);
        var result: ?Ref = null;
        try check(SecItemCopyMatching(q, &result));
        const data = result orelse return error.KeychainFailure;
        defer CFRelease(data);
        const len = CFDataGetLength(data);
        if (len <= 0 or len > max_bytes) return error.InvalidCredential;
        const secret = CFDataGetBytePtr(data)[0..@intCast(len)];
        try validate(secret);
        return a.dupe(u8, secret);
    }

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

    fn query(service: []const u8, account: []const u8) !Dict {
        const svc = try string(service);
        defer CFRelease(svc);
        const name = try string(account);
        defer CFRelease(name);
        const dict = try dictionary();
        CFDictionarySetValue(dict, kSecClass, kSecClassGenericPassword);
        CFDictionarySetValue(dict, kSecAttrService, svc);
        CFDictionarySetValue(dict, kSecAttrAccount, name);
        return dict;
    }
};

const Win = struct {
    const CRED_TYPE_GENERIC: u32 = 1;
    const CRED_PERSIST_LOCAL_MACHINE: u32 = 2;
    const ERROR_NOT_FOUND: u32 = 1168;
    const ERROR_ACCESS_DENIED: u32 = 5;

    const FILETIME = extern struct {
        dwLowDateTime: u32 = 0,
        dwHighDateTime: u32 = 0,
    };

    const CREDENTIALW = extern struct {
        Flags: u32 = 0,
        Type: u32,
        TargetName: [*:0]const u16,
        Comment: ?[*:0]const u16 = null,
        LastWritten: FILETIME = .{},
        CredentialBlobSize: u32,
        CredentialBlob: ?[*]const u8,
        Persist: u32,
        AttributeCount: u32 = 0,
        Attributes: ?*anyopaque = null,
        TargetAlias: ?[*:0]const u16 = null,
        UserName: ?[*:0]const u16 = null,
    };

    extern "advapi32" fn CredReadW(TargetName: [*:0]const u16, Type: u32, Flags: u32, Credential: *?*CREDENTIALW) callconv(.winapi) i32;
    extern "advapi32" fn CredWriteW(Credential: *const CREDENTIALW, Flags: u32) callconv(.winapi) i32;
    extern "advapi32" fn CredDeleteW(TargetName: [*:0]const u16, Type: u32, Flags: u32) callconv(.winapi) i32;
    extern "advapi32" fn CredFree(Buffer: *anyopaque) callconv(.winapi) void;
    extern "kernel32" fn GetLastError() callconv(.winapi) u32;

    fn mapError() anyerror {
        return switch (GetLastError()) {
            ERROR_NOT_FOUND => error.CredentialNotFound,
            ERROR_ACCESS_DENIED => error.KeychainAccessDenied,
            else => error.KeychainFailure,
        };
    }

    fn exists(service: []const u8, account: []const u8) !bool {
        var buf: [128:0]u16 = undefined;
        const target = try encodeTargetUtf16(service, account, &buf);
        var cred: ?*CREDENTIALW = null;
        if (CredReadW(target, CRED_TYPE_GENERIC, 0, &cred) == 0) {
            if (GetLastError() == ERROR_NOT_FOUND) return false;
            return mapError();
        }
        if (cred) |c| CredFree(@ptrCast(c));
        return true;
    }

    fn delete(service: []const u8, account: []const u8) !void {
        var buf: [128:0]u16 = undefined;
        const target = try encodeTargetUtf16(service, account, &buf);
        if (CredDeleteW(target, CRED_TYPE_GENERIC, 0) == 0) {
            return mapError();
        }
    }

    fn set(service: []const u8, account: []const u8, secret: []const u8) !void {
        var buf: [128:0]u16 = undefined;
        const target = try encodeTargetUtf16(service, account, &buf);
        const cred: CREDENTIALW = .{
            .Type = CRED_TYPE_GENERIC,
            .TargetName = target,
            .CredentialBlobSize = @intCast(secret.len),
            .CredentialBlob = secret.ptr,
            .Persist = CRED_PERSIST_LOCAL_MACHINE,
        };
        if (CredWriteW(&cred, 0) == 0) {
            return mapError();
        }
    }

    fn read(a: std.mem.Allocator, service: []const u8, account: []const u8) ![]u8 {
        var buf: [128:0]u16 = undefined;
        const target = try encodeTargetUtf16(service, account, &buf);
        var cred_ptr: ?*CREDENTIALW = null;
        if (CredReadW(target, CRED_TYPE_GENERIC, 0, &cred_ptr) == 0) {
            return mapError();
        }
        const cred = cred_ptr orelse return error.KeychainFailure;
        defer CredFree(@ptrCast(cred));
        const len = cred.CredentialBlobSize;
        if (len == 0 or len > max_bytes) return error.InvalidCredential;
        const blob = cred.CredentialBlob orelse return error.KeychainFailure;
        const secret = blob[0..len];
        try validate(secret);
        return a.dupe(u8, secret);
    }
};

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
