//! One turn borrows immutable history and config until the host reaps its supervisor.
//! Published pairs and approval prompts remain valid until then.
const std = @import("std");
const provider = @import("provider.zig");
const agent = @import("agent.zig");
const Job = @This();

allocator: std.mem.Allocator,
io: std.Io,
uri: std.Uri,
protocol: provider.Protocol,
key: []const u8,
network: @import("network.zig").Settings,
model: []const u8,
messages: []const provider.Message,
project: []const u8,
command_env: @import("command.zig").Environment,
tools: bool,
max_tool_calls: usize,
compact_results: bool,
batch_read: bool,
checkpoint_pairs: bool,
checkpoint_done: std.Io.Event = .unset,
compacted: usize = 0,
read_once: ?[]const u8,
enabled: @import("tools.zig").Enabled,
budget: usize,
include_usage: bool,
max_output_tokens: ?u32,
reasoning: ?provider.Reasoning,
remaining_output: ?u32,
required_check: ?[]const u8,
verification: ?agent.Verification,
tool_failures: usize = 0,
files_read: usize = 0,
arena: std.heap.ArenaAllocator,
builder: @import("calls.zig").Builder = .{},
round_text: std.ArrayList(u8) = .empty,
prompt: ?agent.Approval = null,
decision: std.Io.Event = .unset,
approved: bool = false,
pairs: [agent.hard_max_calls * 2]provider.Message = undefined,
published: usize = 0,
consumed: usize = 0,
destination_label: []const u8,
requests: [agent.hard_max_calls + 1]@import("context.zig").Sent = undefined,
sent_count: usize = 0,
recorded: usize = 0,
mutex: std.Io.Mutex = .init,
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
    j.* = .{
        .allocator = a,
        .io = chat.io,
        .uri = uri,
        .protocol = chat.config.protocol,
        .key = chat.config.key,
        .network = .{},
        .destination_label = label,
        .model = try a.dupe(u8, name),
        .messages = chat.history.items,
        .project = chat.project,
        .command_env = chat.command_env,
        .tools = tools,
        .max_tool_calls = chat.max_tool_calls,
        .compact_results = chat.compact_results,
        .batch_read = chat.batch_read and chat.enabled.contains(.read) and chat.read_once == null,
        .checkpoint_pairs = chat.checkpoint_pairs,
        .read_once = chat.read_once,
        .enabled = chat.enabled,
        .budget = chat.config.budget(),
        .include_usage = chat.config.include_usage,
        .max_output_tokens = chat.config.max_output_tokens,
        .reasoning = chat.config.reasoning,
        .remaining_output = chat.turn_output_tokens,
        .required_check = chat.required_check,
        .verification = if (chat.required_check != null) .missing else null,
        .arena = .init(a),
    };
    errdefer a.free(j.model);
    errdefer j.arena.deinit();
    const arena = j.arena.allocator();
    j.network = try chat.config.network.snapshot(arena);
    errdefer j.network.wipeSnapshot();
    if (brief.len != 0) {
        // Keep the approved context on the wire for this turn only, including continuations.
        const last = j.messages.len - 1;
        const wire = try std.mem.concat(arena, u8, &.{ brief, j.messages[last].content });
        if (!@import("context.zig").fitsUser(wire, j.budget)) return error.ContextTooLarge;
        const messages = try arena.dupe(provider.Message, j.messages);
        messages[last].content = wire;
        j.messages = messages;
    }
    j.supervisor = try j.io.concurrent(supervise, .{j});
    return j;
}

pub fn sent(j: *Job, first: usize, end: usize, bytes: usize) void {
    j.mutex.lockUncancelable(j.io);
    defer j.mutex.unlock(j.io);
    j.requests[j.sent_count] = .{
        .first = first,
        .end = end,
        .body_bytes = bytes,
        .model = j.model,
        .destination = j.destination_label,
        .tools = j.tools,
        .compacted_results = if (j.compacted == 0) null else j.compacted,
    };
    j.sent_count += 1;
    j.updated.set(j.io);
}

pub fn reportUsage(j: *Job, usage: provider.Usage) void {
    j.mutex.lockUncancelable(j.io);
    defer j.mutex.unlock(j.io);
    j.requests[j.sent_count - 1].usage = usage;
}

pub fn append(j: *Job, text: []const u8) !void {
    if (j.tools) try j.round_text.appendSlice(j.allocator, text);
    try j.mutex.lock(j.io);
    defer j.mutex.unlock(j.io);
    if (j.stop.isSet()) return error.Canceled;
    try j.pending.appendSlice(j.allocator, text);
    j.updated.set(j.io);
}

pub fn ask(j: *Job, prompt: agent.Approval) !bool {
    try j.mutex.lock(j.io);
    j.decision.reset();
    j.prompt = prompt;
    j.updated.set(j.io);
    j.mutex.unlock(j.io);
    try j.decision.wait(j.io);
    return j.approved;
}

pub fn publish(j: *Job, assistant: provider.Message, result: provider.Message) !void {
    j.mutex.lockUncancelable(j.io);
    if (j.checkpoint_pairs) j.checkpoint_done.reset();
    j.pairs[j.published] = assistant;
    j.pairs[j.published + 1] = result;
    j.published += 2;
    j.pending.clearRetainingCapacity();
    j.updated.set(j.io);
    j.mutex.unlock(j.io);
    // Only the persistent headless host asks for this barrier. Never wait under the mutex.
    if (j.checkpoint_pairs) try j.checkpoint_done.wait(j.io);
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
    j.wake.set(j.io);
}

pub fn destroy(j: *Job) void {
    j.allocator.free(j.destination_label);
    j.pending.deinit(j.allocator);
    j.builder.deinit(j.allocator);
    j.round_text.deinit(j.allocator);
    j.network.wipeSnapshot();
    j.arena.deinit();
    j.allocator.free(j.model);
    j.allocator.destroy(j);
}
