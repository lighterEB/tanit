//! One turn borrows immutable history and config until the host reaps its supervisor.
//! Published pairs and approval prompts remain valid until then.
const std = @import("std");
const provider = @import("provider.zig");
const agent = @import("agent.zig");
const Job = @This();

// A single atomic code is the entire snapshot; no worker buffers are shared.
const Phase = enum(u8) {
    request_setup,
    connecting,
    awaiting_headers,
    streaming_before_text,
    streaming_after_text,
    tool_approval,
    tool_execution,
    tool_result,
    completed,
};

phase: std.atomic.Value(Phase) = .init(.request_setup),
allocator: std.mem.Allocator,
io: std.Io,
uri: std.Uri,
protocol: provider.Protocol,
signature_scope: [32]u8,
key: []const u8,
network: @import("network.zig").Settings,
model: []const u8,
messages: []const provider.Message,
user_input: []const u8,
project: []const u8,
create_chat_dir: bool,
web_enabled: bool,
search_unavailable: bool = false,
native_web: bool,
native_search: @import("native_search.zig").Kind = .none,
search_query: ?[]const u8 = null,
searched: bool = false,
search_flushed: usize = 0,
sources: std.ArrayList([]const u8) = .empty,
vision: bool,
input_price: ?f64,
output_price: ?f64,
temperature: ?f64,
search_endpoint: ?[]const u8,
command_env: @import("command.zig").Environment,
tools: bool,
max_tool_calls: ?usize,
task_start: ?usize,
max_requests: ?usize,
task_operations: ?usize,
multi_edit: bool,
scoped_search: bool,
command_timeout: u16,
manager: ?*@import("command/manager.zig"),
mcp: ?*@import("mcp.zig") = null,
task_id: usize,
handoff: bool,
range_read: bool,
compact_results: bool,
compact_history: bool,
batch_read: bool,
checkpoint_pairs: bool,
checkpoint_done: std.Io.Event = .unset,
compacted: usize = 0,
read_once: ?[]const u8,
enabled: @import("tools.zig").Enabled,
budget: usize,
include_usage: bool,
max_output_tokens: ?u32,
max_request_bytes: ?u32,
reasoning: ?provider.Reasoning,
reasoning_mode: provider.ReasoningMode,
reasoning_value: []const u8,
fast: bool,
remaining_output: ?u32,
required_check: ?[]const u8,
require_repro: bool,
verification: ?agent.Verification,
tool_failures: usize = 0,
files_read: usize = 0,
arena: std.heap.ArenaAllocator,
builder: @import("calls.zig").Builder = .{},
round_text: std.ArrayList(u8) = .empty,
check_prefix: bool = false,
prefix_len: usize = 0,
leading_space: std.ArrayList(u8) = .empty,
network_ms: std.atomic.Value(i64) = .init(0),
prompt: ?agent.Approval = null,
decision: std.Io.Event = .unset,
approved: bool = false,
pairs: std.ArrayList(provider.Message) = .empty,
consumed: usize = 0,
destination_label: []const u8,
requests: std.ArrayList(@import("context.zig").Sent) = .empty,
recorded: usize = 0,
mutex: std.Io.Mutex = .init,
summary: std.ArrayList(u8) = .empty,
pending: std.ArrayList(u8) = .empty,
wake: std.Io.Event = .unset,
stop: std.Io.Event = .unset,
done: std.Io.Event = .unset,
updated: std.Io.Event = .unset,
supervisor: std.Io.Future(void) = undefined,
failure: ?anyerror = null,
expected_tool: ?[]const u8 = null,
http_status: u16 = 0,

pub fn start(chat: *const @import("chat.zig"), uri: std.Uri, name: []const u8, tools: bool, brief: []const u8) !*Job {
    const a = chat.allocator;
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const host = try std.Io.net.HostName.fromUri(uri, &host_buf);
    const port = uri.port orelse @as(u16, if (std.mem.eql(u8, uri.scheme, "https")) 443 else 80);
    const label = try a.print("{s}://{s}:{d}", .{ uri.scheme, host.bytes, port });
    errdefer a.free(label);
    const j = try a.create(Job);
    errdefer a.destroy(j);
    var scope = std.crypto.hash.sha2.Sha256.init(.{});
    scope.update(&chat.destination());
    scope.update(name);
    j.* = .{
        .signature_scope = scope.finalResult(),
        .allocator = a,
        .io = chat.io,
        .uri = uri,
        .protocol = chat.config.protocol,
        .key = chat.config.key,
        .network = .{},
        .destination_label = label,
        .model = try a.dupe(u8, name),
        .messages = chat.history.items,
        .user_input = chat.history.items[chat.history.items.len - 1].content,
        .project = chat.toolRoot(),
        .create_chat_dir = chat.project.len == 0 and chat.chat_dir.len != 0,
        .command_env = chat.command_env,
        .tools = tools,
        .max_tool_calls = chat.max_tool_calls,
        .task_start = if (chat.handoff) chat.history.items.len - 1 else if (chat.continuing)
            @import("chat.zig").Outcome.continuationStart(chat.outcomes.items)
        else
            null,
        .handoff = chat.handoff,
        .max_requests = if (chat.task) |t| t.requestCap(chat.max_requests) else chat.max_requests,
        .task_operations = if (chat.task) |t| t.operationCap() else null,
        .multi_edit = chat.multi_edit and chat.enabled.contains(.edit),
        .scoped_search = chat.scoped_search and chat.enabled.contains(.search),
        .command_timeout = chat.command_timeout,
        .manager = chat.manager,
        .mcp = if (chat.toolRoot().len != 0) chat.mcp else null,
        .task_id = chat.task_id,
        .range_read = chat.range_read and chat.enabled.contains(.read) and chat.read_once == null,
        .compact_results = chat.compact_results,
        .compact_history = chat.compact_history and !chat.handoff and !chat.continuing,
        .batch_read = chat.batch_read and chat.enabled.contains(.read) and chat.read_once == null,
        .checkpoint_pairs = chat.checkpoint_pairs,
        .read_once = chat.read_once,
        .web_enabled = chat.config.web_search and std.mem.eql(u8, name, chat.config.web_model) and !@import("native_search.zig").offline(chat.history.items[chat.history.items.len - 1].content),
        .native_web = chat.config.native_web,
        .vision = chat.config.vision,
        .input_price = chat.config.input_price,
        .output_price = chat.config.output_price,
        .temperature = chat.config.temperature,
        .search_endpoint = chat.search_endpoint,
        .enabled = if (!std.mem.eql(u8, name, chat.config.tool_model)) chat.enabled.intersectWith(.initOne(.web)) else if (chat.toolRoot().len == 0) chat.enabled.intersectWith(.initMany(&.{ .clock, .web, .js })) else chat.enabled,
        .budget = chat.config.budget(),
        .include_usage = chat.config.include_usage,
        .max_output_tokens = chat.config.max_output_tokens,
        .max_request_bytes = chat.config.max_request_bytes,
        .reasoning = chat.config.reasoning,
        .reasoning_mode = chat.config.reasoning_mode,
        .reasoning_value = "",
        .fast = chat.config.fast,
        .remaining_output = if (chat.task) |t| t.outputCap(chat.turn_output_tokens) else chat.turn_output_tokens,
        .required_check = chat.required_check,
        .require_repro = chat.require_repro,
        .verification = if (chat.required_check != null) .missing else null,
        .arena = .init(a),
    };
    errdefer a.free(j.model);
    errdefer j.arena.deinit();
    const arena = j.arena.allocator();
    if (j.search_endpoint) |url| j.search_endpoint = try arena.dupe(u8, url);
    j.reasoning_value = try arena.dupe(u8, chat.config.reasoning_value);
    j.network = try chat.config.network.snapshot(arena);
    errdefer j.network.wipeSnapshot();
    // The host can grow its history while the worker borrows message payloads.
    if (brief.len == 0) j.messages = try arena.dupe(provider.Message, j.messages);
    j.messages = try @import("context/builder.zig").overlay(arena, j.messages, brief, j.budget);
    j.tools = @import("tools.zig").Catalog.fromSink(j) != null;
    j.supervisor = try j.io.concurrent(supervise, .{j});
    return j;
}

// Allocate publication slots before sending a request or authorizing a batch.
pub fn reserve(j: *Job, calls: usize) !void {
    try j.mutex.lock(j.io);
    defer j.mutex.unlock(j.io);
    if (calls == 0) {
        try j.requests.ensureUnusedCapacity(j.allocator, 1);
    } else {
        try j.pairs.ensureUnusedCapacity(j.allocator, 2 * calls);
    }
}

pub fn sent(j: *Job, first: usize, end: usize, bytes: usize) void {
    j.mutex.lockUncancelable(j.io);
    defer j.mutex.unlock(j.io);
    j.requests.appendAssumeCapacity(.{
        .first = first,
        .end = end,
        .body_bytes = bytes,
        .model = j.model,
        .destination = j.destination_label,
        .tools = j.tools,

        .input_price = j.input_price,
        .output_price = j.output_price,
        .history_excerpts = if (j.compact_history and j.messages.len > 1) true else null,
        .compacted_results = if (j.compacted == 0) null else j.compacted,
    });
    j.updated.set(j.io);
}

pub fn reportUsage(j: *Job, usage: provider.Usage) void {
    j.mutex.lockUncancelable(j.io);
    defer j.mutex.unlock(j.io);
    j.requests.lastPtr().?.usage = usage;
}

pub fn confirmSearch(j: *Job) void {
    j.mutex.lockUncancelable(j.io);
    defer j.mutex.unlock(j.io);
    j.requests.lastPtr().?.native_search = true;
    j.updated.set(j.io);
}

pub fn cite(j: *Job, url: []const u8) !void {
    if (j.native_search == .none or j.sources.items.len >= 12 or url.len > 4095 or !std.mem.startsWith(u8, url, "https://") or std.mem.findAny(u8, url, " \r\n\t<>") != null) return;
    for (j.sources.items) |prior| if (std.mem.eql(u8, url, prior)) return;
    const a = j.arena.allocator();
    try j.sources.append(a, try a.dupe(u8, url));
    j.searched = true;
}

pub fn appendSummary(j: *Job, text: []const u8) !void {
    try j.mutex.lock(j.io);
    defer j.mutex.unlock(j.io);
    if (j.summary.items.len + text.len <= 32768) try j.summary.appendSlice(j.allocator, text);
    j.updated.set(j.io);
}

pub fn networkActivity(j: *Job) void {
    j.network_ms.store(std.Io.Timestamp.now(j.io, .awake).toMilliseconds(), .monotonic);
}

pub fn idle(j: *Job) bool {
    if (j.max_tool_calls != null or j.stop.isSet() or j.done.isSet()) return false;
    switch (j.phase.load(.acquire)) {
        .connecting, .awaiting_headers, .streaming_before_text, .streaming_after_text => {},
        else => return false,
    }
    return std.Io.Timestamp.now(j.io, .awake).toMilliseconds() - j.network_ms.load(.monotonic) >= 180_000;
}

pub fn append(j: *Job, text: []const u8) !void {
    // Only hold the ambiguous start of a reply. Never interpret text as a call.
    if (j.check_prefix) {
        const bytes = if (j.prefix_len == 0) std.mem.trimStart(u8, text, " \t\r\n") else text;
        const rest = provider.dsml_calls[j.prefix_len..];
        if (std.mem.startsWith(u8, bytes, rest)) {
            j.prefix_len = provider.dsml_calls.len;
            return;
        }
        if (std.mem.startsWith(u8, rest, bytes)) {
            try j.leading_space.appendSlice(j.allocator, text[0 .. text.len - bytes.len]);
            j.prefix_len += bytes.len;
            return;
        }
        try j.finishPrefix();
    }
    try j.appendText(text);
}

fn appendText(j: *Job, text: []const u8) !void {
    if (j.tools) try j.round_text.appendSlice(j.allocator, text);
    if (j.search_query != null) {
        if (j.searched) try j.flushSearch();
        return;
    }
    try j.flushText(text);
}

pub fn finishPrefix(j: *Job) !void {
    if (!j.check_prefix) return;
    j.check_prefix = false;
    if (j.prefix_len == provider.dsml_calls.len) return if (j.max_tool_calls == null) error.TextToolCall else error.ToolLimit;
    if (j.leading_space.items.len != 0) {
        try j.appendText(j.leading_space.items);
        j.leading_space.clearRetainingCapacity();
    }
    if (j.prefix_len != 0) try j.appendText(provider.dsml_calls[0..j.prefix_len]);
    j.prefix_len = 0;
}

pub fn flushSearch(j: *Job) !void {
    const bytes = j.round_text.items[j.search_flushed..];
    if (bytes.len != 0) try j.flushText(bytes);
    j.search_flushed = j.round_text.items.len;
}

fn flushText(j: *Job, text: []const u8) !void {
    try j.mutex.lock(j.io);
    defer j.mutex.unlock(j.io);
    if (j.stop.isSet()) return error.Canceled;
    try j.pending.appendSlice(j.allocator, text);
    if (text.len != 0) j.phase.store(.streaming_after_text, .monotonic);
    j.updated.set(j.io);
}

pub fn ask(j: *Job, prompt: agent.Approval) !bool {
    try j.mutex.lock(j.io);
    j.decision.reset();
    j.prompt = prompt;
    j.phase.store(.tool_approval, .monotonic);
    j.updated.set(j.io);
    j.mutex.unlock(j.io);
    try j.decision.wait(j.io);
    return j.approved;
}

pub fn publish(j: *Job, assistant: provider.Message, result: provider.Message) !void {
    j.mutex.lockUncancelable(j.io);
    if (j.checkpoint_pairs) j.checkpoint_done.reset();
    j.pairs.appendSliceAssumeCapacity(&.{ assistant, result });
    j.pending.clearRetainingCapacity();
    j.updated.set(j.io);
    j.mutex.unlock(j.io);
    // A canceled tool still publishes its pair for the final save. The host may
    // already be joining us, so it cannot acknowledge another checkpoint.
    if (j.checkpoint_pairs) {
        if (j.stop.isSet()) return error.Canceled;
        try j.checkpoint_done.wait(j.io);
        if (j.stop.isSet()) return error.Canceled;
    }
}

fn request(j: *Job) void {
    defer j.wake.set(j.io);
    if (j.stop.isSet()) return;
    agent.run(j) catch |err| {
        j.failure = err;
    };
}

fn supervise(j: *Job) void {
    defer j.updated.set(j.io);
    defer j.done.set(j.io);
    defer j.phase.store(.completed, .monotonic);
    var task = j.io.concurrent(request, .{j}) catch |err| {
        j.failure = err;
        return;
    };
    j.wake.waitUncancelable(j.io);
    // Future.cancel interrupts a blocked socket read and waits for cleanup.
    // Never perform that wait on the event thread.
    if (j.stop.isSet()) task.cancel(j.io) else task.await(j.io);
}

pub fn cancel(j: *Job) void {
    if (j.done.isSet()) return;
    j.stop.set(j.io);
    if (j.checkpoint_pairs) {
        // Serialize with publish's reset so shutdown cannot lose its wakeup.
        j.mutex.lockUncancelable(j.io);
        defer j.mutex.unlock(j.io);
        j.checkpoint_done.set(j.io);
    }
    j.wake.set(j.io);
}

pub fn destroy(j: *Job) void {
    j.allocator.free(j.destination_label);
    j.pairs.deinit(j.allocator);
    j.requests.deinit(j.allocator);
    j.summary.deinit(j.allocator);
    j.pending.deinit(j.allocator);
    j.builder.deinit(j.allocator);
    j.leading_space.deinit(j.allocator);
    j.round_text.deinit(j.allocator);
    j.network.wipeSnapshot();
    j.arena.deinit();
    j.allocator.free(j.model);
    j.allocator.destroy(j);
}
