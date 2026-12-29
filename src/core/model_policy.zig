//! User-declared model capabilities, never inferred from a model name.
const std = @import("std");
const provider = @import("provider.zig");
const workspace = @import("workspace.zig");
const Policy = @This();

endpoint: []const u8,
protocol: provider.Protocol,
model: []const u8,
context_tokens: u32,
max_output_tokens: u32,
max_request_bytes: ?u32 = null,
reasoning: bool = false,
tools: bool = false,

pub fn load(io: std.Io, a: std.mem.Allocator, home: ?[]const u8, name: []const u8, profile: @import("../config.zig").Profile) !Policy {
    if (!@import("templates.zig").validName(name)) return error.InvalidModelPolicy;
    const path = try a.print("{s}/{s}.json", .{ @import("paths.zig").models_dir, name });
    const bytes = workspace.read(io, a, home orelse return error.InvalidModelPolicy, path) catch |err| switch (err) {
        error.FileNotFound => return error.InvalidModelPolicy,
        else => return err,
    };
    const p = std.json.parseFromSliceLeaky(Policy, a, bytes, .{}) catch return error.InvalidModelPolicy;
    if (!std.mem.eql(u8, profile.endpoint, p.endpoint) or profile.protocol != p.protocol or
        !std.mem.eql(u8, profile.model, p.model)) return error.ModelPolicyMismatch;
    if (p.max_request_bytes == 0 or p.max_output_tokens == 0 or p.max_output_tokens >= p.context_tokens or
        (p.reasoning and !p.protocol.supportsReasoning())) return error.InvalidModelPolicy;
    return p;
}

pub fn apply(p: Policy, opts: anytype) !void {
    if (!p.tools and (opts.read != null or opts.ask != null or opts.service != null)) return error.ModelToolsDisabled;
    if (!p.reasoning and opts.reasoning != null) return error.UnsupportedReasoning;
    if (opts.max_output_tokens) |requested| {
        if (requested > p.max_output_tokens) return error.ModelOutputLimit;
    } else opts.max_output_tokens = p.max_output_tokens;
    opts.usage = true;
}
