//! Provider-hosted search uses the active conversation and the provider's own origin.
const std = @import("std");
const web = @import("web.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;
pub const Kind = enum { none, responses, gemini, search_chat };

pub fn route(j: anytype) Kind {
    if (!j.tools or !j.web_enabled or !j.enabled.contains(.web) or j.require_repro or j.read_once != null or !j.native_web) return .none;
    if (j.protocol == .gemini) return .gemini;
    if (j.protocol == .responses) return .responses;
    if (j.protocol != .chat or !std.mem.eql(u8, j.uri.scheme, "https") or (j.uri.port orelse 443) != 443) return .none;
    var buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const host = std.Io.net.HostName.fromUri(j.uri, &buf) catch return .none;
    if (std.ascii.eqlIgnoreCase(host.bytes, "generativelanguage.googleapis.com") and std.mem.startsWith(u8, j.model, "gemini-")) {
        for (j.model) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '.' and ch != '_') return .none;
        return .gemini;
    }
    if (std.ascii.eqlIgnoreCase(host.bytes, "api.openai.com") and std.mem.startsWith(u8, j.model, "gpt-")) {
        if (std.mem.find(u8, j.model, "-search-") != null) return .search_chat;
        const path = switch (j.uri.path) {
            .raw, .percent_encoded => |value| value,
        };
        if (std.mem.eql(u8, path, "/v1/chat/completions")) return .responses;
    }
    return .none;
}

pub fn endpoint(j: anytype, kind: Kind) !std.Uri {
    var uri = j.uri;
    if (kind == .gemini and j.protocol == .gemini) return @import("gemini.zig").endpoint(j);
    if (kind == .gemini) {
        uri.path = .{ .raw = try j.arena.allocator().print("/v1beta/models/{s}:streamGenerateContent", .{j.model}) };
        uri.query = .{ .percent_encoded = "alt=sse" };
    } else if (kind == .responses and j.protocol == .chat) uri.path = .{ .raw = "/v1/responses" };
    return uri;
}

pub fn offline(prompt: Text) bool {
    for ([_]Text{ "不要联网", "不要搜", "不用联网", "禁止联网", "离线回答", "don't search", "do not search", "without searching" }) |word| if (std.ascii.findIgnoreCase(prompt, word) != null) return true;
    return false;
}

pub fn requested(prompt: Text) bool {
    if (prompt.len > 240 or std.mem.findScalar(u8, prompt, '\n') != null) return false;
    for ([_]Text{ "天气", "气温", "汇率", "新闻", "联网查", "联网搜", "上网查", "搜索一下", "帮我搜", "搜一下", "实时行情", "最新消息", "weather", "forecast", "exchange rate", "latest news", "search the web", "web search", "look up " }) |word| if (std.ascii.findIgnoreCase(prompt, word) != null) return true;
    return false;
}

pub fn approval(j: anytype, kind: Kind, query: Text) !web.Action {
    var action = web.Action{ .native = true, .search = true, .text = query, .destination = try j.arena.allocator().print("{f}", .{try endpoint(j, kind)}) };
    action.public_lookup = action.isExplicit(j.user_input);
    return action;
}

pub fn fallbackCall(a: Allocator, query: Text, index: usize) !@import("calls.zig").Call {
    return .{
        .id = try a.print("call_tanit_search_{d}", .{index}),
        .function = .{ .name = "web_search", .arguments = try std.json.Stringify.valueAlloc(a, .{ .query = query }, .{}) },
    };
}

pub fn unsupported(status: u16, body: Text) bool {
    if (status != 400 and status != 404 and status != 422) return false;
    for ([_]Text{ "denied", "permission", "forbidden", "unauthorized", "policy", "quota", "rate limit", "billing", "safety", "blocked" }) |word| if (std.ascii.findIgnoreCase(body, word) != null) return false;
    for ([_]Text{ "web_search", "google_search", "googlesearch", "google search", "grounding", "web search", "search tool", "tool use is not supported", "tools are not supported", "unsupported tool", "unknown parameter: 'tools" }) |word| {
        if (std.ascii.findIgnoreCase(body, word) == null) continue;
        for ([_]Text{ "not supported", "unsupported", "does not support", "unavailable", "not available", "not found", "unknown", "not allowed for this model", "invalid value", "unrecognized", "not enabled" }) |reason| if (std.ascii.findIgnoreCase(body, reason) != null) return true;
    }
    return false;
}
