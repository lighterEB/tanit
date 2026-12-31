const std = @import("std");
const Events = @import("sse.zig").Events;
const calls = @import("calls.zig");
const network = @import("network.zig");

pub const Message = struct {
    role: enum { user, assistant, tool },
    tool_calls: ?[]const calls.Call = null,
    tool_call_id: ?[]const u8 = null,
    content: []const u8,

    pub fn clone(m: Message, a: std.mem.Allocator) !Message {
        var copy = Message{ .role = m.role, .content = try a.dupe(u8, m.content) };
        errdefer copy.deinit(a);
        if (m.tool_call_id) |id| copy.tool_call_id = try a.dupe(u8, id);
        if (m.tool_calls) |items| {
            if (items.len != 1) return error.InvalidToolCall;
            const list = try a.alloc(calls.Call, 1);
            errdefer a.free(list);
            const call = items[0];
            const id = try a.dupe(u8, call.id);
            errdefer a.free(id);
            const name = try a.dupe(u8, call.function.name);
            errdefer a.free(name);
            list[0] = .{
                .id = id,
                .function = .{ .name = name, .arguments = try a.dupe(u8, call.function.arguments) },
            };
            copy.tool_calls = list;
        }
        return copy;
    }

    pub fn deinit(m: Message, a: std.mem.Allocator) void {
        a.free(m.content);
        if (m.tool_call_id) |id| a.free(id);
        if (m.tool_calls) |items| {
            for (items) |call| {
                a.free(call.id);
                a.free(call.function.name);
                a.free(call.function.arguments);
            }
            a.free(items);
        }
    }
};

pub const Protocol = enum {
    chat,
    responses,
    anthropic,

    /// Request encoding capabilities, independent of the selected model.
    pub const Metadata = struct {
        suffix: []const u8,
        reasoning: bool,
        default_output_tokens: ?u32 = null,
    };

    pub fn metadata(self: Protocol) Metadata {
        return switch (self) {
            .chat => .{ .suffix = "/chat/completions", .reasoning = true },
            .responses => .{ .suffix = "/responses", .reasoning = true },
            .anthropic => .{ .suffix = "/messages", .reasoning = false, .default_output_tokens = 4096 },
        };
    }

    pub fn suffix(self: Protocol) []const u8 {
        return self.metadata().suffix;
    }

    pub fn supportsReasoning(self: Protocol) bool {
        return self.metadata().reasoning;
    }
};

pub const HttpFailure = enum { rate_limit, unavailable, auth, other };

pub fn httpFailure(status: u16) HttpFailure {
    return switch (status) {
        429 => .rate_limit,
        500...599 => .unavailable,
        401, 403 => .auth,
        else => .other,
    };
}

pub const Reasoning = enum { low, medium, high, xhigh, max };
pub const ReasoningMode = enum { effort, budget };

pub const Config = struct {
    protocol: Protocol = .chat,
    endpoint: []const u8,
    key: []const u8,
    requires_key: bool = false,
    tool_model: []const u8 = "",
    context_kib: u16 = @import("context.zig").default_kib,
    include_usage: bool = false,
    max_output_tokens: ?u32 = null,
    max_request_bytes: ?u32 = null,
    reasoning: ?Reasoning = null,
    reasoning_mode: ReasoningMode = .effort,
    reasoning_value: []const u8 = "",
    fast: bool = false,
    network: @import("network.zig").Settings = .{},

    pub fn budget(self: Config) usize {
        return @as(usize, self.context_kib) * 1024;
    }

    pub fn validate(self: Config) !std.Uri {
        try self.network.validate();
        if (self.requires_key and self.key.len == 0) return error.MissingKey;
        if (self.endpoint.len == 0) return error.MissingEndpoint;
        if (std.mem.findAny(u8, self.endpoint, " \r\n\t") != null) return error.InvalidConfig;
        if (std.mem.findAny(u8, self.key, "\r\n") != null) return error.InvalidConfig;
        const uri = std.Uri.parse(self.endpoint) catch return error.InvalidConfig;
        if (uri.user != null or uri.password != null or uri.fragment != null) return error.InvalidConfig;
        if (uri.query != null) return error.QueryNotAllowed;
        var buf: [std.Io.net.HostName.max_len]u8 = undefined;
        const host = std.Io.net.HostName.fromUri(uri, &buf) catch return error.InvalidConfig;
        if (!std.mem.eql(u8, uri.scheme, "https")) {
            if (!std.mem.eql(u8, uri.scheme, "http")) return error.InvalidConfig;
            const loopback = std.mem.eql(u8, host.bytes, "127.0.0.1") or std.mem.eql(u8, host.bytes, "localhost");
            if (!loopback) return error.InsecureEndpoint;
        }
        return uri;
    }
};

pub const Usage = struct {
    prompt_tokens: ?u64 = null,
    completion_tokens: ?u64 = null,
    total_tokens: ?u64 = null,
    total_derived: ?bool = null,
    input_includes_cache: ?bool = null,
    cached_input_tokens: ?u64 = null,
    cache_creation_tokens: ?u64 = null,
    reasoning_tokens: ?u64 = null,

    fn detail(obj: std.json.Value, group: []const u8, key: []const u8) ?u64 {
        const fields = obj.object.get(group) orelse return null;
        if (fields != .object) return null;
        const n = fields.object.get(key) orelse return null;
        if (n != .integer or n.integer < 0) return null;
        return @intCast(n.integer);
    }

    fn parse(raw: ?std.json.Value) ?Usage {
        const value = raw orelse return null;
        if (value != .object) return null;
        var usage: Usage = .{};
        inline for (.{ "prompt_tokens", "completion_tokens", "total_tokens" }) |key| {
            if (value.object.get(key)) |n| {
                if (n == .integer and n.integer >= 0) @field(usage, key) = @intCast(n.integer);
            }
        }
        usage.cached_input_tokens = detail(value, "prompt_tokens_details", "cached_tokens");
        usage.reasoning_tokens = detail(value, "completion_tokens_details", "reasoning_tokens");
        return if (std.meta.eql(usage, Usage{})) null else usage;
    }
};

const Chunk = struct {
    usage: ?std.json.Value = null,
    @"error": ?std.json.Value = null,
    choices: ?[]const struct {
        delta: struct { content: ?[]const u8 = null, tool_calls: ?[]const calls.Delta = null } = .{},
        finish_reason: ?[]const u8 = null,
    } = null,
};

fn consume(
    io: std.Io,
    allocator: std.mem.Allocator,
    reader: *std.Io.Reader,
    sink: anytype,
    builder: *calls.Builder,
) !?calls.Call {
    var events = Events.init(allocator);
    defer events.deinit();
    var received = false;
    while (true) {
        try io.checkCancel();
        const data = try events.next(reader);
        if (std.mem.eql(u8, data, "[DONE]")) {
            if (builder.seen) return error.IncompleteToolCall;
            return if (received) null else error.EmptyResponse;
        }
        const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true };
        const parsed = std.json.parseFromSlice(Chunk, allocator, data, options) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidStream,
        };
        defer parsed.deinit();
        if (parsed.value.@"error" != null) return error.ProviderError;
        const usage = Usage.parse(parsed.value.usage);
        if (usage) |u| sink.reportUsage(u);
        const choices = parsed.value.choices orelse return error.InvalidStream;
        if (choices.len == 0) continue; // Usage-only chunk.
        const choice = choices[0];
        if (choice.delta.tool_calls) |parts| {
            if (parts.len > 1) return error.ParallelCalls;
            for (parts) |part| try builder.append(allocator, part);
        }
        if (choice.delta.content) |text| {
            if (text.len != 0) {
                try sink.append(text);
                received = true;
            }
        }
        if (choice.finish_reason) |reason| {
            // The next event reuses the buffer backing the parsed reason.
            const truncated = std.mem.eql(u8, reason, "length");
            const tool_call = std.mem.eql(u8, reason, "tool_calls");
            const stopped = std.mem.eql(u8, reason, "stop");
            if (sink.include_usage and usage == null) {
                if (try trailingUsage(io, allocator, &events, reader)) |u| sink.reportUsage(u);
            }
            if (truncated) return error.Truncated;
            if (tool_call) return try builder.finish(allocator);
            if (builder.seen) return error.IncompleteToolCall;
            if (!stopped) return error.UnsupportedFinish;
            return if (received) null else error.EmptyResponse;
        }
    }
}

// Only the optional accounting event may follow a finished choice. Never
// let a missing trailer hold up a reply or a tool approval indefinitely.
fn readTrailer(
    io: std.Io,
    allocator: std.mem.Allocator,
    events: *Events,
    reader: *std.Io.Reader,
    done: *std.Io.Event,
) ?Usage {
    defer done.set(io);
    const data = events.next(reader) catch return null;
    if (std.mem.eql(u8, data, "[DONE]")) return null;
    const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true };
    const parsed = std.json.parseFromSlice(Chunk, allocator, data, options) catch return null;
    defer parsed.deinit();
    const choices = parsed.value.choices orelse return null;
    if (choices.len != 0 or parsed.value.@"error" != null) return null;
    return Usage.parse(parsed.value.usage);
}

fn trailingUsage(io: std.Io, allocator: std.mem.Allocator, events: *Events, reader: *std.Io.Reader) !?Usage {
    var done: std.Io.Event = .unset;
    var task = io.concurrent(readTrailer, .{ io, allocator, events, reader, &done }) catch return null;
    // Event.waitTimeout retries with the original timeout. A duration can therefore
    // start a second full second after an early wake; a deadline stays fixed.
    const deadline: std.Io.Timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = std.Io.Timestamp.now(io, .awake).addDuration(.fromMilliseconds(1000)),
    } };
    done.waitTimeout(io, deadline) catch |err| {
        // Join the trailer reader before the stream continues or the socket closes.
        _ = task.cancel(io);
        if (err == error.Canceled) return error.Canceled;
        return null;
    };
    return task.await(io);
}

pub fn encodeChat(
    allocator: std.mem.Allocator,
    model: []const u8,
    messages: []const Message,
    catalog: ?@import("tools.zig").Catalog,
    include_usage: bool,
    tools: bool,
    max_output_tokens: ?u32,
    reasoning: ?Reasoning,
    reasoning_mode: ReasoningMode,
    reasoning_value: []const u8,
    fast: bool,
) ![]u8 {
    const effort: ?[]const u8 = if (reasoning) |level|
        (if (reasoning_mode == .effort) (if (reasoning_value.len != 0) reasoning_value else @tagName(level)) else null)
    else
        null;
    return std.json.Stringify.valueAlloc(allocator, .{
        .model = model,
        .messages = messages,
        .stream = true,
        .reasoning_effort = effort,
        .service_tier = if (fast) @as(?[]const u8, "priority") else null,
        .max_tokens = if (effort == null) max_output_tokens else null,
        .max_completion_tokens = if (effort != null) max_output_tokens else null,
        .stream_options = if (include_usage) .{ .include_usage = true } else null,
        .tools = catalog,
        .parallel_tool_calls = if (tools) @as(?bool, false) else null,
    }, .{ .emit_null_optional_fields = false });
}

pub fn stream(
    io: std.Io,
    allocator: std.mem.Allocator,
    uri: std.Uri,
    key: []const u8,
    model: []const u8,
    messages: []const Message,
    start: usize,
    sink: anytype,
) !?calls.Call {
    const native = @import("native.zig");
    sink.phase.store(.request_setup, .monotonic);
    const catalog = @import("tools.zig").Catalog.fromSink(sink);
    const body = if (sink.protocol != .chat)
        try native.encode(allocator, sink.protocol, model, messages, catalog, sink.max_output_tokens, sink.reasoning, sink.reasoning_mode, sink.reasoning_value, sink.fast)
    else
        try encodeChat(allocator, model, messages, catalog, sink.include_usage, sink.tools, sink.max_output_tokens, sink.reasoning, sink.reasoning_mode, sink.reasoning_value, sink.fast);
    defer allocator.free(body);
    if (sink.max_request_bytes) |limit| if (body.len > limit) return error.ModelRequestTooLarge;
    // Request.send includes routing, connection setup and flushing the POST.
    sink.phase.store(.connecting, .monotonic);
    const request = try network.Request.send(allocator, io, sink.network, uri, sink.protocol, key, body);
    defer request.destroy();
    sink.phase.store(.awaiting_headers, .monotonic);
    sink.sent(start, start + messages.len, body.len);
    const response = try request.receiveHead();
    if (response.status != .ok) {
        sink.http_status = @backingInt(response.status);
        return error.HttpStatus;
    }
    if (response.content_type) |content_type| {
        var parts = std.mem.splitScalar(u8, content_type, ';');
        const media_type = std.mem.trim(u8, parts.first(), " \t");
        if (!std.ascii.eqlIgnoreCase(media_type, "text/event-stream")) return error.InvalidStream;
    }
    sink.phase.store(.streaming_before_text, .monotonic);
    var buffer: [8192]u8 = undefined;
    const reader = request.reader(response, &buffer);
    return switch (sink.protocol) {
        .chat => consume(io, allocator, reader, sink, &sink.builder),
        .responses => native.consume(@import("responses.zig"), io, allocator, reader, sink),
        .anthropic => native.consume(@import("anthropic.zig"), io, allocator, reader, sink),
    };
}

test "inference HTTP failures distinguish rate limits, service failures and authorization" {
    try std.testing.expectEqual(.rate_limit, httpFailure(429));
    for ([_]u16{ 500, 502, 503, 504, 529 }) |status| try std.testing.expectEqual(.unavailable, httpFailure(status));
    for ([_]u16{ 401, 403 }) |status| try std.testing.expectEqual(.auth, httpFailure(status));
    try std.testing.expectEqual(.other, httpFailure(404));
}

test "partial text survives truncation, broken streams and provider errors" {
    const prefix = ": ping\r\n\r\ndata: {\"choices\":[\r\ndata: {\"delta\":{\"content\":\"你好\"}}]}\r\n\r\n";
    const cases = [_]struct { tail: []const u8, failure: ?anyerror, usage: ?Usage = null }{
        .{
            .tail = "data: {\"choices\":[{\"finish_reason\":\"length\"}]}\n\n" ++
                "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":7," ++
                "\"completion_tokens\":0,\"total_tokens\":-1}}\n\n",
            .failure = error.Truncated,
            .usage = .{ .prompt_tokens = 7, .completion_tokens = 0 },
        },
        .{
            .tail = "data: {\"choices\":[],\"usage\":{\"total_tokens\":19}}\n\ndata: [DONE]\n\n",
            .failure = null,
            .usage = .{ .total_tokens = 19 },
        },
        .{ .tail = "data: {\"choices\":[{\"finish_reason\":\"stop\"}]}\n\ndata: {broken\n\n", .failure = null },
        .{ .tail = "data: {\"choices\":[{\"finish_reason\":\"stop\"}]}\n\n", .failure = null },
        .{ .tail = "data: {\"choices\":[{\"finish_reason\":\"length\"}]}\n\n", .failure = error.Truncated },
        .{ .tail = "data: {\"error\":{\"message\":\"failed\"}}\n\n", .failure = error.ProviderError },
        .{ .tail = "data: {broken\n\n", .failure = error.InvalidStream },
        .{ .tail = "data: [DO", .failure = error.EndOfStream },
        .{
            .tail = "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"c1\"}]}}]}\n\n" ++
                "data: [DONE]\n\n",
            .failure = error.IncompleteToolCall,
        },
    };
    const Output = struct {
        include_usage: bool = true,
        usage: ?Usage = null,
        bytes: std.ArrayList(u8) = .empty,
        fn reportUsage(out: *@This(), u: Usage) void {
            out.usage = u;
        }
        fn append(out: *@This(), text: []const u8) !void {
            try out.bytes.appendSlice(std.testing.allocator, text);
        }
    };
    for (cases) |case| {
        const bytes = try std.mem.concat(std.testing.allocator, u8, &.{ prefix, case.tail });
        defer std.testing.allocator.free(bytes);
        var reader = std.Io.Reader.fixed(bytes);
        var output: Output = .{};
        defer output.bytes.deinit(std.testing.allocator);
        var builder: calls.Builder = .{};
        defer builder.deinit(std.testing.allocator);
        const result = consume(std.testing.io, std.testing.allocator, &reader, &output, &builder);
        if (case.failure) |err| {
            try std.testing.expectError(err, result);
        } else try std.testing.expect(try result == null);
        try std.testing.expectEqualStrings("你好", output.bytes.items);
        try std.testing.expectEqualDeep(case.usage, output.usage);
    }
}

test "reject cleartext remote endpoints and header injection before connecting" {
    const remote: Config = .{ .endpoint = "http://example.com/v1/chat/completions", .key = "" };
    try std.testing.expectError(error.InsecureEndpoint, remote.validate());
    const injected: Config = .{ .endpoint = "https://example.com/v1/chat/completions", .key = "a\r\nX: b" };
    try std.testing.expectError(error.InvalidConfig, injected.validate());
}

test "chat encoding maps xhigh, custom effort and fast tier without extra defaults" {
    const a = std.testing.allocator;
    const msgs = [_]Message{.{ .role = .user, .content = "hi" }};
    const plain = try encodeChat(a, "m", &msgs, null, false, false, null, null, .effort, "", false);
    defer a.free(plain);
    try std.testing.expect(std.mem.find(u8, plain, "reasoning_effort") == null);
    try std.testing.expect(std.mem.find(u8, plain, "service_tier") == null);
    try std.testing.expect(std.mem.find(u8, plain, "max_tokens") == null);
    const custom = try encodeChat(a, "m", &msgs, null, false, false, 8192, .xhigh, .effort, "ultra", true);
    defer a.free(custom);
    try std.testing.expect(std.mem.find(u8, custom, "\"reasoning_effort\":\"ultra\"") != null);
    try std.testing.expect(std.mem.find(u8, custom, "\"service_tier\":\"priority\"") != null);
    try std.testing.expect(std.mem.find(u8, custom, "\"max_completion_tokens\":8192") != null);
    const tag_default = try encodeChat(a, "m", &msgs, null, false, false, null, .xhigh, .effort, "", false);
    defer a.free(tag_default);
    try std.testing.expect(std.mem.find(u8, tag_default, "\"reasoning_effort\":\"xhigh\"") != null);
}
