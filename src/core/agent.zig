const std = @import("std");
const provider = @import("provider.zig");
const tools = @import("tools.zig");
const Call = @import("calls.zig").Call;
const Message = provider.Message;

pub const max_calls = 4;
pub const hard_max_calls = 16; // CLI operation budget.
pub const Approval = struct { request: tools.Request, round: usize, id: []const u8 };
pub const Verification = enum { missing, passed, failed, stale };

// Compare normalized requests and actual results, including short A/B/C cycles.
// Payloads are borrowed from the turn arena. A successful write resets the window.
const Progress = struct {
    const Sample = struct {
        request: tools.Request,
        result: tools.Result,

        fn same(a: Sample, b: Sample) bool {
            return a.result.status == b.result.status and a.request.eql(b.request) and
                std.mem.eql(u8, a.result.text, b.result.text);
        }
    };
    recent: [15]Sample = undefined,
    len: usize = 0,

    fn observe(self: *Progress, req: tools.Request, result: tools.Result, running: bool) usize {
        if (result.status == .success and (req.kind == .edit or req.kind == .create or
            (running and (req.process == .wait or req.process == .status or req.process == .output))))
        {
            self.len = 0;
            return 0;
        }
        if (self.len == self.recent.len) {
            std.mem.copyForwards(Sample, self.recent[0 .. self.len - 1], self.recent[1..]);
            self.len -= 1;
        }
        self.recent[self.len] = .{ .request = req, .result = result };
        self.len += 1;
        for (1..4) |period| {
            var matched: usize = 0;
            while (matched + period < self.len) : (matched += 1) {
                const i = self.len - 1 - matched;
                if (!self.recent[i].same(self.recent[i - period])) break;
            }
            const cycles = 1 + matched / period;
            if (cycles >= 3) return cycles;
        }
        return 0;
    }
};

// The request task owns the transcript. Only complete pairs are published to the UI.
pub fn run(j: anytype) !void {
    const arena = j.arena.allocator();
    const builder = @import("context/builder.zig");
    if (j.compact_history) {
        j.messages = try builder.compact(arena, j.messages.len - 1, j.messages);
    } else if (j.compact_results and j.task_start == null and j.messages.len > 1) {
        const selected = try builder.fitHistory(arena, j.messages, j.messages.len - 1, j.budget, null);
        j.compact_history = selected.ptr != j.messages.ptr;
        j.messages = selected;
    }
    const offset = if (j.handoff) j.messages.len - 1 else 0;
    var window = try @import("context.zig").Window.init(j.messages[offset..], j.budget);
    window.start += offset;
    const initial = window.start;
    if (!j.vision) for (j.messages[initial..]) |m| {
        if (m.image != null) return error.ImageUnsupported;
    };
    var transcript: std.ArrayList(Message) = .empty;
    var excerpts = std.heap.ArenaAllocator.init(j.allocator);
    defer excerpts.deinit();
    var round: usize = 0;
    var context: tools.Context = .{
        .env = j.command_env,
        .web = .{ .settings = j.network, .endpoint = j.search_endpoint },
        .command_timeout = j.command_timeout,
        .manager = j.manager,
        .mcp = j.mcp,
        .task_id = j.task_id,
    };
    var failures: std.ArrayList(tools.Request) = .empty;
    const automatic = j.max_tool_calls == null;
    const max_operations = j.max_tool_calls orelse std.math.maxInt(usize);
    var progress: Progress = .{};
    var corrected = false;
    const search = @import("native_search.zig");
    var route = search.route(j);
    var preflight: usize = 0;
    if (route != .none and (j.task_operations orelse 1) != 0 and (j.max_requests orelse 1) != 0) {
        if (search.requested(j.user_input) or route == .search_chat) {
            const action = try search.approval(j, route, j.user_input);
            if (!try j.ask(.{ .request = .{ .kind = .web, .web = action }, .round = 1, .id = "native_search" })) return error.ToolDenied;
            preflight = 1;
            j.search_query = action.text;
            j.native_search = route;
        }
    }
    while (true) {
        try j.io.checkCancel();
        if (j.stop.isSet()) return error.Canceled;
        if (j.task_start) |start| if (window.start > start) return error.ContextTooLarge;
        if (j.max_requests) |limit| if (j.requests.items.len >= limit) return error.RequestLimit;
        const selected = if (round == 0) j.messages[initial..] else transcript.items[window.start - initial ..];
        if (j.remaining_output) |remaining| {
            if (remaining == 0) return error.OutputBudgetExceeded;
            j.max_output_tokens = @min(j.max_output_tokens orelse remaining, remaining);
        }
        // Leave a final response round after the last permitted operation.
        if (round + preflight >= max_operations and round != 0) {
            j.tools = false;
        }
        j.check_prefix = automatic or (!j.tools and round != 0);
        try j.reserve(0);
        var rejected = false;
        var fallback: [1]Call = undefined;
        var response = provider.stream(j.io, j.allocator, j.uri, j.key, j.model, selected, window.start, j) catch |err| blk: {
            if (err != error.NativeSearchUnsupported and !(err == error.EmptyResponse and j.native_search != .none and !j.searched)) return err;
            rejected = true;
            break :blk null;
        };
        try j.finishPrefix();
        if (!rejected) if (j.remaining_output) |remaining| {
            const usage = j.requests.last().?.usage orelse return error.OutputUsageMissing;
            const spent = usage.completion_tokens orelse return error.OutputUsageMissing;
            if (spent > j.max_output_tokens.?) return error.OutputBudgetExceeded;
            j.remaining_output = remaining - @as(u32, @intCast(spent));
        };
        if (j.native_search != .none) {
            if (j.searched) j.confirmSearch();
            if (j.search_query) |query| {
                if (!j.searched and response == null) {
                    j.round_text.clearRetainingCapacity();
                    j.native_search = .none;
                    route = .none;
                    if (query.len == 0 or query.len > 512 or std.mem.findAny(u8, query, "\r\n\x00") != null) return error.NativeSearchUnsupported;
                    fallback[0] = try search.fallbackCall(arena, query, j.requests.items.len);
                    response = &fallback;
                } else try j.flushSearch();
                j.search_flushed = 0;
                j.search_query = null;
            } else if (rejected) return error.NativeSearchUnsupported;
        }
        const batch_calls = response orelse {
            if (j.require_repro) return error.ReproductionRequired;
            if (j.verification) |state| switch (state) {
                .passed => {},
                .failed => return error.CheckFailed,
                .missing, .stale => return error.CheckRequired,
            };
            return;
        };
        if (j.remaining_output == 0) return error.OutputBudgetExceeded;
        const count = batch_calls.len;
        if (round != 0 and round + preflight >= max_operations) return error.ToolLimit;
        if (!j.tools) return error.ToolsDisabled;
        if (count > max_operations -| (round + preflight)) return error.ToolLimit;
        if (j.task_operations) |limit| if (round + preflight + count > limit) return error.TaskOperationLimit;
        if (j.read_once != null and count > 1) return error.ToolLimit;
        if (round == 0) try transcript.appendSlice(arena, selected);
        try transcript.ensureUnusedCapacity(arena, count * 2);
        try j.reserve(count);
        for (batch_calls) |call| {
            for (transcript.items[j.messages.len - initial ..]) |message| {
                if (message.tool_call_id) |id| if (std.mem.eql(u8, id, call.id)) return error.DuplicateCall;
            }
        }
        const initial_catalog = tools.Catalog.fromSink(j) orelse return error.ToolsDisabled;
        // A read_files call spends one approval per path. Validate the entire
        // response before the first side effect, then recheck live availability.
        var requests: [@import("calls.zig").limit]?tools.Request = undefined;
        var operations: usize = 0;
        var invalid_batch = false;
        for (batch_calls, 0..) |call, index| {
            const operation_request: ?tools.Request = initial_catalog.invocation(arena, call, j.required_check) catch |err| switch (err) {
                error.OutOfMemory, error.UnknownTool, error.InvalidPath, error.ReproductionRequired, error.ToolDenied => return err,
                else => blk: {
                    const variant = @import("tools/registry.zig").Variant.lookup(call.function.name) orelse return error.UnknownTool;
                    if (!initial_catalog.available(variant)) return error.ToolDenied;
                    if (corrected or j.read_once != null or j.require_repro or j.checkpoint_pairs or j.task_operations != null) {
                        j.expected_tool = tools.signature(call.function.name);
                        return error.InvalidToolCall;
                    }
                    corrected = true;
                    invalid_batch = true;
                    break :blk null;
                },
            };
            requests[index] = operation_request;
            operations += if (operation_request) |req| if (req.batch) |batch| batch.count else @as(usize, 1) else 1;
        }
        if (operations > max_operations -| (round + preflight)) return error.ToolLimit;
        if (j.task_operations) |limit| if (round + preflight + operations > limit) return error.TaskOperationLimit;
        if (j.native_search != .none and j.searched) route = .none;
        j.native_search = .none;
        for (batch_calls, 0..) |call, call_index| {
            try j.io.checkCancel();
            if (j.stop.isSet()) return error.Canceled;
            if (round + preflight >= max_operations) return error.ToolLimit;
            if (j.task_operations) |limit| if (round + preflight >= limit) return error.TaskOperationLimit;
            const catalog = if (call_index == 0) initial_catalog else tools.Catalog.fromSink(j) orelse return error.ToolsDisabled;
            const operation_request = requests[call_index];
            if (call_index != 0) if (operation_request) |req| {
                const variant = @import("tools/registry.zig").Variant.lookup(call.function.name) orelse return error.UnknownTool;
                try catalog.validateRequest(variant, req, j.required_check);
            };
            var approved = true;
            const output: tools.Result = result_block: {
                var req = operation_request orelse {
                    round += 1;
                    break :result_block .{ .status = .failed, .invalid_arguments = true, .text = try arena.print("No action was performed. Correct the argument names and types for {s} using its schema.", .{tools.signature(call.function.name).?}) };
                };
                if (req.web) |*action| {
                    if (action.search and route != .none and round + 1 + preflight < max_operations) {
                        action.* = try search.approval(j, route, action.text);
                    } else {
                        action.destination = context.web.destination(action.*);
                        action.fallback = action.search and std.mem.startsWith(u8, call.id, "call_tanit_search_");
                        action.public_lookup = action.isExplicit(j.user_input);
                    }
                }
                for (failures.items) |failed| {
                    if (failed.eql(req)) return error.RepeatedToolFailure;
                }
                const cost = if (req.batch) |batch| batch.count else 1;
                if (j.task_operations) |limit| if (round + cost + preflight > limit) return error.TaskOperationLimit;
                if (cost > max_operations -| (round + preflight)) return error.ToolLimit;
                for (0..cost) |index| {
                    round += 1;
                    const operation = if (req.batch) |batch|
                        tools.Request{ .kind = .read, .path = batch.paths[index] }
                    else
                        req;
                    if (!try j.ask(.{ .request = operation, .round = round + preflight, .id = call.id })) {
                        approved = false;
                        break;
                    }
                    if (j.stop.isSet()) return error.Canceled;
                }
                if (j.stop.isSet()) return error.Canceled;
                const checking = if (j.required_check) |check| req.kind == .command and req.process == null and req.external == null and
                    req.program == null and std.mem.eql(u8, req.script, check) else false;
                const concurrent_write = checking and j.manager != null and j.manager.?.active();
                if (approved) j.phase.store(.tool_execution, .monotonic);
                if (approved and j.create_chat_dir and req.js == null and req.kind != .clock and req.web == null and req.external == null) {
                    try @import("workspace.zig").ensureChatDir(j.io, j.project);
                    j.create_chat_dir = false;
                }
                if (approved and req.web != null and req.web.?.native) {
                    j.native_search = route;
                    j.search_query = req.web.?.text;
                    break :result_block .{ .status = .success, .text = "Built-in web search authorized for this response. Use it now. No results have been retrieved yet." };
                }
                const outcome = if (approved) context.execute(req, j.io, arena, j.project) catch |err| switch (err) {
                    error.Canceled => tools.Result{ .status = .canceled, .text = "操作已中断，请检查项目中的实际变更。" },
                    else => return err,
                } else tools.Result{ .status = .denied, .text = "用户拒绝了本次操作，未执行工具。" };
                if (outcome.status == .failed) {
                    if (req.web) |action| {
                        if (outcome.web_failure) |reason| switch (reason) {
                            .proxy => j.web_enabled = false,
                            .dns, .address, .connection, .timeout, .limited, .access => if (action.search) {
                                j.search_unavailable = true;
                            },
                            else => {},
                        };
                    }
                    // Avoid blindly replaying a failed side effect. Read-only failures
                    // on the desktop can recover if the resource changes.
                    if (!automatic or req.kind == .command or req.kind == .edit or req.kind == .create)
                        try failures.append(arena, req);
                } else failures.clearRetainingCapacity();
                if (req.kind == .read and !req.directory and outcome.status == .success) j.files_read += cost;
                if (j.required_check != null) {
                    if (checking and approved) {
                        j.verification = if (outcome.status != .success) .failed else if (concurrent_write) .stale else .passed;
                    } else if (approved and j.verification == .passed and
                        (req.kind == .command or req.kind == .edit or req.kind == .create))
                    {
                        j.verification = .stale;
                    }
                }
                break :result_block outcome;
            };
            j.phase.store(.tool_result, .monotonic);
            if (output.status == .failed) j.tool_failures += 1;
            const assistant = try (Message{
                .role = .assistant,
                .content = j.round_text.items,
                .tool_calls = &[_]Call{call},
            }).clone(arena);
            const result = Message{
                .role = .tool,
                .tool_call_id = assistant.tool_calls.?[0].id,
                .content = try std.json.Stringify.valueAlloc(arena, output, .{ .emit_null_optional_fields = false }),
            };
            try j.publish(assistant, result);
            if (j.read_once != null) j.tools = false;
            j.round_text.clearRetainingCapacity();
            if (!approved) return error.ToolDenied;
            if (output.status == .canceled) return error.Canceled;
            if (output.uncertain == true) return error.UnconfirmedOperation;
            if (j.require_repro) {
                if (!context.exited_one) return error.ReproductionRequired;
                j.require_repro = false;
            }
            if (j.read_once != null and output.status == .failed) return error.ReadFailed;
            var outgoing = result;
            if (automatic) if (operation_request) |req| {
                const running = output.status == .success and req.process_id != null and j.manager != null and
                    try j.manager.?.isRunning(j.task_id, req.process_id.?);
                const repeats = progress.observe(req, output, running);
                if (repeats >= 5) return error.NoProgress;
                if (repeats == 3) {
                    var notice = output;
                    notice.text = try arena.print("{s}\n[Tanit] This sequence returned identical results three times. Change approach or answer from the evidence already collected.", .{output.text});
                    outgoing.content = try std.json.Stringify.valueAlloc(arena, notice, .{ .emit_null_optional_fields = false });
                }
            };
            transcript.appendAssumeCapacity(assistant);
            transcript.appendAssumeCapacity(outgoing);
            window.extend(j.messages, &.{ assistant, outgoing }) catch |err| {
                if (!j.compact_results) return err;
                const pairs = transcript.items[j.messages.len - initial ..];
                const originals = j.pairs.items;
                _ = excerpts.reset(.retain_capacity);
                j.compacted = try @import("context.zig").rebalance(excerpts.allocator(), &window, j.messages, originals, pairs);
            };
        }
        if (automatic and !invalid_batch) corrected = false;
        j.builder.deinit(j.allocator);
        j.builder = .{};
    }
}
