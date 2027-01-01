//! Explicit user configuration only. A profile restricts an existing selection, never enables it.
const std = @import("std");
const i18n = @import("../i18n.zig");
const config = @import("../config.zig");
const paths = @import("../core/paths.zig");
const profiles = @import("../core/profiles.zig");
const provider = @import("../core/provider.zig");
const task = @import("../core/task.zig");
const templates = @import("../core/templates.zig");
const tools = @import("../core/tools.zig");
const workspace = @import("../core/workspace.zig");

pub const Selection = struct {
    user_instructions: bool = false,
    role: ?[]const u8 = null,
    scope: ?[]const u8 = null,
    template: ?[]const u8 = null,
    vars: templates.Variables = .{},
    policy: ?[]const u8 = null,
};

pub const Constraints = struct {
    ask: ?tools.Enabled = null,
    read: ?[]const u8 = null,
    service: ?[]const u8 = null,
    reasoning: ?provider.Reasoning = null,
    max_output_tokens: ?u32 = null,
    usage: bool = false,
};

pub const Prepared = struct {
    guidance: []const u8 = "",
    template: []const u8 = "",
    role_skills: ?[]const []const u8 = null,
    role_limits: task.Limits = .{},
    capacity: ?u32 = null,
    max_request_bytes: ?u32 = null,
};

pub fn prepare(
    io: std.Io,
    a: std.mem.Allocator,
    home: ?[]const u8,
    root: []const u8,
    profile: config.Profile,
    selection: Selection,
    constraints: *Constraints,
) !Prepared {
    var text: std.ArrayList(u8) = .empty;
    var prepared: Prepared = .{};
    if (selection.user_instructions) {
        const body = workspace.read(io, a, home orelse return error.NoUserInstructions, paths.user_instructions) catch |err| switch (err) {
            error.FileNotFound => return error.NoUserInstructions,
            else => return err,
        };
        try text.print(a, "【用户指令】\n{s}\n【结束】\n", .{body});
    }
    if (selection.role) |name| {
        const role = profiles.load(io, a, home, name, profile.model) catch |err| switch (err) {
            error.FileNotFound => return error.UnknownProfile,
            else => return err,
        };
        prepared.role_skills = role.skills;
        prepared.role_limits = role.limits;
        if (constraints.ask) |enabled| if (!enabled.subsetOf(role.tools)) return error.ProfileDenied;
        if (constraints.read != null and !role.tools.contains(.read)) return error.ProfileDenied;
        if (constraints.service != null and !role.mcp) return error.ProfileDenied;
        try text.print(a, "【角色指令：{s}】\n{s}\n【结束】\n", .{ name, role.instructions });
    }
    if (selection.scope) |dir| try text.appendSlice(a, try @import("../core/guidance.zig").render(io, a, root, dir));
    prepared.guidance = text.items;
    if (selection.policy) |name| {
        const policy = try @import("../core/model_policy.zig").load(io, a, home, name, profile);
        try policy.apply(constraints);
        prepared.capacity = policy.context_tokens;
        prepared.max_request_bytes = policy.max_request_bytes;
    }
    if (selection.template) |name| {
        prepared.template = try templates.load(io, a, home, name, selection.vars);
    }
    if (constraints.reasoning != null and !profile.protocol.supportsReasoning()) return error.UnsupportedReasoning;
    return prepared;
}

pub fn timeoutPhaseLabel(phase: []const u8) ?[]const u8 {
    const labels = .{
        .request_setup = "准备模型请求",
        .connecting = "连接模型服务",
        .awaiting_headers = "等待响应头",
        .streaming_before_text = "等待首段正文",
        .streaming_after_text = "接收后续内容",
        .tool_approval = "等待工具审批",
        .tool_execution = "执行工具",
        .tool_result = "保存工具结果",
        .completed = "结束本轮",
    };
    inline for (comptime std.meta.fieldNames(@TypeOf(labels))) |key| {
        if (std.mem.eql(u8, phase, key)) return @field(labels, key);
    }
    return null;
}

/// Canonical Simplified Chinese descriptions for shared runtime and core errors.
/// Hosts may layer host-specific hints (such as CLI flags) on top or fall back for UI copy.
pub fn describeError(err: anyerror) ?[]const u8 {
    return i18n.text(.zh_cn, errorKey(err) orelse return null);
}

pub fn errorKey(err: anyerror) ?i18n.Key {
    return switch (err) {
        error.NativeSearchUnsupported => i18n.Key.search_unavailable,
        error.ImageUnsupported => i18n.Key.image_disabled,
        error.ToolLimit => i18n.Key.err_tool_limit,
        error.RequestLimit => i18n.Key.err_request_limit,
        error.TaskOperationLimit => i18n.Key.err_task_operations,
        error.TaskRequestLimit => i18n.Key.err_task_requests,
        error.TaskOutputLimit => i18n.Key.err_task_output,
        error.TaskTimeout => i18n.Key.err_task_time,
        error.TaskUsageMissing => i18n.Key.err_task_usage,
        error.NotRepository => i18n.Key.err_not_git,
        error.GitFailed, error.NonUtf8Diff => i18n.Key.err_git,
        error.NothingToContinue => i18n.Key.err_no_task,
        error.ResumeContextMissing => i18n.Key.err_context,
        error.NoProgress => i18n.Key.no_progress,
        error.UnconfirmedOperation => i18n.Key.verify_operation,
        error.TextToolCall => i18n.Key.unexecuted_call,
        error.ModelIdleTimeout => i18n.Key.model_idle,
        error.RepeatedToolFailure => i18n.Key.err_repeated,
        error.InvalidToolCall, error.IncompleteToolCall => i18n.Key.err_arguments,
        error.UnknownTool => i18n.Key.err_tool,
        error.DuplicateCall => i18n.Key.err_duplicate,
        error.EmptyMessage => i18n.Key.err_empty,
        error.InvalidProfile, error.UnknownProfile => i18n.Key.err_profile,
        error.ProfileDisabled => i18n.Key.err_disabled,
        error.ProfileModelMismatch => i18n.Key.err_profile_model,
        error.ProfileDenied => i18n.Key.err_denied,
        error.NoGuidance => i18n.Key.err_guidance,
        error.InvalidTemplate => i18n.Key.err_template,
        error.MissingVariable => i18n.Key.err_variable,
        error.UnusedVariable => i18n.Key.err_unused,
        error.UnknownTemplate => i18n.Key.err_missing_template,
        error.NoUserInstructions => i18n.Key.err_user_instructions,
        error.SkillNotAllowed => i18n.Key.err_skill_source,
        error.UnknownSkill => i18n.Key.err_unknown_skill,
        error.AmbiguousSkill => i18n.Key.err_ambiguous,
        error.SkillDisabled => i18n.Key.err_skill_disabled,
        error.SkillLimit => i18n.Key.err_skill_limit,
        error.InvalidModelPolicy => i18n.Key.err_policy,
        error.ModelPolicyMismatch => i18n.Key.err_policy_mismatch,
        error.ModelOutputLimit => i18n.Key.err_policy_output,
        error.ModelRequestTooLarge => i18n.Key.err_request_size,
        error.ModelToolsDisabled => i18n.Key.err_policy_tools,
        error.CredentialNotFound => i18n.Key.err_credential,
        error.MissingServiceToken => i18n.Key.err_mcp_token,
        error.InvalidService => i18n.Key.err_service,
        error.ServiceDisabled => i18n.Key.err_service_disabled,
        error.ServiceConnectFailed => i18n.Key.err_service_connect,
        error.CertificateHostMismatch => i18n.Key.err_cert_host,
        error.CertificateExpired => i18n.Key.err_cert_expired,
        error.TlsCertificateNotVerified => i18n.Key.err_cert_verify,
        error.InvalidBaseline => i18n.Key.err_baseline,
        error.BinaryFile, error.FileTooBig => i18n.Key.err_binary,
        error.InvalidGrant => i18n.Key.err_grant,
        error.UnknownGrant => i18n.Key.err_unknown_grant,
        error.TooManyGrants => i18n.Key.err_grant_limit,
        error.BackgroundDisabled => i18n.Key.err_jobs_disabled,
        error.JobNotFound => i18n.Key.err_job,
        error.TooManyJobs => i18n.Key.err_jobs_limit,
        error.JobHistoryFull => i18n.Key.err_history_limit,
        error.UnsupportedReasoning => i18n.Key.err_reasoning,
        error.AttachmentFailed => i18n.Key.err_attachment,
        error.TlsInitializationFailed => i18n.Key.err_tls,
        error.Timeout => i18n.Key.err_timeout,
        error.Truncated => i18n.Key.err_truncated,
        error.OutputBudgetExceeded => i18n.Key.err_budget,
        error.OutputUsageMissing => i18n.Key.err_usage,
        error.ReproductionRequired => i18n.Key.err_repro,
        error.CheckFailed => i18n.Key.err_check_failed,
        error.CheckRequired => i18n.Key.err_check_required,
        error.ToolDenied, error.ToolsDisabled => i18n.Key.err_tool_denied,
        error.PathAlreadyExists => i18n.Key.err_exists,
        error.FileChanged => i18n.Key.err_changed,
        error.UnsafeTarget => i18n.Key.err_unsafe,
        error.InvalidPath => i18n.Key.err_path,
        error.ReadFailed => i18n.Key.err_read,
        error.AuthenticationFailed => i18n.Key.err_auth,
        error.ContextTooLarge, error.StreamTooLong => i18n.Key.err_too_large,
        else => null,
    };
}
