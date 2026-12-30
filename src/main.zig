const std = @import("std");
const nanoui = @import("nanoui");
const Workbench = @import("ui/workbench.zig");

pub const panic = nanoui.panic;
pub const std_options = nanoui.std_options;
pub const std_options_debug_threaded_io = nanoui.std_options_debug_threaded_io;

pub fn main(init: nanoui.Init) u8 {
    run(init) catch |err| nanoui.panic.call(@errorName(err), null);
    return 0;
}

fn shouldTerminate(ctx: ?*anyopaque) bool {
    const state: *Workbench = @ptrCast(@alignCast(ctx orelse return true));
    return state.files.editor.canClose() and state.settings.canClose();
}

fn shouldClose(ctx: *anyopaque, _: *nanoui.Window) bool {
    return shouldTerminate(ctx);
}

fn run(init: nanoui.Init) !void {
    const app = try nanoui.App.create(init, .{ .name = "Tanit" });
    defer app.destroy();
    const env = if (nanoui.Init == std.process.Init.Minimal) init.environ else init.minimal.environ;
    var vars = try env.createMap(app.gpa);
    defer vars.deinit();
    const config = @import("config.zig");
    const path = try config.location(app.gpa, &vars);
    defer app.gpa.free(path);
    var invalid = false;
    const catalog = config.load(app.gpa, app.io, path, &vars) catch |err| blk: {
        if (err == error.OutOfMemory) return err;
        invalid = true;
        break :blk config.Catalog{ .active = try config.Profile.init(app.gpa, "", "", "") };
    };
    var state: Workbench = .{ .allocator = app.gpa, .environ = &vars, .command_env = .fromMap(&vars), .files = .{ .system_root = vars.get("SystemRoot") }, .settings = .{
        .catalog = catalog,
        .path = path,
        .from_env = vars.get("TANIT_ENDPOINT") != null or vars.get("TANIT_MODEL") != null,
    } };
    defer state.deinit();
    app.options.ctx = &state;
    app.options.should_terminate = shouldTerminate;
    defer {
        app.options.should_terminate = null;
        app.options.ctx = null;
    }
    @import("i18n.zig").select(@import("i18n.zig").detect(&vars));
    state.restore(app.io) catch |err| {
        if (err == error.OutOfMemory) return err;
        state.storage_warning = if (err == error.WouldBlock) "其他窗口正在使用会话文件，本窗口不会保存对话。" else "无法读取本地会话，本次不会保存或覆盖原文件。";
    };
    if (state.threads.items.len == 0) try state.start(.{ .allocator = app.gpa, .io = app.io, .config = catalog.active.provider() });
    if (vars.get("TANIT_MODEL")) |model| state.composer.model.set(model) else state.restoreModel();
    if (invalid) {
        state.settings.show(.endpoint);
        state.settings.failed = true;
        state.settings.load_failed = true;
        state.settings.notice = "无法读取设置，请修复原文件并重启。已暂停保存设置。";
    }
    _ = try app.newWindow(.{
        .title = "Tanit",
        .should_close = .{ .ctx = &state, .func = shouldClose },
        .title_bar = .hidden,
        .backdrop = .auto,
        .icon = @embedFile("window-icon"),
        .width = 1160,
        .height = 760,
        .min_width = 380,
        .min_height = 400,
        .content = .{ .view = .init(&state, Workbench.view) },
    });
    try app.run();
    state.shutdown() catch |err| std.log.err("Unable to persist sessions on exit: {t}", .{err});
}

test "deleting selected draft lines consumes one separator without trimming other lines" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    const draft = &state.threads.items[0].draft;
    draft.focus();
    window.settle(1);
    window.typeText("第一行\n第二行");
    window.textOps(&.{.{ .select = .{ .anchor = draft.text().len, .caret = "第一行\n".len } }});
    window.textOps(&.{.{ .command = .delete_backward }});
    try std.testing.expectEqualStrings("第一行", draft.text());
    window.typeText("继续");
    try std.testing.expectEqualStrings("第一行继续", draft.text());
    window.typeText("\n中间\n\n末尾");
    window.textOps(&.{.{ .select = .{ .anchor = "第一行继续\n".len, .caret = "第一行继续\n中间".len } }});
    window.key(.delete);
    try std.testing.expectEqualStrings("第一行继续\n\n末尾", draft.text());
    window.textOps(&.{.{ .select = .{ .anchor = 0, .caret = "第一行".len } }});
    window.key(.backspace);
    try std.testing.expectEqualStrings("继续\n\n末尾", draft.text());
    window.textOps(&.{.{ .select = .{ .anchor = 0, .caret = "继续".len } }});
    window.key(.backspace);
    try std.testing.expectEqualStrings("\n末尾", draft.text());
}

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
    for ([_][]const u8{ "输入消息", "搜索对话" }) |label| {
        const field = window.findText(label) orelse return error.MissingInput;
        window.moveTo(field.x + 4, field.y + field.h / 2);
        const hot = c.hot;
        try std.testing.expect(c.cursor_text);
        // Match mouseMoved's same-control path: no new view frame.
        c.input.mouse.x += 3;
        c.updateHot();
        if (hot != c.hot or c.wants_moves) window.frame() else c.cursor_text = c.pointerOverText();
        try std.testing.expect(c.cursor == .text or (c.cursor == null and c.cursor_text));
        window.moveTo(900, 130);
        try std.testing.expect(c.cursor != .text and !c.cursor_text);
    }
}

test "timeline selection copies rendered words and full reply copies original Markdown" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    const chat = &state.threads.items[0].chat;
    const markdown = "**Tanit** 示例\n```zig\nconst answer = 42;\n```";
    try chat.history.ensureUnusedCapacity(a, 2);
    chat.history.appendAssumeCapacity(.{ .role = .user, .content = try a.dupe(u8, "给出示例") });
    chat.history.appendAssumeCapacity(.{ .role = .assistant, .content = try a.dupe(u8, markdown) });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    window.settle(1);
    const reply = window.findText("Tanit 示例\nconst answer = 42;") orelse return error.MissingReply;
    window.doubleClick(reply.x + 8, reply.y + 8);
    window.settle(0.1);
    window.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("Tanit", window.clipboard.items);
    try window.clickText("复制回复");
    try std.testing.expectEqualStrings(markdown, window.clipboard.items);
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
    try window.clickText("OpenAI");
    try window.clickText("高级选项");
    window.settle(0.3);
    try std.testing.expect(window.hasText("模型支持工具调用"));
    for ([_]f32{ 1160, 380, 600 }) |width| {
        window.resize(width, 760);
        window.settle(0.3);
        const notice = window.findText("测试连接会发送独立请求，可能计费。已有对话仍使用原连接。") orelse return error.MissingCostNotice;
        const probe = window.findText("测试连接") orelse return error.MissingProbe;
        const save = window.findText("保存配置") orelse return error.MissingSave;
        try std.testing.expect(notice.x >= 0 and notice.y + notice.h <= 760 and save.x + save.w <= width);
        try std.testing.expect(notice.y + notice.h <= probe.y or notice.x + notice.w <= probe.x);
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
    try window.clickText("Chat Completions");
    window.settle(0.3);
    try window.clickText("返回对话");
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

test "selecting a saved model keeps the draft and provider default" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "first", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.settings.catalog.active.addModel(a, "second");
    state.composer.model.set(profile.model);
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    state.threads.items[0].draft.set("保留草稿");
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    window.settle(1);
    try window.clickText("first");
    window.settle(0.2);
    try window.clickText("second");
    window.settle(0.2);
    try std.testing.expect(!state.composer.open);
    try std.testing.expectEqualStrings("second", state.composer.model.text());
    try std.testing.expectEqualStrings("first", state.settings.catalog.active.model);
    try std.testing.expectEqualStrings("保留草稿", state.threads.items[0].draft.text());
    try window.clickText("second");
    window.settle(0.2);
    try std.testing.expect(state.composer.open);
    try window.clickText("设置");
    window.settle(0.2);
    try std.testing.expect(!state.composer.open and !state.settings.visible);
}

test "candidate confirmation is separate from either send shortcut" {
    try checkSendShortcut(false, false);
    try checkSendShortcut(true, false);
    try checkSendShortcut(true, true);
}

fn checkSendShortcut(modified: bool, ctrl: bool) !void {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    state.send_modified = modified;
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 760, .height = 600 });
    defer window.deinit();
    const draft = &state.threads.items[0].draft;
    draft.focus();
    window.settle(1);
    window.textOps(&.{.{ .set_marked = .{ .text = "nihao", .sel_start = 5, .sel_len = 0 } }});
    window.textOps(&.{ .{ .insert = "你好" }, .{ .command = .insert_newline } });
    window.settle(0.1);
    try std.testing.expectEqualStrings("你好", draft.text());
    // Without a configured endpoint a submit opens settings, never a network request.
    try std.testing.expect(!state.settings.visible and !state.composer.configure);
    if (modified) {
        window.textOps(&.{.{ .command = .insert_newline }});
        window.typeText("第二行");
        window.key(.enter);
        window.typeText("第三行");
        try std.testing.expectEqualStrings("你好\n第二行\n第三行", draft.text());
        try std.testing.expect(!state.settings.visible and !state.composer.configure);
        window.setMods(.{ .cmd = !ctrl, .ctrl = ctrl });
    }
    window.key(.enter);
    window.settle(0.1);
    try std.testing.expect(state.settings.visible);
    try std.testing.expectEqualStrings(if (modified) "你好\n第二行\n第三行" else "你好", draft.text());
}

test "old sessions keep defaults and preference-only changes survive restart" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const path = try std.fs.path.join(a, &.{ root, "settings.json" });
    defer a.free(path);
    try tmp.dir.writeFile(io, .{ .sub_path = "sessions.json", .data =
        \\{"active":0,"follow":true,"threads":[{"messages":[],"draft":"草稿","interrupted":false}]}
    });
    for (0..2) |pass| {
        const profile = try @import("config.zig").Profile.init(a, "", "", "");
        var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = path } };
        defer state.deinit();
        try state.restore(io);
        try std.testing.expectEqualStrings("草稿", state.threads.items[0].draft.text());
        if (pass == 0) {
            try std.testing.expect(state.reading_size == 15 and !state.send_modified);
            state.reading_size = 17;
            try std.testing.expect(try state.store.?.tick(&state));
            state.reading_size = 15;
            state.send_modified = true;
            try std.testing.expect(try state.store.?.tick(&state));
            state.reading_size = 17;
            state.appearance = true;
            state.settings.follow = false;
            try state.shutdown();
        } else {
            try std.testing.expect(state.reading_size == 17 and state.send_modified);
            try std.testing.expect(state.appearance == true and !state.settings.follow);
        }
    }
}

test "reading older turns across a resize preserves the draft and allows returning to the latest reply" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    const t = state.threads.items[0];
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
    try std.testing.expect(window.hasText("回复 53") and !window.hasText("回复 1"));
    try window.clickText("更早消息");
    window.settle(0.2);
    try std.testing.expect(window.hasText("回复 29") and !window.hasText("回复 53"));
    window.resize(420, 580);
    window.settle(0.2);
    try window.clickText("更早消息");
    window.settle(0.2);
    try std.testing.expect(window.hasText("回复 1"));
    try window.clickText("较新消息");
    window.settle(0.2);
    try std.testing.expect(window.hasText("回复 29"));
    state.settings.follow = false;
    try window.clickText("回到最新");
    window.settle(0.2);
    const last = window.findText("回复 53") orelse return error.MissingReply;
    try std.testing.expect(last.y > 0 and last.y < 580 and !window.hasText("回到底部"));
    try std.testing.expectEqualStrings("未发送的草稿", t.draft.text());
    try std.testing.expectEqual(106, t.chat.history.items.len);
}

test "a growing long reply keeps the reading position until explicitly following again" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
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
    window.settle(0.5);
    const bottom = window.findText("复制回复").?.y;
    try std.testing.expect(bottom > 0 and bottom < 720);
    const initial = window.findText(prompt).?.y;
    window.scroll(600, 300, 380);
    window.settle(0.2);
    try std.testing.expect(window.hasText("回到底部"));
    const before = window.findText(prompt).?.y;
    try std.testing.expectApproxEqAbs(initial + 380, before, 1);
    for (0..20) |_| try t.chat.reply.appendSlice(a, line);
    window.settle(0.2);
    try std.testing.expectApproxEqAbs(before, window.findText(prompt).?.y, 1);
    try std.testing.expect(window.shortcut(.{ .key = 'j', .shift = true, .cmd = true }));
    window.settle(0.2);
    try t.chat.reply.appendSlice(a, line);
    window.settle(0.2);
    try std.testing.expectApproxEqAbs(bottom, window.findText("复制回复").?.y, 1);
    try std.testing.expect(!window.hasText("回到底部"));
    try std.testing.expectEqualStrings("草稿不变", t.draft.text());
}

test "new chat reuses an unsent launcher thread instead of multiplying empty threads" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    window.settle(1);

    // Launcher with a draft (and/or project): clicking 新建对话 must stay on the launcher, not spawn duplicates.
    state.threads.items[0].draft.set("尚未发送的草稿");
    window.settle(0.1);
    try window.clickText("新建对话");
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 1), state.threads.items.len);
    try std.testing.expectEqualStrings("尚未发送的草稿", state.threads.items[0].draft.text());

    // Once a thread has sent messages, 新建对话 creates one launcher thread and subsequent clicks reuse it.
    try state.threads.items[0].chat.history.append(a, .{ .role = .user, .content = try a.dupe(u8, "第一条消息") });
    window.settle(0.1);
    try window.clickText("新建对话");
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 2), state.threads.items.len);
    try std.testing.expectEqual(@as(usize, 1), state.active);

    // Adding a draft on the new launcher thread and clicking 新建对话 from either thread reuses that launcher.
    state.threads.items[1].draft.set("第二条草稿");
    window.settle(0.1);
    try window.clickText("新建对话");
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 2), state.threads.items.len);

    try window.clickText("第一条消息");
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 0), state.active);
    try window.clickText("新建对话");
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 2), state.threads.items.len);
    try std.testing.expectEqual(@as(usize, 1), state.active);
    try std.testing.expectEqualStrings("第二条草稿", state.threads.items[1].draft.text());
}

test "sidebar searches the full first line even when the title is clipped" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    const thread = state.threads.items[0];
    try thread.chat.history.append(a, .{
        .role = .user,
        .content = try a.dupe(u8, "请检查供应商切换时历史对话的模型绑定以及网络设置变更后的恢复情况 CASE-42\n仅正文"),
    });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    state.search.set("仅正文");
    window.settle(0.3);
    try std.testing.expect(window.hasText("没有匹配的对话"));
    state.search.set("case-42");
    window.settle(0.3);
    try std.testing.expect(!window.hasText("没有匹配的对话"));
}

test "workflow panel switches runtime tabs without losing the draft and yields to files" {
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
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = io, .config = profile.provider(), .project = try a.dupe(u8, root) });
    state.threads.items[0].draft.set("保留草稿");
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.1);
    try window.clickText("工作流");
    window.settle(0.2);
    try std.testing.expect(state.runtime_panel.owner == state.threads.items[0].id);
    try window.clickText("溢出时压缩工具结果");
    window.settle(0.1);
    try std.testing.expect(state.threads.items[0].runtime.compact_results);
    for ([_][]const u8{ "技能", "MCP", "后台任务", "工作区变更" }) |tab| {
        try window.clickText(tab);
        window.settle(0.2);
    }
    try std.testing.expectEqualStrings("保留草稿", state.threads.items[0].draft.text());
    try window.clickText("文件");
    window.settle(0.2);
    try std.testing.expect(state.runtime_panel.owner == null);
    try std.testing.expect(state.files.owner == state.threads.items[0].id);
}

test "recovery bar appears only for resumable outcomes on the matching endpoint" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    const profile = try @import("config.zig").Profile.init(a, "http://127.0.0.1:1/v1/chat/completions", "m", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = io, .config = profile.provider() });
    const t = state.threads.items[0];
    t.chat.origin = t.chat.destination();
    try t.chat.history.append(a, .{ .role = .user, .content = try a.dupe(u8, "任务") });
    try t.chat.history.append(a, .{ .role = .assistant, .content = try a.dupe(u8, "半截回复") });
    try t.chat.outcomes.append(a, .{ .end = 2, .kind = .stopped });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.1);
    try std.testing.expect(window.hasText("继续任务"));
    try std.testing.expect(window.hasText("紧凑续做"));
    t.chat.outcomes.items[0].kind = .complete;
    window.settle(0.1);
    try std.testing.expect(!window.hasText("继续任务"));
    t.chat.outcomes.items[0].kind = .stopped;
    t.chat.origin = @splat(0);
    window.settle(0.1);
    try std.testing.expect(!window.hasText("继续任务"));
}

test "approval card renders scoped read, MCP and background process actions" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    const runtime = @import("runtime.zig");
    const tools = @import("core/tools.zig");
    const profile = try @import("config.zig").Profile.init(a, "http://127.0.0.1:1/v1/chat/completions", "m", "");
    var chat: runtime.Chat = .{
        .allocator = a,
        .io = io,
        .config = profile.provider(),
        .project = try a.dupe(u8, "/tmp/demo"),
    };
    defer {
        chat.deinit();
        profile.deinit(a);
    }
    var ctrl = runtime.Controller.init(a, io, chat.project, null, .{});
    defer ctrl.deinit(&chat);
    const Turn = runtime.Turn;
    const dummy_model = try a.dupe(u8, "m");
    var dummy_runner: Turn.Runner = .{
        .turn = .{
            .chat = &chat,
            .policy = .{},
            .project = chat.project,
            .model = dummy_model,
            .session = null,
            .permissions = &ctrl.permissions,
            .skills = &ctrl.skills,
            .guidance = "",
            .service = null,
            .template = "",
            .capacity = null,
            .tracking = &ctrl.tracking,
        },
        .model_copy = dummy_model,
        .previous_turns = 0,
        .turn_ms = null,
        .task_ms = null,
        .timeout_ms = null,
        .cursor = .{ .io = io, .start = .now(io, .awake), .next = 0, .request_start = 0 },
        .last_history_len = 0,
    };
    defer {
        dummy_runner.deinit();
        ctrl.runner = null;
    }
    const cases = [_]struct { req: tools.Request, want: []const u8, task_grant: bool }{
        .{ .req = .{ .kind = .read, .path = "a.txt" }, .want = "允许一次", .task_grant = true },
        .{ .req = .{ .kind = .command, .external = .{ .name = "lookup", .arguments = "{}" } }, .want = "确认调用", .task_grant = false },
        .{ .req = .{ .kind = .command, .script = "sleep 1", .process = .start }, .want = "确认后台操作", .task_grant = false },
    };
    for (cases, 1..) |case, round| {
        dummy_runner.approval = .{ .request = case.req, .round = round, .id = "id" };
        ctrl.runner = dummy_runner;
        const View = struct {
            chat: *runtime.Chat,
            ctrl: *runtime.Controller,
            fn draw(self: *@This(), c: *nanoui.ui.Context) void {
                const p = @import("ui/theme.zig").apply(c, false);
                @import("ui/project.zig").approval(c, p, self.chat, self.ctrl);
            }
        };
        var state: View = .{ .chat = &chat, .ctrl = &ctrl };
        var window: nanoui.ui.Tester = undefined;
        try window.init(a, .init(&state, View.draw), .{ .width = 760, .height = 400 });
        defer window.deinit();
        window.settle(0.1);
        try std.testing.expect(window.hasText(case.want));
        try std.testing.expectEqual(case.task_grant, window.hasText("本任务允许"));
        ctrl.runner = null;
    }
}
