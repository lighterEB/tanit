//! Host-agnostic Tanit runtime shared by the CLI and desktop hosts.
pub const paths = @import("core/paths.zig");
pub const Chat = @import("core/chat.zig");
pub const config = @import("config.zig");
pub const credentials = @import("core/credentials.zig");
pub const permissions = @import("core/permissions.zig");
pub const profiles = @import("core/profiles.zig");
pub const model_policy = @import("core/model_policy.zig");
pub const templates = @import("core/templates.zig");
pub const guidance = @import("core/guidance.zig");

pub const Delegation = @import("runtime/delegation.zig");
pub const Agents = @import("runtime/agents.zig");
pub const Brief = @import("runtime/brief.zig");
pub const Changes = @import("runtime/changes.zig");
pub const Controller = @import("runtime/controller.zig");
pub const Handoff = @import("runtime/handoff.zig");
pub const Mcp = @import("runtime/mcp.zig");
pub const Recovery = @import("runtime/recovery.zig");
pub const Session = @import("runtime/session.zig");
pub const Skills = @import("runtime/skills.zig");
pub const Store = @import("runtime/store.zig");
pub const Turn = @import("runtime/turn.zig");
pub const Workflow = @import("runtime/workflow.zig");

test {
    _ = paths;
    _ = credentials;
    _ = permissions;
    _ = profiles;
    _ = model_policy;
    _ = templates;
    _ = guidance;
    _ = @import("core/skills.zig");
    _ = @import("core/changes.zig");
    _ = @import("core/mcp.zig");
    _ = Agents;
    _ = Brief;
    _ = Changes;
    _ = Controller;
    _ = Handoff;
    _ = Mcp;
    _ = Recovery;
    _ = Session;
    _ = Skills;
    _ = Store;
    _ = Turn;
    _ = Workflow;
}
