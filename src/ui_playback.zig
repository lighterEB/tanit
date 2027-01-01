//! Layout and navigation playback for focused desktop review.
const std = @import("std");
const i18n = @import("i18n.zig");
const nanoui = @import("nanoui");
const Workbench = @import("ui/workbench.zig");

const clickControl = @import("main.zig").clickControl;

test "macOS keeps the I-beam while moving inside an editor and releases it on exit" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    window.settle(1);
    const c = &window.ctx;
    for ([_]*nanoui.ui.TextBuffer{ &state.threads.items[0].draft, &state.search }) |buffer| {
        if (buffer == &state.search) {
            try clickControl(&window, i18n.tr(.search_chats));
            window.settle(0.2);
        }
        const field = c.rects.get(buffer.last_id) orelse return error.MissingInput;
        window.moveTo(field.x + 4, field.y + field.h / 2);
        const hot = c.hot;
        try std.testing.expect(c.cursor_text);
        // Match mouseMoved's same-control path: no new view frame.
        c.input.mouse.x += 3;
        c.updateHot();
        if (hot != c.hot or c.wants_moves) window.frame() else c.cursor_text = c.pointerOverText();
        try std.testing.expect(c.cursor == .text or (c.cursor == null and c.cursor_text));
        window.moveTo(12, 130);
        try std.testing.expect(c.cursor != .text and !c.cursor_text);
    }
}

test "timeline selection copies rendered words and full reply copies original Markdown" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    state.language = .zh_cn;
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    const chat = &state.threads.items[0].chat;
    const markdown = "**Tanit** 示例\n```zig\nconst answer = 42;\n```";
    const Message = @import("core/provider.zig").Message;
    const records = [_]Message{
        .{ .role = .user, .content = "给出示例" },
        .{ .role = .assistant, .content = "", .tool_calls = &.{.{ .id = "a", .function = .{ .name = "get_current_time", .arguments = "{}" } }} },
        .{ .role = .tool, .tool_call_id = "a", .content = "{\"status\":\"success\",\"text\":\"12:34\"}" },
        .{ .role = .assistant, .content = markdown, .summary = "示例摘要" },
    };
    try chat.history.ensureUnusedCapacity(a, records.len);
    for (records[0..3]) |record| chat.history.appendAssumeCapacity(try record.clone(a));
    try chat.reply.appendSlice(a, "正在输出正文");
    try chat.summary.appendSlice(a, "示例摘要");
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    window.settle(1);
    try std.testing.expect(!hasControl(&window, i18n.tr(.feed_clock)) and !window.hasText("示例摘要"));
    try std.testing.expect(window.hasText("正在输出正文"));
    try clickControl(&window, i18n.tr(.summary_label));
    window.settle(0.1);
    try std.testing.expect(window.hasText("示例摘要") and !window.hasText("12:34"));
    try clickControl(&window, i18n.tr(.feed_clock));
    window.settle(0.1);
    try std.testing.expect(window.hasText("12:34"));
    try clickControl(&window, i18n.tr(.summary_label));
    window.settle(0.1);
    try std.testing.expect(!hasControl(&window, i18n.tr(.feed_clock)) and !window.hasText("12:34"));
    chat.reply.clearRetainingCapacity();
    chat.summary.clearRetainingCapacity();
    chat.history.appendAssumeCapacity(try records[3].clone(a));
    try chat.outcomes.append(a, .{ .end = records.len, .kind = .complete, .task = .{ .elapsed_ms = 251000, .requests = 2, .operations = 1 } });
    window.settle(0.2);
    const reply = window.findText("Tanit 示例") orelse return error.MissingReply;
    window.doubleClick(reply.x + 8, reply.y + 8);
    window.settle(0.1);
    window.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("Tanit", window.clipboard.items);
    try clickControl(&window, i18n.tr(.copied_markdown));
    try std.testing.expectEqualStrings(markdown, window.clipboard.items);
    window.settle(0.2);
    const duration = window.findText("用时 4分钟 11秒") orelse return error.MissingDuration;
    try std.testing.expect(duration.y < window.findText("Tanit 示例").?.y and !window.hasText("示例摘要"));
    try std.testing.expect(!hasControl(&window, i18n.tr(.feed_clock)) and !window.hasText("12:34"));
    try clickControl(&window, "用时 4分钟 11秒");
    window.settle(0.1);
    try std.testing.expect(window.hasText("示例摘要") and window.hasText("模型请求 2 次 · 工具调用 1 次"));
    try clickControl(&window, i18n.tr(.feed_clock));
    window.settle(0.1);
    try std.testing.expect(window.hasText("12:34"));
    try clickControl(&window, "用时 4分钟 11秒");
    window.settle(0.1);
    try std.testing.expect(!hasControl(&window, i18n.tr(.feed_clock)) and !window.hasText("12:34") and window.hasText("Tanit 示例"));
}

test "provider form reserves the scrollbar rail and only shows protocols on demand" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    state.settings.show(.endpoint);
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.5);
    try std.testing.expect(window.hasText(i18n.tr(.v6_configured)) and !window.hasText(i18n.tr(.v6_api_url)));
    try clickControl(&window, i18n.tr(.add_provider));
    window.settle(0.3);
    try window.clickText("OpenAI");
    window.settle(0.3);
    try std.testing.expect(window.hasText(i18n.tr(.v6_api_url)) and !window.hasText(i18n.tr(.v6_configured)));
    try clickControl(&window, i18n.tr(.v6_adv_conn_title));
    window.settle(0.3);
    try std.testing.expect(window.hasText(i18n.tr(.request_usage)));
    try std.testing.expect(!window.hasText(i18n.tr(.set_active)) and !window.hasText(i18n.tr(.set_default)));
    for ([_]i18n.Language{ .en, .zh_cn }) |lang| {
        state.language = lang;
        for ([_]f32{ 1160, 380, 600 }) |width| {
            window.resize(width, 760);
            window.settle(0.3);
            const probe = window.findText(i18n.tr(.test_connection)) orelse return error.MissingProbe;
            const save = window.findText(i18n.tr(.save_settings)) orelse return error.MissingSave;
            try std.testing.expect(probe.x >= 0 and probe.y + probe.h <= 760 and save.x + save.w <= width);
            try std.testing.expect(probe.x + probe.w <= save.x or probe.y + probe.h <= save.y);
            try std.testing.expect(!window.hasText(i18n.tr(.probe_cost)));
            const field = window.ctx.rects.get(state.settings.url.last_id) orelse return error.MissingInput;
            var checked = false;
            for (window.ctx.nodes.items) |node| {
                if (!node.style.scroll or !node.rect.contains(.{ .x = field.x + 1, .y = field.y + 1 })) continue;
                const gap = node.rect.x + node.rect.w - field.x - field.w;
                try std.testing.expect(gap >= 14);
                checked = true;
            }
            try std.testing.expect(checked);
            try std.testing.expect(!window.hasText("Responses"));
            try window.clickText("Chat Completions");
            window.settle(0.3);
            try std.testing.expect(window.hasText("Anthropic Messages"));
            window.key(.escape);
            window.settle(0.5);
            try std.testing.expect(state.settings.visible and !window.hasText("Responses"));
        }
    }
    try window.clickText("Chat Completions");
    window.settle(0.3);
    try window.clickText(i18n.tr(.v6_back));
    window.settle(0.5);
    try std.testing.expect(state.settings.visible and !window.hasText("Responses"));
    try window.clickText("Chat Completions");
    window.settle(0.3);
    try window.clickText("Responses");
    window.settle(0.5);
    try std.testing.expect(state.settings.protocol == .responses);
    try std.testing.expect(window.hasText("POST  https://api.openai.com/v1/responses"));
    try window.clickText("Responses");
    window.settle(0.3);
    try window.hoverText("Chat Completions");
    window.settle(0.2);
    try std.testing.expect(window.shortcut(.{ .key = nanoui.ui.Shortcut.down }));
    window.settle(0.2);
    try std.testing.expect(window.shortcut(.{ .key = nanoui.ui.Shortcut.down }));
    try std.testing.expect(window.shortcut(.{ .key = nanoui.ui.Shortcut.enter }));
    window.settle(0.3);
    try std.testing.expect(state.settings.protocol == .anthropic);
    try std.testing.expect(window.hasText("POST  https://api.openai.com/v1/messages"));
}

test "reading older turns across a resize preserves the draft and allows returning to the latest reply" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "https://example.invalid/v1/chat/completions", "fixture", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    state.language = .zh_cn;
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    const t = state.threads.items[0];
    state.restoreModel();
    t.chat.origin = t.chat.destination();
    t.draft.set("未发送的草稿");
    try t.chat.history.ensureUnusedCapacity(a, 106);
    for (1..54) |n| {
        t.chat.history.appendAssumeCapacity(.{ .role = .user, .content = try a.print("问题 {d}", .{n}) });
        t.chat.history.appendAssumeCapacity(.{ .role = .assistant, .content = try a.print("回复 {d}", .{n}) });
    }
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    window.settle(1);
    for ([_][]const u8{ "first", "remove me", "last" }) |text| try t.extras.enqueue(&t.chat, &t.runtime, "fixture", text);
    t.extras.paused = true;
    window.settle(0.2);
    try clickControl(&window, i18n.fmt(&window.ctx, .queue_count, .{@as(usize, 3)}));
    window.settle(0.2);
    try clickControl(&window, i18n.fmt(&window.ctx, .queue_remove_at, .{@as(usize, 2)}));
    window.settle(0.2);
    try std.testing.expect(t.extras.paused and t.extras.pending.items.len == 2);
    try std.testing.expectEqualStrings("first", t.extras.pending.items[0]);
    try std.testing.expectEqualStrings("last", t.extras.pending.items[1]);
    try clickControl(&window, i18n.fmt(&window.ctx, .queue_count, .{@as(usize, 2)}));
    window.settle(0.2);
    try std.testing.expect(window.hasText("回复 53") and !window.hasText("回复 1"));
    try window.clickText(i18n.tr(.earlier));
    window.settle(0.2);
    try std.testing.expect(window.hasText("回复 29") and !window.hasText("回复 53"));
    window.resize(420, 580);
    window.settle(0.2);
    try window.clickText(i18n.tr(.earlier));
    window.settle(0.2);
    try std.testing.expect(window.hasText("回复 1"));
    try window.clickText(i18n.tr(.newer));
    window.settle(0.2);
    try std.testing.expect(window.hasText("回复 29"));
    state.settings.follow = false;
    try window.clickText(i18n.tr(.latest));
    window.settle(0.2);
    const last = window.findText("回复 53") orelse return error.MissingReply;
    try std.testing.expect(last.y > 0 and last.y < 580 and !hasControl(&window, i18n.tr(.to_bottom)));
    try std.testing.expectEqualStrings("未发送的草稿", t.draft.text());
    for (window.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, i18n.tr(.reading_position))) continue;
        try std.testing.expectEqualStrings("53 / 53", item.value);
        const rail = window.ctx.nodes.items[item.node_index].rect;
        const x = rail.x + rail.w / 2;
        window.moveTo(x, rail.y + rail.h / 2);
        window.settle(0.2);
        try std.testing.expect(!hasControl(&window, i18n.tr(.to_bottom)));
        window.click(x, rail.y + rail.h / 2);
        window.settle(0.2);
        try std.testing.expect(window.hasText("问题 27") and !window.hasText("回复 53"));
        window.drag(x, rail.y + rail.h / 2, x, rail.y + 2);
        window.settle(0.2);
        try std.testing.expect(window.hasText("回复 1") and !window.hasText("回复 53"));
        window.click(x, rail.y + rail.h - 2);
        window.settle(0.2);
        try std.testing.expect(window.hasText("回复 53") and !window.hasText("回复 1"));
        try std.testing.expect(!hasControl(&window, i18n.tr(.to_bottom)));
        break;
    } else return error.MissingTimelineCursor;
    try std.testing.expectEqualStrings("未发送的草稿", t.draft.text());
    try std.testing.expectEqual(106, t.chat.history.items.len);
}

test "a growing long reply keeps the reading position until explicitly following again" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    state.language = .zh_cn;
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    const t = state.threads.items[0];
    try t.chat.history.ensureUnusedCapacity(a, 1);
    const prompt = "请详细说明\n并给出示例";
    t.chat.history.appendAssumeCapacity(.{ .role = .user, .content = try a.dupe(u8, prompt) });
    const line = "这是一段持续生成的内容。\n\n";
    for (0..80) |_| try t.chat.reply.appendSlice(a, line);
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    t.draft.set("草稿不变");
    t.draft.focus();
    window.settle(1);
    const bottom = lastParagraphY(&window, "这是一段持续生成的内容。") orelse return error.MissingReply;
    try std.testing.expect(bottom > 0 and bottom < 720);
    const initial = window.findText(prompt).?.y;
    window.scroll(600, 300, 380);
    window.settle(0.2);
    try std.testing.expect(hasControl(&window, i18n.tr(.to_bottom)));
    const before = window.findText(prompt).?.y;
    try std.testing.expectApproxEqAbs(initial + 380, before, 1);
    for (0..20) |_| try t.chat.reply.appendSlice(a, line);
    window.settle(0.2);
    try std.testing.expectApproxEqAbs(before, window.findText(prompt).?.y, 1);
    try std.testing.expect(window.shortcut(.{ .key = 'j', .shift = true, .cmd = true }));
    window.settle(0.2);
    try t.chat.reply.appendSlice(a, line);
    window.settle(1);
    try std.testing.expectApproxEqAbs(bottom, lastParagraphY(&window, "这是一段持续生成的内容。") orelse return error.MissingReply, 1);
    try std.testing.expect(!hasControl(&window, i18n.tr(.to_bottom)));
    try std.testing.expectEqualStrings("草稿不变", t.draft.text());
    // A long streaming response still belongs to just one user turn.
    for (window.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, i18n.tr(.reading_position))) continue;
        try std.testing.expectEqualStrings("1 / 1", item.value);
        try clickControl(&window, i18n.tr(.reading_position));
        window.settle(0.2);
        const prompt_y = window.findText(prompt).?.y;
        try std.testing.expect(prompt_y > 0 and prompt_y < 720);
        break;
    } else return error.MissingTimelineCursor;
}

test "workspace search and extension settings preserve the draft" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const profile = try @import("config.zig").Profile.init(a, "http://127.0.0.1:1/v1/chat/completions", "m", "");
    var state: Workbench = .{
        .allocator = a,
        .command_env = .{ .home = root },
        .settings = .{ .catalog = .{ .active = profile }, .path = "" },
    };
    state.language = .zh_cn;
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = io, .config = profile.provider(), .project = try a.dupe(u8, root) });
    state.threads.items[0].draft.set("保留草稿");
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.1);
    try clickControl(&window, i18n.tr(.open_workspace));
    window.settle(0.2);
    try std.testing.expect(window.hasText(i18n.tr(.workspace_open)));
    window.drag(678, 250, 760, 250);
    window.settle(0.1);
    try std.testing.expect(state.workspace.width < 480 and state.workspace.width >= 320);
    state.threads.items[0].launch_query.set("sample");
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.find_names));
    window.settle(0.2);
    try std.testing.expect(state.workspace.active == .files);
    try std.testing.expectEqualStrings("sample", state.files.filter.text());
    for (window.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, i18n.tr(.close)) and std.mem.eql(u8, item.value, i18n.tr(.files))) {
            window.ctx.a11yPress(item.id);
            break;
        }
    } else return error.MissingFilesClose;
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.board));
    window.settle(0.2);
    try std.testing.expect(window.hasText(root));
    try clickControl(&window, i18n.tr(.board_project));
    window.settle(0.2);
    try std.testing.expect(!window.hasText(root));
    try clickControl(&window, i18n.tr(.workspace_tools));
    window.settle(0.2);
    try window.clickText(i18n.tr(.ws_browser));
    window.settle(0.2);
    try std.testing.expect(state.workspace.active == .browser);
    for ([_]@import("ui/runtime_panel.zig").Tab{ .roles, .skills, .mcp }) |tab| {
        state.composer.requested_tab = tab;
        window.settle(0.2);
        try std.testing.expect(state.settings.visible and state.settings.extensions.tab == tab);
        try std.testing.expect(state.workspace.active == .browser);
        window.key(.escape);
        window.settle(0.2);
    }
    for ([_][]const u8{ i18n.tr(.ws_terminal), i18n.tr(.workspace_review) }, 0..) |tab, i| {
        try clickControl(&window, i18n.tr(.workspace_tools));
        window.settle(0.2);
        try window.clickText(tab);
        window.settle(0.2);
        try std.testing.expect(if (i == 0) state.runtime_panel.tab == .jobs else state.runtime_panel.tab == .changes);
    }
    try std.testing.expectEqualStrings("保留草稿", state.threads.items[0].draft.text());
    for (window.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, i18n.tr(.workspace_tools))) continue;
        window.ctx.a11yPress(item.id);
        break;
    } else return error.MissingWorkspaceMenu;
    window.settle(0.2);
    try std.testing.expect(state.workspace.menu);
    try window.clickText(i18n.tr(.files));
    window.settle(0.2);
    try std.testing.expect(state.runtime_panel.owner == null);
    try std.testing.expect(state.files.owner == state.threads.items[0].id);
    window.resize(600, 480);
    window.settle(0.2);
    try std.testing.expect(state.workspace.active == .files and window.hasText(i18n.tr(.files)) and !window.hasText("保留草稿"));
    _ = window.shortcut((nanoui.ui.Shortcut{ .key = 'e', .cmd = true, .shift = true }).native());
    window.settle(0.2);
    try std.testing.expect(window.hasText("保留草稿"));
    try clickControl(&window, i18n.tr(.open_workspace));
    window.settle(0.2);
    try window.clickText(i18n.tr(.ws_browser));
    window.settle(0.2);
    try std.testing.expect(state.workspace.active == .browser);
    try std.testing.expectEqualStrings("保留草稿", state.threads.items[0].draft.text());
}

fn lastParagraphY(window: *nanoui.ui.Tester, text: []const u8) ?f32 {
    var last: ?f32 = null;
    for (window.ctx.nodes.items) |node| {
        if (node.content == .text and std.mem.eql(u8, node.content.text.str, text)) last = node.rect.y;
    }
    return last;
}

fn hasControl(window: *nanoui.ui.Tester, label: []const u8) bool {
    for (window.ctx.a11y_items.items) |item| {
        if (item.enabled and std.mem.eql(u8, item.label, label)) return true;
    }
    return false;
}

test "local project validation preserves the draft and isolates grants between roots" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "client", .default_dir);
    try tmp.dir.createDir(io, "server", .default_dir);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const base = buf[0..try tmp.dir.realPath(io, &buf)];
    const first = try std.fs.path.join(a, &.{ base, "client" });
    defer a.free(first);
    const second = try std.fs.path.join(a, &.{ base, "server" });
    defer a.free(second);
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = io, .config = profile.provider() });
    const original = state.threads.items[0];
    original.draft.set("unsent");
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.project_create));
    window.settle(0.2);
    try window.clickText(i18n.tr(.cancel));
    window.settle(0.2);
    try std.testing.expect(!state.project_form.visible and state.projects.items.items.len == 0);
    try clickControl(&window, i18n.tr(.project_create));
    window.settle(0.2);
    const form = &state.project_form;
    form.name.set("Fullstack");
    form.paths[0].set(first);
    try clickControl(&window, i18n.tr(.project_add));
    window.settle(0.2);
    for ([_][]const u8{ "relative", first, second }, 0..) |path, index| {
        form.paths[1].set(path);
        window.settle(0.2);
        try window.clickText(i18n.tr(.project_save));
        if (form.job != null) try form.done.wait(io);
        window.settle(0.2);
        if (index < 2) {
            try std.testing.expect(form.visible and state.projects.items.items.len == 0);
            try std.testing.expect(window.hasText(i18n.tr(if (index == 0) .project_invalid else .duplicate_workspace)));
        }
    }
    try std.testing.expect(!form.visible and state.projects.items.items.len == 1);
    try std.testing.expectError(error.DuplicateProject, state.projects.add(a, .{ .name = "fullstack", .roots = &.{base} }));
    const client = state.threads.items[state.active];
    try std.testing.expectEqualStrings(first, client.chat.project);
    _ = try client.runtime.permissions.add(.session, 0, .file, "a.txt");
    client.draft.set("client draft");
    window.resize(600, 480);
    window.settle(0.2);
    for (window.ctx.a11y_items.items) |item| {
        if (!item.enabled or !std.mem.eql(u8, item.value, first)) continue;
        window.ctx.a11yPress(item.id);
        break;
    } else return error.MissingProjectSelector;
    window.settle(0.2);
    try clickControl(&window, "server");
    window.settle(0.2);
    const server = state.threads.items[state.active];
    try std.testing.expectEqualStrings(second, server.chat.project);
    try std.testing.expect(server.runtime.permissions.entries.items.len == 0 and server.draft.text().len == 0);
    try std.testing.expectEqualStrings("client draft", client.draft.text());
    try std.testing.expectEqualStrings("unsent", original.draft.text());
}

test "unbound chats can open the right sidebar and launch browser without a project" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    state.language = .en;
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.3);
    try clickControl(&window, i18n.tr(.open_workspace));
    window.settle(0.3);
    try std.testing.expect(state.workspace.owner == state.threads.items[0].id and state.workspace.active == null);
    try std.testing.expect(window.hasText(i18n.tr(.ws_terminal)) and window.hasText(i18n.tr(.ws_browser)));
    try window.clickText(i18n.tr(.ws_browser));
    window.settle(0.3);
    try std.testing.expect(state.workspace.active == .browser);
    window.resize(600, 480);
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.workspace_tools));
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.board));
    window.settle(0.2);
    try std.testing.expect(window.hasText(i18n.tr(.board_empty)) and !window.hasText(i18n.tr(.board_project)));
    // Closing the active middle tab should leave the neighboring jobs view visible.
    try clickControl(&window, i18n.tr(.workspace_tools));
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.ws_terminal));
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.board));
    window.settle(0.2);
    for (window.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, i18n.tr(.close)) or !std.mem.eql(u8, item.value, i18n.tr(.board))) continue;
        window.ctx.a11yPress(item.id);
        break;
    } else return error.MissingBoardClose;
    window.settle(0.2);
    try std.testing.expect(window.hasText(i18n.tr(.allow_jobs)) and !window.hasText(i18n.tr(.board)));
}

test "clearing history removes chats and drafts while keeping providers and removing dead stubs" {
    const a = std.testing.allocator;
    const config = @import("config.zig");
    var profile = try config.Profile.init(a, "https://api.example.com/v1/chat/completions", "m1", "sk-keep");
    profile.name = try a.dupe(u8, "KeepMe");
    profile.bearer = true;
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    state.threads.items[0].draft.set("draft to clear");
    try state.threads.items[0].chat.history.append(a, .{ .role = .user, .content = try a.dupe(u8, "old message") });
    state.settings.show(.data);
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.3);
    // Dead plugin stub is gone.
    try std.testing.expect(!window.hasText("插件"));
    // Clear history with inline confirmation.
    try window.clickText(i18n.tr(.v6_clear));
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].chat.history.items.len == 1);
    try window.clickText(i18n.tr(.v6_confirm_clear));
    window.settle(0.3);
    try std.testing.expectEqual(@as(usize, 1), state.threads.items.len);
    try std.testing.expectEqual(@as(usize, 0), state.threads.items[0].chat.history.items.len);
    try std.testing.expectEqualStrings("", state.threads.items[0].draft.text());
    try std.testing.expectEqualStrings("KeepMe", state.settings.catalog.active.name);
    // About page does not leak internal toolchain details.
    try window.clickText(i18n.tr(.about));
    window.settle(0.2);
    try std.testing.expect(!window.hasText("工具链"));
    // New project dialog shows all three source categories and can save a remote project.
    window.key(.escape);
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.project_create));
    window.settle(0.2);
    try std.testing.expect(window.hasText(i18n.tr(.project_local)) and window.hasText(i18n.tr(.project_repo)) and window.hasText(i18n.tr(.project_remote)));
    try window.clickText(i18n.tr(.project_remote));
    window.settle(0.2);
    state.project_form.name.set("RemoteShop");
    state.project_form.remote_host.set("dev@10.0.0.12");
    state.project_form.paths[0].set("/srv/shop/web");
    try window.clickText(i18n.tr(.project_save));
    if (state.project_form.job != null) try state.project_form.done.wait(std.testing.io);
    window.settle(0.2);
    try std.testing.expect(!state.project_form.visible and state.projects.items.items.len == 1);
    try std.testing.expectEqual(@import("runtime/projects.zig").Source.remote, state.projects.items.items[0].source);
}

test "provider details disclose key storage and require confirmation before deletion" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const settings_path = try std.fs.path.join(a, &.{ root, "settings.json" });
    defer a.free(settings_path);
    var profile = try @import("config.zig").Profile.init(a, "https://api.example.com/v1/chat/completions", "m1", "sk-del");
    profile.name = try a.dupe(u8, "DelMe");
    profile.bearer = true;
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = settings_path } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = io, .config = profile.provider() });
    state.settings.show(.endpoint);
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.3);
    try std.testing.expect(!window.hasText(i18n.tr(.v6_provider_hint)));
    try window.clickText("DelMe");
    window.settle(0.3);
    try std.testing.expect(window.hasText(i18n.tr(.v6_auth_desc)) and !window.hasText(i18n.tr(.v6_auth_desc_session)));
    try window.clickText(i18n.tr(.delete_provider));
    window.settle(0.2);
    try std.testing.expect(window.hasText(i18n.tr(.confirm_delete)));
    try window.clickText(i18n.tr(.confirm_delete));
    if (state.settings.saving != null) try state.settings.saved.wait(io);
    window.settle(0.3);
    try std.testing.expectEqual(@as(usize, 0), state.settings.catalog.active.endpoint.len);
    try std.testing.expect(window.hasText(i18n.tr(.provider_removed)));
}

test "sidebar thread menu forks, archives and deletes chats without topbar trash" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    state.language = .zh_cn;
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    try state.threads.items[0].chat.history.append(a, .{ .role = .user, .content = try a.dupe(u8, "FirstChat") });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.3);
    var actions: usize = 0;
    for (window.ctx.a11y_items.items) |item| {
        try std.testing.expect(!std.mem.eql(u8, item.label, i18n.tr(.delete_chat)));
        if (std.mem.eql(u8, item.label, i18n.tr(.thread_actions))) actions += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), actions);
    // Fork via sidebar menu.
    try clickControl(&window, i18n.tr(.thread_actions));
    window.settle(0.2);
    try window.clickText(i18n.tr(.fork_chat));
    window.settle(0.3);
    try std.testing.expectEqual(@as(usize, 2), state.threads.items.len);
    try std.testing.expectEqualStrings("FirstChat", state.threads.items[1].chat.history.items[0].content);
    // Archive via sidebar menu.
    try clickControl(&window, i18n.tr(.thread_actions));
    window.settle(0.2);
    try window.clickText(i18n.tr(.archive_chat));
    window.settle(0.3);
    try std.testing.expect(state.threads.items[0].archived or state.threads.items[1].archived);
    try std.testing.expect(window.hasText(i18n.tr(.archived_chats)));
    // Delete via sidebar menu with confirmation.
    try window.clickText(i18n.tr(.archived_chats));
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.thread_actions));
    window.settle(0.2);
    try window.clickText(i18n.tr(.delete_chat));
    window.settle(0.2);
    try window.clickText(i18n.tr(.confirm_delete));
    window.settle(0.3);
    try std.testing.expectEqual(@as(usize, 1), state.threads.items.len);
}
