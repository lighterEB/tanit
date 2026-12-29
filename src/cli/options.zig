const std = @import("std");
const agent = @import("../core/agent.zig");
const tools = @import("../core/tools.zig");
const workspace = @import("../core/workspace.zig");
const Reasoning = @import("../core/provider.zig").Reasoning;
const Options = @This();

command: enum { chat, models, skills },
json: bool = false,
jsonl: bool = false,
usage: bool = false,
budget: ?u16 = null,
ask: ?tools.Enabled = null,
session: ?[]const u8 = null,
max_calls: ?usize = null,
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
        } else if (eq(u8, opt, "--compact-results")) {
            o.compact = true;
        } else if (eq(u8, opt, "--with-brief")) {
            o.with_brief = true;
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
    if (eq(u8, opt, "--project")) {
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
        o.skill = value;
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
    if (o.check != null) {
        if (o.ask == null or !o.ask.?.contains(.command) or o.max_calls == 0) return error.InvalidArguments;
    }
    if (o.batch_read) {
        if (o.ask == null or !o.ask.?.contains(.read) or
            (o.max_calls orelse agent.max_calls) < 2) return error.InvalidArguments;
    }
    const uses_project = o.instructions or o.design or o.skill != null or o.read != null or
        o.ask != null or o.attachments.count > 0;
    if (o.command != .chat) {
        if (o.jsonl or o.usage or o.budget != null or o.session != null or o.max_calls != null or
            o.max_output_tokens != null or o.compact or o.turn_output != null or o.check != null or
            o.reasoning != null or o.prompt != null or uses_project) return error.InvalidArguments;
    }
    if (o.command == .models and o.project != null) return error.InvalidArguments;
    if ((o.command == .skills or uses_project) and o.project == null) return error.MissingProject;
}
