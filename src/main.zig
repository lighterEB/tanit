const std = @import("std");
const i18n = @import("i18n.zig");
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
    var use_keychain = @import("core/credentials.zig").Credential.isSupported() and vars.get("TANIT_NO_KEYCHAIN") == null;
    if (use_keychain) {
        var args_arena = std.heap.ArenaAllocator.init(app.gpa);
        defer args_arena.deinit();
        const raw_args = if (nanoui.Init == std.process.Init.Minimal) init.args else init.minimal.args;
        if (raw_args.toSlice(args_arena.allocator())) |slice| {
            for (slice) |arg| {
                if (std.mem.startsWith(u8, arg, "--nanoui-snapshot") or
                    std.mem.startsWith(u8, arg, "--nanoui-script") or
                    std.mem.startsWith(u8, arg, "--nanoui-play"))
                {
                    use_keychain = false;
                    break;
                }
            }
        } else |_| {}
    }
    var invalid = false;
    var catalog = config.load(app.gpa, app.io, path, &vars) catch |err| blk: {
        if (err == error.OutOfMemory) return err;
        invalid = true;
        break :blk config.Catalog{ .active = try config.Profile.init(app.gpa, "", "", "") };
    };
    if (use_keychain and !invalid) catalog.loadKeychain(app.gpa);
    var state: Workbench = .{ .allocator = app.gpa, .environ = &vars, .command_env = .fromMap(&vars), .files = .{ .system_root = vars.get("SystemRoot") }, .settings = .{
        .catalog = catalog,
        .path = path,
        .use_keychain = use_keychain,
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
    try clickControl(&window, i18n.tr(.search_chats));
    window.settle(0.2);
    const composer = controlRect(&window, i18n.tr(.compose_hint)) orelse return error.MissingInput;
    const search = window.findText(i18n.tr(.search_chats)) orelse return error.MissingInput;
    for ([_]nanoui.ui.Rect{ composer, search }) |field| {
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
    window.moveTo(reply.x + 8, reply.y + 8);
    window.settle(0.1);
    try clickControl(&window, i18n.tr(.copy_reply));
    try std.testing.expectEqualStrings(markdown, window.clipboard.items);
}

test "language picker switches the open workbench without rewriting a draft" {
    const a = std.testing.allocator;
    const profile = try @import("config.zig").Profile.init(a, "", "", "");
    var state: Workbench = .{ .allocator = a, .system_locale = .zh_cn, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    defer i18n.select(.zh_cn);
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    const thread = state.threads.items[0];
    thread.draft.set("草稿 · keep me");
    state.settings.show(.appearance);
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    for ([_]f32{ 1160, 380 }) |width| {
        window.resize(width, 760);
        window.settle(0.3);
        try window.clickText("跟随系统");
        window.settle(0.3);
        try std.testing.expect(window.hasText("English"));
        window.key(.escape);
        window.settle(0.3);
        try std.testing.expect(state.settings.visible and !state.settings.language_picker.open);
        try window.clickText("跟随系统");
        window.settle(0.3);
        try window.clickText("English");
        window.settle(0.3);
        try std.testing.expect(state.language == .en and window.hasText("Appearance & Reading") and !window.hasText("外观与阅读"));
        try window.clickText("English");
        window.settle(0.3);
        try window.clickText("简体中文");
        window.settle(0.3);
        try std.testing.expect(state.language == .zh_cn and window.hasText("外观与阅读"));
        try window.clickText("简体中文");
        window.settle(0.3);
        try window.clickText("跟随系统");
        window.settle(0.3);
        try std.testing.expect(state.language == .auto and state.settings.page == .appearance);
        try std.testing.expectEqualStrings("草稿 · keep me", thread.draft.text());
        try std.testing.expect(thread.chat.sent_requests.items.len == 0 and state.settings.saving == null);
    }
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
    try std.testing.expect(window.hasText(i18n.tr(.add_provider)) and !window.hasText(i18n.tr(.v6_api_url)));
    try window.clickText(i18n.tr(.add_provider));
    window.settle(0.3);
    try std.testing.expect(window.hasText(i18n.tr(.v6_select_tpl)));
    try window.clickText("OpenAI");
    window.settle(0.3);
    try std.testing.expect(window.hasText(i18n.tr(.v6_api_url)) and !window.hasText(i18n.tr(.v6_select_tpl)));
    try window.clickText("高级连接设置");
    window.settle(0.3);
    try std.testing.expect(window.hasText("请求 Token 用量"));
    try std.testing.expect(!window.hasText("设为当前") and !window.hasText("设为默认"));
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
    try window.clickText("返回");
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
    var profile = try @import("config.zig").Profile.init(a, "http://127.0.0.1:1/v1/chat/completions", "first", "");
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = .{ .active = profile }, .path = "" } };
    defer state.deinit();
    try state.settings.catalog.active.setModelSpecs(a, &.{
        .{ .id = "first", .thinking = true },
        .{ .id = "second", .thinking = true },
    });
    state.composer.model.set(state.settings.catalog.active.model);
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    state.restoreModel();
    state.threads.items[0].draft.set("保留草稿");
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1100, .height = 720 });
    defer window.deinit();
    window.settle(1);
    try window.clickText("first");
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.reasoning_high));
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].chat.config.reasoning == .high);
    try window.clickText("second");
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].chat.config.reasoning == null);
    try std.testing.expect(!state.composer.open);
    try std.testing.expectEqualStrings("second", state.composer.model.text());
    try std.testing.expectEqualStrings("first", state.settings.catalog.active.model);
    try std.testing.expectEqualStrings("保留草稿", state.threads.items[0].draft.text());
    try window.clickText("second");
    window.settle(0.2);
    try std.testing.expect(state.composer.open);
    try clickControl(&window, i18n.tr(.composer_providers));
    window.settle(0.2);
    try std.testing.expect(!state.composer.open and state.settings.visible);
    state.settings.visible = false;
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider(), .project = try a.dupe(u8, "other") });
    state.restoreModel();
    window.settle(0.2);
    try std.testing.expectEqualStrings("first", state.composer.model.text());
    try window.clickText(i18n.tr(.new_chat));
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
    var cat: config.Catalog = .{ .active = p1 };
    errdefer cat.deinit(a);
    try cat.others.append(a, p2);
    try cat.others.append(a, p3);
    var state: Workbench = .{ .allocator = a, .settings = .{ .catalog = cat, .path = "" } };
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = p1.provider() });
    state.restoreModel();
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.5);
    // Open model picker: OpenAI + cpa visible, Anthropic (missing key) hidden.
    try window.clickText("gpt-5.4");
    window.settle(0.3);
    try std.testing.expect(window.hasText("OpenAI") and window.hasText("cpa"));
    try std.testing.expect(!window.hasText("Anthropic") and !window.hasText("claude-sonnet-4"));
    try std.testing.expect(window.hasText("极高"));
    try window.clickText("极高");
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].chat.config.reasoning == .xhigh);
    try std.testing.expectEqualStrings("ultra", state.threads.items[0].chat.config.reasoning_value);
    // Toggle Fast mode.
    try clickControl(&window, "快速模式");
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].fast and state.threads.items[0].chat.config.fast);
    // Directly switch to cpa's deepseek-r1 (3-stop slider: off, medium, high; no fast).
    try window.clickText("deepseek-r1");
    window.settle(0.3);
    try std.testing.expectEqualStrings("https://cpa.example.com/v1/chat/completions", state.threads.items[0].chat.config.endpoint);
    try std.testing.expect(!state.threads.items[0].fast);
    try std.testing.expect(state.threads.items[0].chat.config.reasoning == null);
    try window.clickText("deepseek-r1");
    window.settle(0.3);
    try std.testing.expect(window.hasText("中") and window.hasText("高"));
    try std.testing.expect(!window.hasText("低") and !window.hasText("极高"));
    window.key(.escape);
    window.settle(0.2);
    // Provider detail page has no "设为当前", "默认" or "设为默认".
    state.settings.show(.endpoint);
    window.settle(0.3);
    try window.clickText("OpenAI");
    window.settle(0.3);
    try std.testing.expect(!window.hasText("设为当前") and !window.hasText("设为默认"));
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
    const reply_line = "这是一段持续生成的内容。";
    const bottom = (findLastText(&window, reply_line) orelse return error.MissingReply).y;
    try std.testing.expect(bottom > 0 and bottom < 720);
    const initial = window.findText(prompt).?.y;
    window.scroll(600, 300, 380);
    window.settle(0.2);
    try std.testing.expect(controlRect(&window, i18n.tr(.to_bottom)) != null);
    const before = window.findText(prompt).?.y;
    try std.testing.expectApproxEqAbs(initial + 380, before, 1);
    for (0..20) |_| try t.chat.reply.appendSlice(a, line);
    window.settle(0.2);
    try std.testing.expectApproxEqAbs(before, window.findText(prompt).?.y, 1);
    try std.testing.expect(window.shortcut(.{ .key = 'j', .shift = true, .cmd = true }));
    window.settle(0.2);
    try t.chat.reply.appendSlice(a, line);
    window.settle(0.2);
    try std.testing.expectApproxEqAbs(bottom, (findLastText(&window, reply_line) orelse return error.MissingReply).y, 1);
    try std.testing.expect(controlRect(&window, i18n.tr(.to_bottom)) == null);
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
    try clickControl(&window, "打开工作区面板");
    window.settle(0.2);
    try std.testing.expect(window.hasText("选择要打开的面板"));
    window.drag(678, 250, 760, 250);
    window.settle(0.1);
    try std.testing.expect(state.workspace.width < 480 and state.workspace.width >= 320);
    try window.clickText("浏览器");
    window.settle(0.2);
    try std.testing.expect(state.workspace.active == .browser);
    try clickControl(&window, "工作区工具");
    window.settle(0.2);
    try window.clickText("工作流");
    window.settle(0.2);
    try std.testing.expect(state.runtime_panel.owner == state.threads.items[0].id);
    try window.clickText("溢出时压缩工具结果");
    window.settle(0.1);
    try std.testing.expect(state.threads.items[0].runtime.compact_results);
    for ([_][]const u8{ i18n.tr(.skills), "MCP" }) |tab| {
        try clickControl(&window, tab);
        window.settle(0.2);
    }
    try std.testing.expect(state.runtime_panel.tab == .mcp);
    for ([_][]const u8{ i18n.tr(.ws_terminal), i18n.tr(.workspace_review) }, 0..) |tab, i| {
        try clickControl(&window, "工作区工具");
        window.settle(0.2);
        try window.clickText(tab);
        window.settle(0.2);
        try std.testing.expect(if (i == 0) state.runtime_panel.tab == .jobs else state.runtime_panel.tab == .changes);
    }
    try std.testing.expectEqualStrings("保留草稿", state.threads.items[0].draft.text());
    for (window.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, "工作区工具")) continue;
        window.ctx.a11yPress(item.id);
        break;
    } else return error.MissingWorkspaceMenu;
    window.settle(0.2);
    try std.testing.expect(state.workspace.menu);
    try window.clickText("文件");
    window.settle(0.2);
    try std.testing.expect(state.runtime_panel.owner == null);
    try std.testing.expect(state.files.owner == state.threads.items[0].id);
    window.resize(600, 480);
    window.settle(0.2);
    try std.testing.expect(state.workspace.active == .files and window.hasText("文件") and !window.hasText("保留草稿"));
    _ = window.shortcut((nanoui.ui.Shortcut{ .key = 'e', .cmd = true, .shift = true }).native());
    window.settle(0.2);
    try std.testing.expect(window.hasText("保留草稿"));
    try clickControl(&window, "打开工作区面板");
    window.settle(0.2);
    try window.clickText("浏览器");
    window.settle(0.2);
    var waited: usize = 0;
    while (state.runtime_panel.busy() and waited < 40) : (waited += 1) window.settle(0.1);
    try clickControl(&window, "工作区工具");
    window.settle(0.2);
    try clickLastControl(&window, i18n.tr(.workflow));
    window.settle(0.3);
    waited = 0;
    while (controlRect(&window, i18n.tr(.skills)) == null and waited < 40) : (waited += 1) window.settle(0.1);
    try clickControl(&window, i18n.tr(.skills));
    window.settle(0.2);
    try std.testing.expect(state.runtime_panel.tab == .skills and state.runtime_panel.owner != null);
    try std.testing.expectEqualStrings("保留草稿", state.threads.items[0].draft.text());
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
    state.language = .en;
    window.settle(0.2);
    try std.testing.expect(window.hasText("Resume") and window.hasText("Resume compact"));
    try std.testing.expect(window.hasText("半截回复") and !window.hasText("继续任务"));
    state.language = .zh_cn;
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
    defer i18n.select(.zh_cn);
    i18n.select(.zh_cn);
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
        try std.testing.expect(!window.hasText(i18n.tr(.allow_task)));
        i18n.select(.en);
        window.resize(380, 480);
        window.settle(0.2);
        const expected = if (case.task_grant) "Allow once" else if (case.req.external != null) "Allow call" else "Allow action";
        const action = window.findText(expected) orelse return error.MissingApproval;
        try std.testing.expect(action.x >= 0 and action.x + action.w <= 380);
        try std.testing.expect(!window.hasText("Allow for task"));
        try std.testing.expect(window.hasText("Deny"));
        i18n.select(.zh_cn);
        ctrl.runner = null;
    }
}

fn findLastText(window: *nanoui.ui.Tester, s: []const u8) ?nanoui.ui.Rect {
    var found: ?nanoui.ui.Rect = null;
    for (window.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s)) {
            found = n.rect;
        },
        .icon, .image, .texture, .hole, .canvas, .none => {},
    };
    return found;
}

fn controlRect(window: *nanoui.ui.Tester, label: []const u8) ?nanoui.ui.Rect {
    for (window.ctx.a11y_items.items) |item| {
        if (!item.enabled or !std.mem.eql(u8, item.label, label)) continue;
        return window.ctx.nodes.items[item.node_index].rect;
    }
    return null;
}

fn clickControl(window: *nanoui.ui.Tester, label: []const u8) !void {
    const rect = controlRect(window, label) orelse return error.ControlNotFound;
    window.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
}

fn clickLastControl(window: *nanoui.ui.Tester, label: []const u8) !void {
    var found: ?nanoui.ui.Rect = null;
    for (window.ctx.a11y_items.items) |item| {
        if (!item.enabled or !std.mem.eql(u8, item.label, label)) continue;
        found = window.ctx.nodes.items[item.node_index].rect;
    }
    const rect = found orelse return error.ControlNotFound;
    window.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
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
    try clickControl(&window, i18n.tr(.compose_hint));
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
    window.typeText("审查");
    window.settle(0.2);
    try std.testing.expect(window.hasText("审查当前改动") and !window.hasText("排查构建报错"));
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
    try window.clickText("alpha");
    window.settle(0.2);
    try std.testing.expect(!window.hasText("project question"));
    try clickControl(&window, i18n.tr(.new_in_workspace));
    window.settle(0.2);
    try std.testing.expect(window.hasText("project question"));
    const local = state.threads.items[state.active];
    try std.testing.expectEqualStrings("alpha", local.chat.project);
    try std.testing.expect(local.draft.text().len == 0 and local.runtime.permissions.entries.items.len == 0);
    local.draft.set("local draft");
    try window.clickText("新建对话");
    window.settle(0.2);
    try std.testing.expectEqualStrings("standalone draft", state.threads.items[state.active].draft.text());
    try clickControl(&window, i18n.tr(.new_in_workspace));
    window.settle(0.2);
    try std.testing.expectEqualStrings("local draft", state.threads.items[state.active].draft.text());
    try std.testing.expectEqual(@as(usize, 3), state.threads.items.len);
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
    try window.clickText(i18n.tr(.project_add));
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
    try clickControl(&window, "Fullstack / client");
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
    try window.clickText("浏览器");
    window.settle(0.3);
    try std.testing.expect(state.workspace.active == .browser);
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
    try window.clickText("清空");
    window.settle(0.2);
    try std.testing.expect(state.threads.items[0].chat.history.items.len == 1);
    try window.clickText("确认清空");
    window.settle(0.3);
    try std.testing.expectEqual(@as(usize, 1), state.threads.items.len);
    try std.testing.expectEqual(@as(usize, 0), state.threads.items[0].chat.history.items.len);
    try std.testing.expectEqualStrings("", state.threads.items[0].draft.text());
    try std.testing.expectEqualStrings("KeepMe", state.settings.catalog.active.name);
    // About page does not leak internal toolchain details.
    try window.clickText("关于 Tanit");
    window.settle(0.2);
    try std.testing.expect(!window.hasText("工具链"));
    // New project dialog shows all three source categories and can save a remote project.
    window.key(.escape);
    window.settle(0.2);
    try clickControl(&window, i18n.tr(.project_create));
    window.settle(0.2);
    try std.testing.expect(window.hasText("本地目录") and window.hasText("Git 仓库") and window.hasText("远程主机"));
    try window.clickText("远程主机");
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

test "provider delete confirmation removes saved provider and clears engineering copy" {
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
    try std.testing.expect(!window.hasText(i18n.tr(.v6_auth_desc)) and !window.hasText(i18n.tr(.v6_auth_desc_session)));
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
    defer state.deinit();
    try state.start(.{ .allocator = a, .io = std.testing.io, .config = profile.provider() });
    try state.threads.items[0].chat.history.append(a, .{ .role = .user, .content = try a.dupe(u8, "FirstChat") });
    var window: nanoui.ui.Tester = undefined;
    try window.init(a, .init(&state, Workbench.view), .{ .width = 1160, .height = 760 });
    defer window.deinit();
    window.settle(0.3);
    // Topbar trash button is removed.
    for (window.ctx.a11y_items.items) |item| {
        try std.testing.expect(!std.mem.eql(u8, item.label, i18n.tr(.delete_chat)));
    }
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
