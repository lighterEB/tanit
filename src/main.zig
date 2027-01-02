const std = @import("std");
const i18n = @import("i18n.zig");
const nanoui = @import("nanoui");
const Workbench = @import("ui/workbench.zig");

pub const panic = nanoui.panic;
pub const std_options = nanoui.std_options;
pub const std_options_debug_threaded_io = nanoui.std_options_debug_threaded_io;

pub fn main(init: nanoui.Init) u8 {
    if (@import("core/js_worker.zig").dispatch(if (nanoui.Init == std.process.Init.Minimal) init.args else init.minimal.args)) |status| return status;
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
    state.system_locale = @import("i18n.zig").detect(&vars);
    state.restore(app.io) catch |err| {
        if (err == error.OutOfMemory) return err;
        state.storage_warning = if (err == error.WouldBlock) i18n.Key.session_locked else i18n.Key.session_unreadable;
    };
    if (state.threads.items.len == 0) try state.start(.{ .allocator = app.gpa, .io = app.io, .config = catalog.active.provider() });
    if (vars.get("TANIT_MODEL")) |model| state.composer.model.set(model) else state.restoreModel();
    if (invalid) {
        state.settings.show(.endpoint);
        state.settings.failed = true;
        state.settings.load_failed = true;
        state.settings.notice = i18n.Key.settings_unreadable;
    }
    var desktop = nanoui.ui.View.init(&state, Workbench.view);
    desktop.after_frame = Workbench.afterFrame;
    state.window = try app.newWindow(.{
        .title = "Tanit",
        .should_close = .{ .ctx = &state, .func = shouldClose },
        .title_bar = .hidden,
        .backdrop = .blur,
        .backdrop_tint = .{ .opacity = 0.84 },
        .icon = @embedFile("window-icon"),
        .width = 1160,
        .height = 760,
        .min_width = 380,
        .min_height = 400,
        .content = .{ .view = desktop },
    });
    try app.run();
    state.shutdown() catch |err| std.log.err("Unable to persist sessions on exit: {t}", .{err});
}

test {
    if (@import("desktop_test_options").ui_playback) _ = @import("ui_playback.zig");
    _ = @import("ui/reply.zig");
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

test "language picker switches the open workbench without rewriting a draft" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .system_locale = .zh_cn, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    defer i18n.select(.zh_cn);
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    const languageLabel = @import("ui/settings.zig").languageLabel;
    const thread = state.threads.items[0];
    thread.draft.set("草稿 · keep me");
    state.settings.show(.appearance);
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    for ([_]f32{ 1160, 380 }) |width| {
        window.resize(width, 760);
        window.settle(0.3);
        for ([_]i18n.Key{ .dark, .light, .system }, [_]?bool{ true, false, null }) |key, mode| {
            try clickControl(&window, i18n.tr(key));
            window.settle(0.2);
            try std.testing.expect(state.appearance == mode);
        }
        try window.clickText(languageLabel(.auto));
        window.settle(0.3);
        try std.testing.expect(window.hasText(languageLabel(.en)));
        window.key(.escape);
        window.settle(0.3);
        try std.testing.expect(state.settings.visible and !state.settings.language_picker.open);
        try window.clickText(languageLabel(.auto));
        window.settle(0.3);
        try window.clickText(languageLabel(.en));
        window.settle(0.3);
        try std.testing.expect(state.language == .en and window.hasText(i18n.text(.en, .v6_sec_appearance)) and !window.hasText(i18n.text(.zh_cn, .v6_sec_appearance)));
        try window.clickText(languageLabel(.en));
        window.settle(0.3);
        try window.clickText(languageLabel(.zh_cn));
        window.settle(0.3);
        try std.testing.expect(state.language == .zh_cn and window.hasText(i18n.text(.zh_cn, .v6_sec_appearance)));
        try window.clickText(languageLabel(.zh_cn));
        window.settle(0.3);
        try window.clickText(languageLabel(.auto));
        window.settle(0.3);
        try std.testing.expect(state.language == .auto and state.settings.page == .appearance);
        try std.testing.expectEqualStrings("草稿 · keep me", thread.draft.text());
        try std.testing.expect(thread.chat.sent_requests.items.len == 0 and state.settings.saving == null);
    }
}

test "selecting a saved model keeps the draft and provider default" {
    const a = std.testing.allocator;
    const initial = try @import("config.zig").Profile.init(a, "http://127.0.0.1:1/v1/chat/completions", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = initial }, .path = "" } };
    defer state.deinit();
    const profile = &state.settings.catalog.active;
    try profile.setModelSpecs(a, &.{
        .{ .id = "first", .thinking = true, .think_map = .{ .mode = .effort, .high = "high" } },
        .{ .id = "second" },
    });
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    state.restoreModel();
    state.threads.items[0].draft.set("保留草稿");
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    window.settle(1);
    try clickControl(&window, i18n.tr(.choose_model));
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.reasoning_high));
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].chat.config.reasoning == .high);
    try clickControl(&window, "second");
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].chat.config.reasoning == null);
    try std.testing.expect(!state.composer.open);
    try std.testing.expectEqualStrings("second", state.composer.model.text());
    try std.testing.expectEqualStrings("first", state.settings.catalog.active.model);
    try std.testing.expectEqualStrings("保留草稿", state.threads.items[0].draft.text());
    try clickControl(&window, i18n.tr(.choose_model));
    window.settle(0.2);
    try std.testing.expect(state.composer.open);
    try clickControl(&window, i18n.tr(.settings));
    window.settle(0.2);
    try std.testing.expect(!state.composer.open and !state.settings.visible);
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider(), .project = try a.dupe(u8, "other") });
    state.restoreModel();
    window.settle(0.2);
    try std.testing.expectEqualStrings("first", state.composer.model.text());
    try clickControl(&window, "保留草稿");
    window.settle(0.2);
    try std.testing.expectEqualStrings("second", state.composer.model.text());
    try std.testing.expectEqualStrings("保留草稿", state.threads.items[state.active].draft.text());
}

test "multi-provider picker hides unready providers, switches directly and tracks dynamic thinking and fast" {
    const a = std.testing.allocator;
    const config = @import("config.zig");
    var p1 = try config.Profile.init(a, "https://api.openai.com/v1/chat/completions", "gpt-5.4", "sk-openai");
    p1.name = try a.dupe(u8, "OpenAI");
    p1.bearer = true;
    try p1.setModelSpecs(a, &.{
        .{
            .id = "gpt-5.4",
            .tools = true,
            .web_search = true,
            .fast = true,
            .thinking = true,
            .context_k = 200,
            .max_out_k = 32,
            .think_map = .{ .mode = .effort, .low = "low", .medium = "medium", .high = "high", .xhigh = "ultra" },
        },
        .{ .id = "gpt-4.1-mini", .fast = true, .thinking = false, .context_k = 128 },
    });
    var p2 = try config.Profile.init(a, "https://cpa.example.com/v1/chat/completions", "deepseek-r1", "sk-cpa");
    p2.name = try a.dupe(u8, "cpa");
    p2.bearer = true;
    try p2.setModelSpecs(a, &.{
        .{
            .id = "deepseek-r1",
            .thinking = true,
            .context_k = 128,
            .think_map = .{ .mode = .effort, .medium = "medium", .high = "high" },
        },
    });
    var p3 = try config.Profile.init(a, "https://api.anthropic.com/v1/messages", "claude-sonnet-4", "");
    p3.name = try a.dupe(u8, "Anthropic");
    p3.protocol = .anthropic;
    p3.bearer = true;
    try p3.setModelSpecs(a, &.{
        .{ .id = "claude-sonnet-4", .thinking = true, .context_k = 200 },
    });
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = p1 }, .path = "" } };
    defer state.deinit();
    try state.settings.catalog.others.appendSlice(a, &.{ p2, p3 });
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = p1.provider() });
    state.restoreModel();
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.5);
    // Open model picker: OpenAI + cpa visible, Anthropic (missing key) hidden.
    try clickControl(&window, i18n.tr(.choose_model));
    window.settle(0.3);
    try std.testing.expect(window.hasText("OpenAI") and window.hasText("cpa"));
    try std.testing.expect(!window.hasText("Anthropic") and !window.hasText("claude-sonnet-4"));
    try std.testing.expect(window.hasText(i18n.tr(.reasoning_xhigh)));
    try clickControl(&window, i18n.tr(.reasoning_xhigh));
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].chat.config.reasoning == .xhigh);
    try std.testing.expectEqualStrings("ultra", state.threads.items[0].chat.config.reasoning_value);
    // Toggle Fast mode.
    try clickControl(&window, i18n.tr(.v6_fast_mode));
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].fast and state.threads.items[0].chat.config.fast);
    // Directly switch to cpa's deepseek-r1 (3-stop slider: off, medium, high; no fast).
    try clickControl(&window, "deepseek-r1");
    window.settle(0.3);
    try std.testing.expectEqualStrings("https://cpa.example.com/v1/chat/completions", state.threads.items[0].chat.config.endpoint);
    try std.testing.expect(!state.threads.items[0].fast);
    try std.testing.expect(state.threads.items[0].chat.config.reasoning == null);
    try clickControl(&window, i18n.tr(.choose_model));
    window.settle(0.3);
    try std.testing.expect(window.hasText(i18n.tr(.reasoning_medium)) and window.hasText(i18n.tr(.reasoning_high)));
    try std.testing.expect(!window.hasText(i18n.tr(.reasoning_low)) and !window.hasText(i18n.tr(.reasoning_xhigh)));
    window.key(.escape);
    window.settle(0.2);
    const thread = state.threads.items[0];
    thread.chat.origin = thread.chat.destination();
    try thread.chat.history.append(a, .{ .role = .user, .content = try a.dupe(u8, "history") });
    try thread.chat.outcomes.append(a, .{ .end = 1, .kind = .stopped });
    thread.draft.set("draft");
    window.settle(0.2);
    for ([_]bool{ false, true }) |approve| {
        try clickControl(&window, i18n.tr(.choose_model));
        window.settle(0.2);
        try clickControl(&window, "gpt-5.4");
        window.settle(0.2);
        try std.testing.expectEqualStrings(p2.endpoint, thread.chat.config.endpoint);
        try window.clickText(i18n.tr(if (approve) .switch_connection else .cancel));
        window.settle(0.2);
        try std.testing.expectEqualStrings(if (approve) p1.endpoint else p2.endpoint, thread.chat.config.endpoint);
        try std.testing.expectEqualStrings("draft", thread.draft.text());
        try std.testing.expectEqualStrings("history", thread.chat.history.items[0].content);
        try std.testing.expect(thread.runtime.canResume(&thread.chat));
    }
    // Opening provider details must not expose activation actions.
    state.settings.show(.endpoint);
    window.settle(0.3);
    try window.clickText("OpenAI");
    window.settle(0.3);
    try std.testing.expect(!window.hasText(i18n.tr(.set_active)) and !window.hasText(i18n.tr(.set_default)));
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
            state.language = .en;
            state.appearance = true;
            state.settings.follow = false;
            try state.shutdown();
        } else {
            try std.testing.expect(state.reading_size == 17 and state.send_modified);
            try std.testing.expect(state.appearance == true and !state.settings.follow and state.language == .en);
        }
    }
}

test "new chat preserves drafts in the sidebar and reuses only empty launchers" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    window.settle(1);

    try clickControl(&window, i18n.tr(.new_chat));
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 1), state.threads.items.len);
    try std.testing.expect(window.ctx.focus == state.threads.items[0].draft.last_id);
    state.threads.items[0].draft.set("尚未发送的草稿");
    window.settle(0.1);
    try clickControl(&window, i18n.tr(.new_chat));
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 2), state.threads.items.len);
    try std.testing.expectEqualStrings("", state.threads.items[state.active].draft.text());
    try clickControl(&window, "尚未发送的草稿");
    window.settle(0.1);
    try std.testing.expectEqualStrings("尚未发送的草稿", state.threads.items[state.active].draft.text());
    state.threads.items[0].draft.clear();
    try state.threads.items[0].chat.history.append(a, .{ .role = .user, .content = try a.dupe(u8, "第一条消息") });
    window.settle(0.1);
    try clickControl(&window, i18n.tr(.new_chat));
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 2), state.threads.items.len);
    try std.testing.expectEqual(@as(usize, 1), state.active);

    // Repeated clicks reuse the blank launcher.
    try clickControl(&window, i18n.tr(.new_chat));
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 2), state.threads.items.len);

    try clickControl(&window, "第一条消息");
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 0), state.active);
    try clickControl(&window, i18n.tr(.new_chat));
    window.settle(0.1);
    try std.testing.expectEqual(@as(usize, 2), state.threads.items.len);
    try std.testing.expectEqual(@as(usize, 1), state.active);
    try std.testing.expectEqualStrings("", state.threads.items[1].draft.text());
}

test "search panel finds clipped titles and message bodies without changing drafts" {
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
    thread.draft.set("draft");
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.search_chats));
    window.settle(0.2);
    try std.testing.expect(window.hasText(i18n.tr(.search_folder)));
    try clickControl(&window, i18n.tr(.chats));
    state.search.set("absent-token");
    window.settle(0.3);
    try std.testing.expect(window.hasText(i18n.tr(.no_chats)));
    state.search.set("仅正文");
    window.settle(0.3);
    try std.testing.expect(!window.hasText(i18n.tr(.no_chats)));
    state.search.set("case-42");
    window.settle(0.3);
    try std.testing.expect(!window.hasText(i18n.tr(.no_chats)));
    window.key(.enter);
    window.settle(0.2);
    try std.testing.expect(!state.search_visible);
    try std.testing.expectEqualStrings("draft", thread.draft.text());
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
    try std.testing.expect(window.hasText(i18n.text(.zh_cn, .resume_task)));
    try std.testing.expect(!window.hasText(i18n.text(.zh_cn, .resume_new)));
    state.language = .en;
    window.settle(0.2);
    try std.testing.expect(window.hasText(i18n.text(.en, .resume_task)));
    t.chat.outcomes.items[0].kind = .context_limit;
    window.settle(0.1);
    try std.testing.expect(window.hasText(i18n.text(.en, .resume_new)) and !window.hasText(i18n.text(.en, .resume_task)));
    t.chat.outcomes.items[0].kind = .stopped;
    try std.testing.expect(window.hasText("半截回复") and !window.hasText(i18n.text(.zh_cn, .resume_task)));
    state.language = .zh_cn;
    // Editing the only saved connection from Chat to Responses must keep the thread usable.
    const replacement = try a.dupe(u8, "http://127.0.0.1:1/v1/responses");
    a.free(state.settings.catalog.active.endpoint);
    state.settings.catalog.active.endpoint = replacement;
    state.settings.catalog.active.protocol = .responses;
    state.restoreModel();
    window.settle(0.2);
    try std.testing.expect(t.chat.config.protocol == .responses and !t.chat.changedEndpoint());
    try std.testing.expect(window.hasText(i18n.tr(.resume_task)));
    try std.testing.expectEqualStrings("半截回复", t.chat.history.items[1].content);
    t.chat.outcomes.items[0].kind = .complete;
    window.settle(0.1);
    try std.testing.expect(!window.hasText(i18n.text(.zh_cn, .resume_task)));
    t.chat.outcomes.items[0].kind = .stopped;
    t.chat.origin = @splat(0);
    window.settle(0.1);
    try std.testing.expect(!window.hasText(i18n.text(.zh_cn, .resume_task)));
    t.chat.origin = t.chat.destination();
    t.chat.outcomes.items[0].kind = .context_limit;
    window.settle(0.2);
    try window.clickText(i18n.tr(.resume_new));
    window.settle(0.2);
    try std.testing.expectEqual(2, state.threads.items.len);
    const next = state.threads.items[state.active];
    try std.testing.expect(next.chat.history.items.len == 0 and next.chat.job == null);
    try std.testing.expect(std.mem.find(u8, next.draft.text(), "任务") != null);
    try std.testing.expect(std.mem.find(u8, next.draft.text(), "半截回复") == null);
    try std.testing.expectEqualStrings("半截回复", t.chat.history.items[1].content);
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
    defer i18n.select(.zh_cn);
    i18n.select(.zh_cn);
    const cases = [_]struct { req: tools.Request, want: i18n.Key }{
        .{ .req = .{ .kind = .read, .path = "a.txt" }, .want = .allow_once },
        .{ .req = .{ .kind = .command, .external = .{ .name = "lookup", .arguments = "{}" } }, .want = .confirm_call },
        .{ .req = .{ .kind = .command, .script = "sleep 1", .process = .start }, .want = .confirm_job },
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
        try std.testing.expect(window.hasText(i18n.tr(case.want)) and window.hasText(i18n.tr(.deny)));
        try std.testing.expect(!window.hasText(i18n.tr(.allow_task)));
        i18n.select(.en);
        window.resize(380, 480);
        window.settle(0.2);
        const expected = i18n.tr(case.want);
        const action = window.findText(expected) orelse return error.MissingApproval;
        try std.testing.expect(action.x >= 0 and action.x + action.w <= window.ctx.size.w);
        try std.testing.expect(!window.hasText(i18n.tr(.allow_task)));
        try std.testing.expect(window.hasText(i18n.tr(.deny)));
        i18n.select(.zh_cn);
        ctrl.runner = null;
    }
}

pub fn clickControl(window: *nanoui.ui.Tester, label: []const u8) !void {
    for (window.ctx.a11y_items.items) |item| {
        if (!item.enabled or !std.mem.eql(u8, item.label, label)) continue;
        const rect = window.ctx.nodes.items[item.node_index].rect;
        window.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
        return;
    }
    return error.ControlNotFound;
}

test "composer menu filters prompts, preserves canceled input and never sends on selection" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    const t = state.threads.items[0];
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.3);
    t.draft.focus();
    window.settle(0.2);
    window.typeText("@");
    window.settle(0.2);
    try std.testing.expect(state.composer.open);
    window.key(.escape);
    window.settle(0.2);
    try std.testing.expect(!state.composer.open);
    try std.testing.expectEqualStrings("@", t.draft.text());
    window.key(.backspace);
    window.typeText("/");
    window.settle(0.2);
    window.typeText(i18n.tr(.review_code));
    window.settle(0.2);
    try std.testing.expect(window.hasText(i18n.tr(.review_code)) and !window.hasText(i18n.tr(.debug_build)));
    window.key(.enter);
    window.settle(0.2);
    try std.testing.expectEqualStrings(i18n.tr(.review_prompt), t.draft.text());
    try std.testing.expect(t.chat.history.items.len == 0 and !state.settings.visible and !state.composer.open);
}

test "workspace groups collapse and keep project and standalone drafts separate" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider(), .project = try a.dupe(u8, "alpha") });
    const first = state.threads.items[0];
    try first.chat.history.append(a, .{ .role = .user, .content = try a.dupe(u8, "project question") });
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    state.threads.items[1].draft.set("standalone draft");
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.2);
    try clickControl(&window, "alpha");
    window.settle(0.2);
    try std.testing.expect(!window.hasText("project question"));
    try clickControl(&window, i18n.tr(.new_in_workspace));
    window.settle(0.2);
    try std.testing.expect(window.hasText("project question"));
    const local = state.threads.items[state.active];
    try std.testing.expectEqualStrings("alpha", local.chat.project);
    try std.testing.expect(local.draft.text().len == 0 and local.runtime.permissions.entries.items.len == 0);
    local.draft.set("local draft");
    try clickControl(&window, "standalone draft");
    window.settle(0.2);
    try std.testing.expectEqualStrings("standalone draft", state.threads.items[state.active].draft.text());
    try clickControl(&window, i18n.tr(.new_in_workspace));
    window.settle(0.2);
    try std.testing.expectEqualStrings("local draft", state.threads.items[state.active].draft.text());
    try std.testing.expectEqual(@as(usize, 3), state.threads.items.len);
}
