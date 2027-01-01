const std = @import("std");
const provider = @import("provider.zig");
const calls = @import("calls.zig");
const Allocator = std.mem.Allocator;

pub fn encode(
    a: Allocator,
    protocol: provider.Protocol,
    model: []const u8,
    messages: []const provider.Message,
    tools: ?@import("tools.zig").Catalog,
    max_output_tokens: ?u32,
    reasoning: ?provider.Reasoning,
    reasoning_mode: provider.ReasoningMode,
    reasoning_value: []const u8,
    fast: bool,
) ![]u8 {
    return encodeConfigured(a, protocol, model, messages, tools, max_output_tokens, reasoning, reasoning_mode, reasoning_value, fast, null);
}

pub fn encodeConfigured(
    a: Allocator,
    protocol: provider.Protocol,
    model: []const u8,
    messages: []const provider.Message,
    tools: ?@import("tools.zig").Catalog,
    max_output_tokens: ?u32,
    reasoning: ?provider.Reasoning,
    reasoning_mode: provider.ReasoningMode,
    reasoning_value: []const u8,
    fast: bool,
    temperature: ?f64,
) ![]u8 {
    const anthropic = protocol == .anthropic;
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var json: std.json.Stringify = .{ .writer = &out.writer };
    try json.beginObject();
    try json.objectField("model");
    try json.write(model);
    try json.objectField("stream");
    try json.write(true);
    if (temperature != null and reasoning == null) {
        try json.objectField("temperature");
        try json.write(temperature);
    }
    if (anthropic) {
        const budget: ?u32 = if (reasoning != null and reasoning_mode == .budget) blk: {
            const parsed = std.fmt.parseInt(u32, reasoning_value, 10) catch break :blk null;
            break :blk if (parsed >= 1024) parsed else null;
        } else null;
        const base_max = max_output_tokens orelse provider.Protocol.anthropic.metadata().default_output_tokens.?;
        try json.objectField("max_tokens");
        if (budget) |b| if (max_output_tokens != null and b >= base_max) return error.InvalidConfig;
        try json.write(if (budget != null and max_output_tokens == null) @max(base_max, budget.? +| 1024) else base_max);
        if (budget) |b| {
            try json.objectField("thinking");
            try json.write(.{ .type = "enabled", .budget_tokens = b });
        }
    } else {
        if (reasoning) |effort| if (reasoning_mode == .effort) {
            try json.objectField("reasoning");
            try json.write(.{ .effort = if (reasoning_value.len != 0) reasoning_value else @tagName(effort), .summary = "auto" });
        };
        if (fast) {
            try json.objectField("service_tier");
            try json.write("priority");
        }
        if (max_output_tokens) |limit| {
            try json.objectField("max_output_tokens");
            try json.write(limit);
        }
        try json.objectField("store");
        try json.write(false);
    }
    const guidance = if (tools != null) @import("tools.zig").Catalog.instructions else provider.finalInstructions(messages);
    if (guidance) |instruction| {
        try json.objectField(if (anthropic) "system" else "instructions");
        try json.write(instruction);
    }
    try json.objectField(if (anthropic) "messages" else "input");
    try json.beginArray();
    for (messages) |m| {
        if (m.image != null) {
            if (anthropic) try m.writeImage(&json, .anthropic) else try m.writeImage(&json, .responses);
            continue;
        }
        if (m.tool_calls) |items| {
            if (items.len != 1) return error.InvalidToolCall;
            const c = items[0];
            if (anthropic) {
                const input = try std.json.parseFromSlice(std.json.Value, a, c.function.arguments, .{});
                defer input.deinit();
                if (input.value != .object) return error.InvalidToolCall;
                const block = .{ .type = "tool_use", .id = c.id, .name = c.function.name, .input = input.value };
                if (m.content.len == 0) {
                    try json.write(.{ .role = "assistant", .content = .{block} });
                } else {
                    const text = .{ .type = "text", .text = m.content };
                    try json.write(.{ .role = "assistant", .content = .{ text, block } });
                }
            } else {
                if (m.content.len != 0) try json.write(.{ .role = m.role, .content = m.content });
                try json.write(.{
                    .type = "function_call",
                    .call_id = c.id,
                    .name = c.function.name,
                    .arguments = c.function.arguments,
                });
            }
        } else if (m.tool_call_id) |id| {
            if (anthropic) {
                const result = .{ .type = "tool_result", .tool_use_id = id, .content = m.content };
                try json.write(.{ .role = "user", .content = .{result} });
            } else {
                try json.write(.{ .type = "function_call_output", .call_id = id, .output = m.content });
            }
        } else try json.write(.{ .role = m.role, .content = m.content });
    }
    try json.endArray();
    if (tools) |catalog| {
        try json.objectField("tools");
        try catalog.write(&json, if (anthropic) .anthropic else .responses);
        if (anthropic) {
            try json.objectField("tool_choice");
            try json.write(.{ .type = "auto", .disable_parallel_tool_use = true });
        } else {
            try json.objectField("tool_choice");
            if (catalog.require_search) try json.write(.{ .type = "web_search" }) else try json.write("auto");
            try json.objectField("parallel_tool_calls");
            try json.write(false);
        }
    }
    try json.endObject();
    return out.toOwnedSlice();
}

pub const Tokens = struct {
    input_tokens: ?u64 = null,
    output_tokens: ?u64 = null,
    total_tokens: ?u64 = null,
    cache_creation_input_tokens: ?u64 = null,
    cache_read_input_tokens: ?u64 = null,
    input_tokens_details: ?struct { cached_tokens: ?u64 = null } = null,
    output_tokens_details: ?struct { reasoning_tokens: ?u64 = null } = null,

    pub fn report(t: Tokens, usage: *provider.Usage, sink: anytype) void {
        if (t.cache_read_input_tokens) |n| usage.cached_input_tokens = n;
        if (t.cache_creation_input_tokens) |n| usage.cache_creation_tokens = n;
        if (t.input_tokens_details) |d| if (d.cached_tokens) |n| {
            usage.cached_input_tokens = n;
        };
        if (t.output_tokens_details) |d| if (d.reasoning_tokens) |n| {
            usage.reasoning_tokens = n;
        };
        if (t.input_tokens) |n| {
            const created = t.cache_creation_input_tokens;
            const cached = t.cache_read_input_tokens;
            usage.prompt_tokens = n +| (created orelse 0) +| (cached orelse 0);
            usage.input_includes_cache = if (created != null or cached != null) true else null;
        }
        if (t.output_tokens) |n| usage.completion_tokens = n;
        if (t.total_tokens) |total| {
            usage.total_tokens = total;
            usage.total_derived = null;
        } else if ((usage.total_tokens == null or usage.total_derived == true) and
            usage.prompt_tokens != null and usage.completion_tokens != null)
        {
            usage.total_tokens = std.math.add(u64, usage.prompt_tokens.?, usage.completion_tokens.?) catch null;
            usage.total_derived = if (usage.total_tokens != null) true else null;
        }
        if (!std.meta.eql(usage.*, provider.Usage{})) sink.reportUsage(usage.*);
    }
};

pub fn consume(comptime Adapter: type, io: std.Io, a: Allocator, reader: *std.Io.Reader, sink: anytype) !?[]const calls.Call {
    var events = @import("sse.zig").Events.init(a);
    defer events.deinit();
    var state: Adapter = .{};
    while (true) {
        try io.checkCancel();
        const data = try events.next(reader);
        if (@hasDecl(@TypeOf(sink.*), "networkActivity")) sink.networkActivity();
        const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true };
        const parsed = std.json.parseFromSlice(Adapter.Event, a, data, options) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return error.InvalidStream,
        };
        defer parsed.deinit();
        if (try state.accept(a, parsed.value, sink)) {
            if (sink.builder.seen()) return try sink.builder.finish(a);
            return if (state.received) null else error.EmptyResponse;
        }
    }
}

test "native calls reject mixed identities, duplicate indices and unfinished streams" {
    const Sink = struct {
        builder: calls.Builder = .{},
        pub fn reportUsage(_: *@This(), _: provider.Usage) void {}
        pub fn append(_: *@This(), _: []const u8) !void {}
    };
    const response = "data: {\"type\":\"response.output_item.added\",\"output_index\":1," ++
        "\"item\":{\"type\":\"function_call\",\"id\":\"fc1\",\"call_id\":\"call1\",\"name\":\"read_file\"}}\n\n";
    const message = "data: {\"type\":\"content_block_start\",\"index\":0," ++
        "\"content_block\":{\"type\":\"tool_use\",\"id\":\"t1\",\"name\":\"read_file\"," ++
        "\"input\":{\"path\":\"a\"}}}\n\n" ++
        "data: {\"type\":\"content_block_stop\",\"index\":0}\n\n";
    const mixed = "data: {\"type\":\"response.function_call_arguments.delta\"," ++
        "\"output_index\":1,\"item_id\":\"fc2\",\"delta\":\"{}\"}\n\n";
    const completed = "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"}}\n\n";
    const parallel = "data: {\"type\":\"content_block_start\",\"index\":1," ++
        "\"content_block\":{\"type\":\"tool_use\"}}\n\n";
    const unfinished = "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\"}}\n\n";
    const Responses = @import("responses.zig");
    const Messages = @import("anthropic.zig");
    inline for (.{
        .{ Responses, response ++ mixed, error.InvalidToolCall },
        .{ Responses, response ++ response, error.InvalidToolCall },
        .{ Responses, response ++ completed, error.IncompleteToolCall },
        .{ Messages, message ++ parallel, error.InvalidToolCall },
        .{ Messages, message ++ unfinished, error.EndOfStream },
    }) |case| {
        var reader = std.Io.Reader.fixed(case[1]);
        var sink: Sink = .{};
        defer sink.builder.deinit(std.testing.allocator);
        try std.testing.expectError(case[2], consume(case[0], std.testing.io, std.testing.allocator, &reader, &sink));
    }
}

test "native encoding supports custom effort, fast tier and anthropic thinking budget" {
    const a = std.testing.allocator;
    const msgs = [_]provider.Message{.{ .role = .user, .content = "hi" }};
    const resp_plain = try encode(a, .responses, "m", &msgs, null, null, null, .effort, "", false);
    defer a.free(resp_plain);
    try std.testing.expect(std.mem.find(u8, resp_plain, "service_tier") == null);
    try std.testing.expect(std.mem.find(u8, resp_plain, "reasoning") == null);
    const resp_fast = try encode(a, .responses, "m", &msgs, null, 16384, .xhigh, .effort, "max", true);
    defer a.free(resp_fast);
    try std.testing.expect(std.mem.find(u8, resp_fast, "\"effort\":\"max\"") != null);
    try std.testing.expect(std.mem.find(u8, resp_fast, "\"service_tier\":\"priority\"") != null);
    try std.testing.expect(std.mem.find(u8, resp_fast, "\"max_output_tokens\":16384") != null);
    const anth_plain = try encode(a, .anthropic, "m", &msgs, null, null, .high, .effort, "high", false);
    defer a.free(anth_plain);
    try std.testing.expect(std.mem.find(u8, anth_plain, "thinking") == null);
    try std.testing.expect(std.mem.find(u8, anth_plain, "\"max_tokens\":4096") != null);
    try std.testing.expectError(error.InvalidConfig, encode(a, .anthropic, "m", &msgs, null, 4096, .high, .budget, "8192", false));
    const anth_budget = try encode(a, .anthropic, "m", &msgs, null, null, .high, .budget, "8192", false);
    defer a.free(anth_budget);
    try std.testing.expect(std.mem.find(u8, anth_budget, "\"thinking\":{\"type\":\"enabled\",\"budget_tokens\":8192}") != null);
    try std.testing.expect(std.mem.find(u8, anth_budget, "\"max_tokens\":9216") != null);
}
