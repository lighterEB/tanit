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
    return state.files.editor.canClose();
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
    var state: Workbench = .{ .allocator = app.gpa, .command_env = .fromMap(&vars), .files = .{ .system_root = vars.get("SystemRoot") }, .settings = .{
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
    state.restore(app.io) catch |err| {
        if (err == error.OutOfMemory) return err;
        state.storage_warning = if (err == error.WouldBlock) "其他窗口正在使用会话文件，本窗口不会保存对话。" else "无法读取本地会话，本次不会保存或覆盖原文件。";
    };
    if (state.threads.items.len == 0) try state.start(.{ .allocator = app.gpa, .io = app.io, .config = catalog.active.provider() });
    state.composer.model.set(catalog.active.model);
    if (invalid) {
        state.settings.show(.endpoint);
        state.settings.failed = true;
        state.settings.notice = "无法读取设置文件，请检查配置后重新保存。";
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

test "candidate confirmation does not submit the draft but a subsequent Return does" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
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
    window.key(.enter);
    window.settle(0.1);
    try std.testing.expect(state.settings.visible);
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
