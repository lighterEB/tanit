const std = @import("std");
const agent = @import("../core/agent.zig");
const tools = @import("../core/tools.zig");
const workspace = @import("../core/workspace.zig");
const Reasoning = @import("../core/provider.zig").Reasoning;
const Options = @This();

command: enum { chat, models, skills, agents },
role: ?[]const u8 = null,
scope: ?[]const u8 = null,
service: ?[]const u8 = null,
keychain: bool = false,
user_instructions: bool = false,
template: ?[]const u8 = null,
vars: @import("../core/templates.zig").Variables = .{},
policy: ?[]const u8 = null,
role_limits: @import("../core/task.zig").Limits = .{},
role_skills: ?[]const []const u8 = null,
json: bool = false,
jsonl: bool = false,
usage: bool = false,
budget: ?u16 = null,
ask: ?tools.Enabled = null,
session: ?[]const u8 = null,
max_calls: ?usize = null,
max_requests: ?usize = null,
task: @import("../core/task.zig").Limits = .{},
command_timeout: ?u16 = null,
multi_edit: bool = false,
require_repro: bool = false,
background: bool = false,
track_changes: bool = false,
resource: ?[]const u8 = null,
max_output_tokens: ?u32 = null,
turn_output: ?u32 = null,
reasoning: ?Reasoning = null,
attachments: @import("../core/read_batch.zig") = .{},
batch_read: bool = false,
check: ?[]const u8 = null,
compact: bool = false,
with_brief: bool = false,
timeout: u16 = 90,
project: ?[]const u8 = null,
skill: ?[]const u8 = null,
instructions: bool = false,
design: bool = false,
read: ?[]const u8 = null,
prompt: ?[]const u8 = null,

pub fn parse(args: []const [:0]const u8) !Options {
    const eq = std.mem.eql;
    const command = if (args.len == 0) null else std.meta.stringToEnum(@FieldType(Options, "command"), args[0]);
    var o: Options = .{ .command = command orelse .chat };
    var i: usize = @intFromBool(command != null);
    while (i < args.len) : (i += 1) {
        const opt = args[i];
        if (eq(u8, opt, "--")) {
            if (o.prompt != null or i + 2 != args.len) return error.InvalidArguments;
            o.prompt = args[i + 1];
            break;
        } else if (eq(u8, opt, "--keychain")) {
            o.keychain = true;
        } else if (eq(u8, opt, "--user-instructions")) {
            o.user_instructions = true;
        } else if (eq(u8, opt, "--compact-results")) {
            o.compact = true;
        } else if (eq(u8, opt, "--background")) {
            o.background = true;
        } else if (eq(u8, opt, "--track-changes")) {
            o.track_changes = true;
        } else if (eq(u8, opt, "--with-brief")) {
            o.with_brief = true;
        } else if (eq(u8, opt, "--require-repro")) {
            o.require_repro = true;
        } else if (eq(u8, opt, "--multi-edit")) {
            o.multi_edit = true;
        } else if (eq(u8, opt, "--batch-read")) {
            o.batch_read = true;
        } else if (eq(u8, opt, "--json")) {
            o.json = true;
        } else if (eq(u8, opt, "--jsonl")) {
            o.jsonl = true;
        } else if (eq(u8, opt, "--include-usage")) {
            o.usage = true;
        } else if (eq(u8, opt, "--instructions")) {
            o.instructions = true;
        } else if (eq(u8, opt, "--design")) {
            o.design = true;
        } else if (std.mem.startsWith(u8, opt, "--")) {
            i += 1;
            if (i == args.len or args[i].len == 0) return error.InvalidArguments;
            try o.setValue(opt, args[i]);
        } else {
            if (o.prompt != null or std.mem.startsWith(u8, opt, "-")) return error.InvalidArguments;
            o.prompt = opt;
        }
    }
    try o.validate();
    return o;
}

fn setValue(o: *Options, opt: []const u8, value: []const u8) !void {
    const eq = std.mem.eql;
    if (eq(u8, opt, "--template")) {
        if (o.template != null) return error.InvalidArguments;
        o.template = value;
    } else if (eq(u8, opt, "--var")) {
        try o.vars.add(value);
    } else if (eq(u8, opt, "--model-policy")) {
        if (o.policy != null) return error.InvalidArguments;
        o.policy = value;
    } else if (eq(u8, opt, "--agent")) {
        if (o.role != null) return error.InvalidArguments;
        o.role = value;
    } else if (eq(u8, opt, "--mcp")) {
        if (o.service != null) return error.InvalidArguments;
        o.service = value;
    } else if (eq(u8, opt, "--instructions-for")) {
        if (o.scope != null) return error.InvalidArguments;
        if (!eq(u8, value, ".")) try workspace.validate(value);
        o.scope = value;
    } else if (eq(u8, opt, "--project")) {
        if (o.project != null) return error.InvalidArguments;
        o.project = value;
    } else if (eq(u8, opt, "--attach")) {
        try o.attachments.add(value);
    } else if (eq(u8, opt, "--reasoning-effort")) {
        if (o.reasoning != null) return error.InvalidArguments;
        o.reasoning = std.meta.stringToEnum(Reasoning, value) orelse return error.InvalidArguments;
    } else if (eq(u8, opt, "--session")) {
        if (o.session != null) return error.InvalidArguments;
        o.session = value;
    } else if (eq(u8, opt, "--skill")) {
        if (o.skill != null) return error.InvalidArguments;
        o.skill = value;
    } else if (eq(u8, opt, "--skill-resource")) {
        if (o.resource != null) return error.InvalidArguments;
        try workspace.validate(value);
        o.resource = value;
    } else if (eq(u8, opt, "--allow-read")) {
        try workspace.validate(value);
        if (o.read != null) return error.InvalidArguments;
        o.read = value;
    } else if (eq(u8, opt, "--context-kib")) {
        if (o.budget != null) return error.InvalidArguments;
        const kib = std.fmt.parseInt(u16, value, 10) catch return error.InvalidArguments;
        const choices = @import("../core/context.zig").choices;
        if (std.mem.findScalar(u16, &choices, kib) == null) return error.InvalidArguments;
        o.budget = kib;
    } else if (eq(u8, opt, "--ask-tools")) {
        if (o.ask != null) return error.InvalidArguments;
        var enabled: tools.Enabled = .empty;
        var names = std.mem.splitScalar(u8, value, ',');
        while (names.next()) |name| {
            const kind = std.meta.stringToEnum(tools.Kind, name) orelse return error.InvalidArguments;
            if (enabled.contains(kind)) return error.InvalidArguments;
            enabled.insert(kind);
        }
        o.ask = enabled;
    } else if (eq(u8, opt, "--require-check")) {
        if (o.check != null or value.len > 4096 or std.mem.trim(u8, value, " ").len == 0 or
            std.mem.findAny(u8, value, "\r\n\t") != null) return error.InvalidArguments;
        o.check = value;
    } else if (eq(u8, opt, "--turn-output-tokens")) {
        if (o.turn_output != null) return error.InvalidArguments;
        o.turn_output = std.fmt.parseInt(u32, value, 10) catch return error.InvalidArguments;
        if (o.turn_output == 0) return error.InvalidArguments;
    } else if (eq(u8, opt, "--max-output-tokens")) {
        if (o.max_output_tokens != null) return error.InvalidArguments;
        o.max_output_tokens = std.fmt.parseInt(u32, value, 10) catch return error.InvalidArguments;
        if (o.max_output_tokens == 0) return error.InvalidArguments;
    } else if (eq(u8, opt, "--command-timeout")) {
        if (o.command_timeout != null) return error.InvalidArguments;
        const seconds = std.fmt.parseInt(u16, value, 10) catch return error.InvalidArguments;
        if (seconds == 0 or seconds > 3600) return error.InvalidArguments;
        o.command_timeout = seconds;
    } else if (std.mem.startsWith(u8, opt, "--task-")) {
        const slot = if (eq(u8, opt, "--task-requests")) &o.task.requests else if (eq(u8, opt, "--task-operations"))
            &o.task.operations
        else if (eq(u8, opt, "--task-output-tokens"))
            &o.task.output
        else if (eq(u8, opt, "--task-timeout"))
            &o.task.seconds
        else
            return error.InvalidArguments;
        if (slot.* != null) return error.InvalidArguments;
        slot.* = std.fmt.parseInt(u32, value, 10) catch return error.InvalidArguments;
        if (slot.* == 0) return error.InvalidArguments;
    } else if (eq(u8, opt, "--max-requests")) {
        if (o.max_requests != null) return error.InvalidArguments;
        const n = std.fmt.parseInt(usize, value, 10) catch return error.InvalidArguments;
        if (n == 0 or n > agent.hard_max_calls + 1) return error.InvalidArguments;
        o.max_requests = n;
    } else if (eq(u8, opt, "--max-tool-calls")) {
        if (o.max_calls != null) return error.InvalidArguments;
        o.max_calls = std.fmt.parseInt(usize, value, 10) catch return error.InvalidArguments;
        if (o.max_calls.? > agent.hard_max_calls) return error.InvalidArguments;
    } else if (eq(u8, opt, "--timeout")) {
        o.timeout = std.fmt.parseInt(u16, value, 10) catch return error.InvalidArguments;
        if (o.timeout == 0 or o.timeout > 3600) return error.InvalidArguments;
    } else return error.InvalidArguments;
}

fn validate(o: *const Options) !void {
    if (o.json and o.jsonl) return error.InvalidArguments;
    if (o.ask != null and o.read != null) return error.InvalidArguments;
    if (o.with_brief and (o.command != .chat or o.session == null)) return error.InvalidArguments;
    if (o.require_repro and (o.check == null or (o.max_calls orelse agent.max_calls) < 2)) return error.InvalidArguments;
    if (o.multi_edit and (o.ask == null or !o.ask.?.contains(.edit))) return error.InvalidArguments;
    if (o.command_timeout != null and (o.ask == null or !o.ask.?.contains(.command))) return error.InvalidArguments;
    if (o.background and (o.ask == null or !o.ask.?.contains(.command) or o.max_calls == 0)) return error.InvalidArguments;
    if (o.resource != null and o.skill == null) return error.InvalidArguments;
    if (o.skill != null and o.command != .chat) return error.InvalidArguments;
    if (o.check != null) {
        if (o.ask == null or !o.ask.?.contains(.command) or o.max_calls == 0) return error.InvalidArguments;
    }
    if (o.batch_read) {
        if (o.ask == null or !o.ask.?.contains(.read) or
            (o.max_calls orelse agent.max_calls) < 2) return error.InvalidArguments;
    }
    if (o.scope != null and o.instructions) return error.InvalidArguments;
    if (o.service != null and (o.read != null or o.max_calls == 0 or o.prompt != null)) return error.InvalidArguments;
    if (o.vars.count != 0 and o.template == null) return error.InvalidTemplate;
    if (o.keychain and o.command != .chat and o.command != .models) return error.InvalidArguments;
    if ((o.template != null or o.user_instructions or o.policy != null) and o.command != .chat) return error.InvalidArguments;
    if (o.role != null and o.command != .chat) return error.InvalidArguments;
    if (o.command == .agents and o.project != null) return error.InvalidArguments;
    const uses_project = o.scope != null or o.service != null or o.instructions or o.design or o.track_changes or o.read != null or
        o.ask != null or o.attachments.count > 0;
    if (o.command != .chat) {
        if (o.jsonl or o.usage or o.budget != null or o.session != null or o.max_calls != null or
            o.max_requests != null or !std.meta.eql(o.task, @TypeOf(o.task){}) or
            o.max_output_tokens != null or o.compact or o.turn_output != null or o.check != null or
            o.reasoning != null or o.prompt != null or uses_project) return error.InvalidArguments;
    }
    if (o.command == .models and o.project != null) return error.InvalidArguments;
    if (uses_project and o.project == null) return error.MissingProject;
}
