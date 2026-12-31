const std = @import("std");
const credentials = @import("../core/credentials.zig");
const Protocol = @import("../core/provider.zig").Protocol;
const eq = std.mem.eql;

const Action = enum { set, status, delete };

fn parse(args: []const [:0]const u8) !Action {
    if (args.len == 1) {
        if (eq(u8, args[0], "set")) return .set;
        if (eq(u8, args[0], "status")) return .status;
        if (eq(u8, args[0], "delete")) return error.CredentialConfirmationRequired;
    }
    if (args.len == 2 and eq(u8, args[0], "delete") and eq(u8, args[1], "--confirm")) return .delete;
    return error.InvalidCredentialCommand;
}

pub fn manage(io: std.Io, a: std.mem.Allocator, settings: []const u8, args: []const [:0]const u8, endpoint: []const u8, model: []const u8, protocol: Protocol) !void {
    const action = try parse(args);
    const item = try credentials.Credential.init(a, settings, endpoint, model, protocol);
    defer a.free(item.path);
    const out = std.Io.File.stdout();
    switch (action) {
        .set => {
            try set(io, item);
            try out.writeStreamingAll(io, "已将模型密钥保存到用户目录。\n");
        },
        .status => try out.writeStreamingAll(io, if (try item.exists(io)) "已保存此模型的密钥。\n" else "尚未保存此模型的密钥。\n"),
        .delete => {
            try item.delete(io);
            try out.writeStreamingAll(io, "已删除此模型的密钥。\n");
        },
    }
}

fn set(io: std.Io, item: credentials.Credential) !void {
    const stdin = std.Io.File.stdin();
    if (try stdin.isTty(io)) return error.CredentialRequiresPipe;
    // Allow a single CRLF and probe one extra byte to reject truncation.
    var buf: [credentials.max_bytes + 3]u8 = undefined;
    defer std.crypto.secureZero(u8, &buf);
    var n: usize = 0;
    while (n < buf.len) {
        n += stdin.readStreaming(io, &.{buf[n..]}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
    }
    if (std.mem.endsWith(u8, buf[0..n], "\r\n")) {
        n -= 2;
    } else if (std.mem.endsWith(u8, buf[0..n], "\n")) n -= 1;
    try item.set(io, buf[0..n]);
}

test "credential commands reject positional secrets and require exact delete confirmation" {
    try std.testing.expectError(error.InvalidCredentialCommand, parse(&.{ "set", "example" }));
    try std.testing.expectError(error.CredentialConfirmationRequired, parse(&.{"delete"}));
    try std.testing.expectError(error.InvalidCredentialCommand, parse(&.{ "delete", "--confirm", "extra" }));
    try std.testing.expectEqual(Action.delete, try parse(&.{ "delete", "--confirm" }));
}
