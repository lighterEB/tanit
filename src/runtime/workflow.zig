//! Explicit user configuration only. A profile restricts an existing selection, never enables it.
const std = @import("std");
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
    return switch (err) {
        error.ToolLimit => "本轮已达到工具调用上限。",
        error.RequestLimit => "已达到本轮模型请求上限，任务已暂停。",
        error.TaskOperationLimit => "任务工具次数不足，请调整任务预算后续做。",
        error.TaskRequestLimit => "任务请求次数已用尽，请提高任务请求上限后续做。",
        error.TaskOutputLimit => "任务输出预算已用尽，请提高任务输出上限后续做。",
        error.TaskTimeout => "任务累计时间已用尽，请提高任务时间上限后续做。",
        error.TaskUsageMissing => "历史用量不完整，无法核算任务预算。请重新说明任务。",
        error.NotRepository => "项目不在 Git 仓库中。",
        error.GitFailed, error.NonUtf8Diff => "无法读取 Git 变更，请检查项目与文件编码。",
        error.NothingToContinue => "上一轮没有可继续的任务。",
        error.ResumeContextMissing => "无法完整保留上次任务，请增大发送上限或重新说明任务。",
        error.RepeatedToolFailure => "同一操作已失败，已阻止重复执行。请调整任务后继续。",
        error.InvalidToolCall, error.IncompleteToolCall => "工具参数不符合声明，请检查必填字段和类型。",
        error.UnknownTool => "模型请求了未知工具。",
        error.DuplicateCall => "模型返回了重复的工具调用。",
        error.EmptyMessage => "请输入消息。",
        error.InvalidProfile, error.UnknownProfile => "角色配置无效或不存在。",
        error.ProfileDisabled => "该角色已停用。",
        error.ProfileModelMismatch => "角色指定的模型与当前模型不一致，请核对配置。",
        error.ProfileDenied => "角色不允许所选工具或服务，请缩小启用范围。",
        error.NoGuidance => "项目根到所选目录之间没有 AGENTS.md。",
        error.InvalidTemplate => "模板或变量无效，请检查模板名称和变量。",
        error.MissingVariable => "模板缺少变量，请补充必要参数。",
        error.UnusedVariable => "存在模板未使用的变量，请核对变量名称。",
        error.UnknownTemplate => "未找到指定的用户模板。",
        error.NoUserInstructions => "未找到用户指令，请检查 ~/.config/tanit/AGENTS.md。",
        error.SkillNotAllowed => "当前角色不允许使用此来源的技能。",
        error.UnknownSkill => "未找到指定技能。",
        error.AmbiguousSkill => "请用 project:名称 或 user:名称 指定技能来源。",
        error.SkillDisabled => "该技能已禁用，请先启用。",
        error.SkillLimit => "技能数量达到上限。每轮最多选择四份技能。",
        error.InvalidModelPolicy => "模型策略无效，请检查文件及上下文与输出上限。",
        error.ModelPolicyMismatch => "策略与当前端点、协议或模型不匹配。",
        error.ModelOutputLimit => "请求的输出上限超出模型策略。",
        error.ModelRequestTooLarge => "完整请求超过模型策略的字节上限，未发送。",
        error.ModelToolsDisabled => "模型策略未允许工具调用。",
        error.KeychainUnsupported => "此系统暂不支持钥匙串。",
        error.CredentialNotFound => "钥匙串中没有当前端点、协议及模型的密钥。",
        error.KeychainAccessDenied, error.KeychainFailure => "无法访问钥匙串，请检查系统授权。",
        error.MissingServiceToken => "缺少独立的 MCP 凭据，请检查服务指定的环境变量。",
        error.InvalidService => "请检查 MCP 服务名称、地址或启动参数及工具白名单。",
        error.ServiceDisabled => "尚未选择 MCP 服务或未绑定项目。",
        error.ServiceConnectFailed => "MCP 服务连接失败，请检查地址或启动命令、协议版本和超时设置。",
        error.CertificateHostMismatch => "证书与服务主机名不匹配，请核对连接地址。",
        error.CertificateExpired => "服务证书已过期，请检查系统时间或联系服务提供方。",
        error.TlsCertificateNotVerified => "无法验证服务证书，请检查证书链和系统信任设置。",
        error.InvalidBaseline => "任务基线无效，未覆盖会话文件。",
        error.BinaryFile, error.FileTooBig => "请选择不超过 64 KiB 的 UTF-8 文本。",
        error.InvalidGrant => "授权无效。请核对路径、已启用的工具和指定检查。",
        error.UnknownGrant => "找不到该授权。",
        error.TooManyGrants => "授权已达上限，请先撤销不再使用的授权。",
        error.BackgroundDisabled => "当前未启用后台任务，请先绑定项目并开启后台任务。",
        error.JobNotFound => "找不到该后台任务。",
        error.TooManyJobs => "同时运行的后台任务已达上限（4 个）。",
        error.JobHistoryFull => "本会话后台任务记录已满（64 个）。",
        error.UnsupportedReasoning => "此协议不支持该推理强度选项。",
        error.AttachmentFailed => "附件读取失败，未发送消息。请选择项目内不超过 64 KiB 的 UTF-8 文本文件。",
        error.TlsInitializationFailed => "未能建立安全连接，请检查网络、代理和系统证书。",
        error.Timeout => "请求超时，已停止。",
        error.Truncated => "模型回复已截断，请检查输出上限与上下文长度。",
        error.OutputBudgetExceeded => "本轮输出预算已用尽或服务返回的用量超过上限，已停止。",
        error.OutputUsageMissing => "服务未返回输出用量，无法核算本轮预算，已停止。",
        error.ReproductionRequired => "首步必须执行指定检查并确认退出码为 1，本轮未继续修改。",
        error.CheckFailed => "指定检查未通过，请查看执行结果。",
        error.CheckRequired => "尚未通过指定检查，或检查后又进行了修改。",
        error.ToolDenied, error.ToolsDisabled => "工具调用不在本次授权范围内。",
        error.PathAlreadyExists => "目标文件已存在，请换一个名称。",
        error.FileChanged => "文件已被修改，请重新读取后再保存。",
        error.UnsafeTarget => "无法安全写入，请检查目标文件及上级目录是否为链接。",
        error.InvalidPath => "文件路径无效，请检查相对路径和目录范围。",
        error.ReadFailed => "未能读取已授权的文件，请检查路径、权限和文件大小。",
        error.ParallelCalls => "本次只允许一个工具调用，未执行并行请求。",
        error.AuthenticationFailed => "认证失败，请检查密钥与模型权限。",
        error.ContextTooLarge, error.StreamTooLong => "内容超过本次请求上限。",
        else => null,
    };
}
