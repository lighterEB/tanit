const std = @import("std");
const ui = @import("nanoui").ui;
const Chat = @import("../core/chat.zig");
const runtime = @import("../runtime.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Workbench = @This();
const message_actions = @import("message_actions.zig");
const Fork = struct { id: usize, end: usize };
const i18n = @import("../i18n.zig");

pending_fork: ?Fork = null,
allocator: std.mem.Allocator,
threads: std.ArrayList(*Thread) = .empty,
active: usize = 0,
composer: @import("composer.zig") = .{},
palette: Palette = undefined,
search: ui.TextBuffer = .{},
collapsed: bool = false,
compact_menu: bool = false,
appearance: ?bool = null,
reading_size: u8 = 15,
send_modified: bool = false,
settings: @import("settings.zig"),
store: ?@import("../runtime/store.zig") = null,
storage_warning: []const u8 = "",
next_id: usize = 0,
confirm_delete: ?usize = null,
delete_pending: bool = false,
files: @import("files.zig") = .{},
runtime_panel: @import("runtime_panel.zig") = .{},
environ: ?*const std.process.Environ.Map = null,
command_env: @import("../core/command.zig").Environment = .{},

const Thread = struct {
    chat: Chat,
    runtime: runtime.Controller,
    draft: ui.TextBuffer = .{},
    id: usize,
    visited: i64 = 0,
    page_end: ?usize = null,
    jump_to_latest: bool = false,
    message_minutes: std.ArrayList(?u16) = .empty,
    copied: ?message_actions.Feedback = null,
    descent: ?struct { id: u64, offset: f32, speed: f32, last_time: f64 } = null,

    fn title(t: *Thread) []const u8 {
        if (t.chat.history.items.len == 0) return "新对话";
        var lines = std.mem.tokenizeAny(u8, t.chat.history.items[0].content, "\r\n");
        return std.mem.trim(u8, lines.next() orelse "新对话", " \t");
    }

    fn preview(c: *ui.Context, line: []const u8) []const u8 {
        // Bound shaping cost for pasted single-line messages, keeping identifying suffixes.
        if (line.len <= 128) return line;
        var end: usize = 96;
        while (line[end] & 0xc0 == 0x80) end -= 1;
        var suffix_start = line.len - 28;
        while (line[suffix_start] & 0xc0 == 0x80) suffix_start += 1;
        return c.print("{s}…{s}", .{ line[0..end], line[suffix_start..] });
    }
};

pub fn start(s: *Workbench, chat: Chat) !void {
    const t = try s.allocator.create(Thread);
    errdefer s.allocator.destroy(t);
    t.* = .{
        .chat = chat,
        .runtime = runtime.Controller.init(s.allocator, chat.io, chat.project, s.command_env.home, s.command_env),
        .id = s.next_id,
    };
    if (chat.project.len == 0) {
        if (std.fs.path.dirname(s.settings.path)) |base| {
            var id: [16]u8 = undefined;
            if (chat.chat_dir_id) |saved| id = saved else chat.io.random(&id);
            t.chat.chat_dir_id = id;
            t.chat.chat_dir = try std.fs.path.join(s.allocator, &.{ base, "Chats", &std.fmt.bytesToHex(id, .lower) });
            t.runtime.permissions.root = t.chat.chat_dir;
        }
    }
    errdefer s.allocator.free(t.chat.chat_dir);
    t.chat.command_env = s.command_env;
    s.next_id += 1;
    s.confirm_delete = null;
    try s.threads.append(s.allocator, t);
    s.active = s.threads.items.len - 1;
    s.search.clear();
}

pub fn restore(s: *Workbench, io: std.Io) !void {
    const Store = @import("../runtime/store.zig");
    s.store = try Store.open(s.allocator, io, s.settings.path);
    errdefer {
        s.store.?.close();
        s.store = null;
    }
    try s.store.?.restore(s);
}

pub fn shutdown(s: *Workbench) !void {
    for (s.threads.items) |t| t.runtime.cancel(&t.chat);
    for (s.threads.items) |t| try t.runtime.shutdown(&t.chat);
    if (s.delete_pending) try s.removeActive();
    if (s.store) |*store| try store.flush(s);
}

fn removeActive(s: *Workbench) !void {
    s.delete_pending = false;
    const index = s.active;
    const t = s.threads.items[index];
    if (t.id != s.confirm_delete or t.runtime.isRunning(&t.chat)) return;
    if (s.threads.items.len == 1) try s.start(.{ .allocator = s.allocator, .io = t.chat.io, .config = t.chat.config });
    _ = s.threads.orderedRemove(index);
    s.active = @min(index, s.threads.items.len - 1);
    s.restoreModel();
    s.confirm_delete = null;
    s.search.clear();
    s.destroyThread(t);
}

fn findThreadById(s: *Workbench, id: usize) ?usize {
    for (s.threads.items, 0..) |t, i| if (t.id == id) return i;
    return null;
}

fn destroyThread(s: *Workbench, t: *Thread) void {
    t.message_minutes.deinit(s.allocator);
    t.runtime.deinit(&t.chat);
    t.chat.deinit();
    t.draft.deinit();
    s.allocator.destroy(t);
}

fn forkThreadById(s: *Workbench, fork: Fork) !void {
    const index = s.findThreadById(fork.id) orelse return;
    const src = s.threads.items[index];
    const end = fork.end;
    const a = s.allocator;
    const project_copy = try a.dupe(u8, src.chat.project);
    s.start(.{
        .allocator = a,
        .io = src.chat.io,
        .config = src.chat.config,
        .project = project_copy,
        .origin = src.chat.origin,
    }) catch |err| {
        a.free(project_copy);
        return err;
    };
    const dst = s.threads.items[s.active];
    errdefer {
        _ = s.threads.pop();
        s.active = @min(index, s.threads.items.len - 1);
        s.destroyThread(dst);
    }
    dst.visited = std.Io.Timestamp.now(src.chat.io, .real).toMilliseconds();
    if (src.runtime.role) |role| dst.runtime.role = try a.dupe(u8, role);
    for (src.runtime.brief.entries.items) |entry| try dst.runtime.brief.add(a, entry, false);
    try dst.chat.history.ensureTotalCapacity(a, end);
    for (src.chat.history.items[0..end]) |m| dst.chat.history.appendAssumeCapacity(try m.clone(a));
    try dst.message_minutes.appendSlice(a, src.message_minutes.items[0..@min(end, src.message_minutes.items.len)]);
    for (src.chat.sent_requests.items) |r| {
        if (r.end > end) break;
        try dst.chat.sent_requests.ensureUnusedCapacity(a, 1);
        dst.chat.sent_requests.appendAssumeCapacity(try r.clone(a));
    }
    for (src.chat.outcomes.items) |outcome| {
        if (outcome.end > end) break;
        try dst.chat.outcomes.append(a, outcome);
    }
    dst.jump_to_latest = true;
    dst.draft.focus();
    dst.runtime.syncProject(&dst.chat);
    s.restoreModel();
}

fn checkpoint(s: *Workbench, c: *ui.Context) void {
    for (s.threads.items) |t| {
        message_actions.record(&t.message_minutes, s.allocator, t.chat.history.items.len) catch |err| {
            t.chat.failure = err;
        };
    }
    const store = if (s.store) |*store| store else return;
    const pending = store.tick(s) catch {
        store.failed = true;
        c.changed = true;
        return;
    };
    if (pending) c.frameIn(0.1);
}

pub fn deinit(s: *Workbench) void {
    s.runtime_panel.deinit();
    s.files.deinit();
    if (s.store) |*store| store.close();
    for (s.threads.items) |t| {
        s.destroyThread(t);
    }
    s.threads.deinit(s.allocator);
    s.search.deinit();
    s.composer.deinit();
    s.settings.deinit(s.allocator);
}

fn dot(c: *ui.Context, color: ui.Color) void {
    ui.div(c).size(6, 6).roundedFull().bg(color).end();
}

fn createThread(s: *Workbench) void {
    const t = s.threads.items[s.active];
    s.compact_menu = false;
    s.confirm_delete = null;
    if (t.chat.history.items.len > 0) {
        var i = s.threads.items.len;
        while (i > 0) {
            i -= 1;
            if (s.threads.items[i].chat.history.items.len == 0) {
                s.active = i;
                s.search.clear();
                break;
            }
        } else {
            s.start(.{ .allocator = s.allocator, .io = t.chat.io, .config = t.chat.config }) catch |err| {
                t.chat.failure = err;
                return;
            };
        }
    }
    if (s.settings.catalog.active.model.len != 0) s.composer.model.set(s.settings.catalog.active.model);
    s.threads.items[s.active].draft.focus();
}

fn newChatButton(s: *Workbench, c: *ui.Context, compact: bool) void {
    if (compact) {
        if (controls.iconButton(c, s.palette, "square.and.pencil", "新建对话", false)) s.createThread();
        return;
    }
    const btn = ui.div(c).row().control().wFull().h(34).px(10).gap(8).itemsCenter().rounded(8).bg(c.theme.surface).shadow(.{
        .color = c.theme.shadow.alpha(0.7),
        .blur = 3,
        .y = 1,
    });
    defer btn.end();
    c.addA11y(btn.index, .button, "新建对话", "", false, true);
    const it = c.interact(btn.index, .{ .focusable = true });
    _ = btn.border(if (it.hovered or it.focus_visible) s.palette.outline else c.theme.border);
    if (it.hovered) _ = btn.bg(s.palette.elevated);
    ui.icon(c, "square.and.pencil", .{ .size = 14, .color = c.theme.text });
    ui.text(c, "新建对话", .{ .size = 13, .weight = .medium, .color = c.theme.text });
    if (it.clicked) {
        c.changed = true;
        s.createThread();
    }
}

fn sidebar(s: *Workbench, c: *ui.Context, width: f32) void {
    const p = s.palette;
    const mac = @import("builtin").os.tag == .macos;
    const rail = ui.div(c).column().w(width).hFull().pt(4).pb(6).pl(4).pr(10).gap(9);
    defer rail.end();
    if (mac) {
        const top = ui.div(c).row().wFull().h(30).pl(66).itemsCenter().windowDrag();
        defer top.end();
        ui.div(c).grow().end();
        if (controls.iconButton(c, p, "sidebar.left", "收起侧栏", false)) {
            if (c.size.w >= 800) s.collapsed = true;
            s.compact_menu = false;
        }
    }
    {
        const brand = ui.div(c).row().wFull().h(28).px(4).itemsCenter().gap(8).windowDrag();
        defer brand.end();
        controls.logo(c, 22);
        ui.text(c, "Tanit", .{ .size = 14.5, .weight = .semibold });
        ui.div(c).grow().end();
        if (!mac and controls.iconButton(c, p, "sidebar.left", "收起侧栏", false)) {
            if (c.size.w >= 800) s.collapsed = true;
            s.compact_menu = false;
        }
    }
    s.newChatButton(c, false);
    {
        const search = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(30).rounded(8).bg(p.hover);
        defer search.end();
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = p.hint });
        _ = ui.textField(c, &s.search, .{ .bare = true, .size = 12.5, .width = .fill, .placeholder = "搜索对话" });
    }
    {
        const section = ui.div(c).row().wFull().px(6).pt(4).itemsCenter().justifyBetween();
        defer section.end();
        ui.text(c, "对话", .{ .size = 11.5, .weight = .semibold, .color = p.hint });
        ui.text(c, c.print("{d}", .{s.threads.items.len}), .{ .size = 11, .color = p.hint });
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 2 });
    var found = false;
    var i = s.threads.items.len;
    while (i > 0) {
        i -= 1;
        const t = s.threads.items[i];
        const line = t.title();
        if (std.ascii.findIgnoreCase(line, s.search.text()) == null) continue;
        const title = Thread.preview(c, line);
        found = true;
        const selected = i == s.active;
        ui.keyInt(c, t.id);
        const row = ui.div(c).row().control().wFull().h(32).px(9).gap(8).itemsCenter().rounded(8).clip();
        defer row.end();
        c.addA11y(row.index, .button, title, "", selected, true);
        const it = c.interact(row.index, .{ .focusable = true });
        if (selected) {
            _ = row.bg(p.active).shadow(.{ .color = c.theme.shadow.alpha(0.75), .blur = 3, .y = 1 });
        } else if (it.hovered or it.focus_visible) {
            _ = row.bg(p.hover);
        }
        if (it.clicked) {
            s.active = i;
            if (!selected) s.restoreModel();
            t.visited = std.Io.Timestamp.now(t.chat.io, .real).toMilliseconds();
            s.confirm_delete = null;
            s.compact_menu = false;
            c.changed = true;
        }
        dot(c, if (t.runtime.isRunning(&t.chat)) c.theme.success else if (selected) c.theme.accent else p.hint.alpha(0.45));
        const name_wrap = ui.div(c).row().grow().itemsCenter().clip();
        ui.text(c, title, .{
            .size = 13,
            .weight = if (selected) .medium else .regular,
            .color = if (selected or it.hovered) c.theme.text else c.theme.muted,
            .truncate = .middle,
        });
        name_wrap.end();
        if (t.chat.project.len != 0) ui.icon(c, "folder", .{ .size = 11, .color = p.hint });
    }
    if (!found) {
        const empty = ui.div(c).row().wFull().px(9).py(6);
        ui.text(c, "没有匹配的对话", .{ .size = 12, .color = p.hint });
        empty.end();
    }
    ui.end(c);
    controls.divider(c, p);
    const footer = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6).px(2).pt(4).h(32);
    defer footer.end();
    {
        const btn = ui.div(c).row().control().itemsCenter().gap(7).h(28).px(8).rounded(7).tooltip("设置", .{});
        defer btn.end();
        c.addA11y(btn.index, .button, "设置", "", false, true);
        const it = c.interact(btn.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = btn.bg(p.hover);
        ui.icon(c, "gearshape", .{ .size = 14, .color = if (it.hovered) c.theme.text else c.theme.muted });
        ui.text(c, "设置", .{ .size = 12.5, .weight = .medium, .color = if (it.hovered) c.theme.text else c.theme.muted });
        if (it.clicked) {
            s.compact_menu = false;
            s.settings.show(if (s.settings.catalog.active.endpoint.len == 0) .endpoint else .appearance);
            c.changed = true;
        }
    }
    if (controls.iconButton(c, p, if (c.theme.dark) "sun.max" else "moon", if (c.theme.dark) "切换浅色" else "切换深色", false)) s.appearance = !c.theme.dark;
}

fn promptsRow(t: *Thread, c: *ui.Context, p: Palette, first: usize, end: usize) void {
    const chips = ui.div(c).row().itemsCenter().gap(8);
    defer chips.end();
    const prompts = [_][2][]const u8{
        .{ "审查当前改动", "请审查以下改动，指出潜在缺陷和缺失的测试：" },
        .{ "排查构建报错", "请根据以下构建日志定位根因并给出修复步骤：" },
        .{ "梳理架构方案", "请根据以下需求梳理架构方案和实现步骤：" },
        .{ "整理开发文档", "请将以下内容整理成简洁的开发文档：" },
    };
    for (prompts[first..end]) |prompt| {
        const chip = ui.div(c).row().control().itemsCenter().h(30).px(13).roundedFull().bg(c.theme.surface);
        defer chip.end();
        c.addA11y(chip.index, .button, prompt[0], "", false, true);
        const it = c.interact(chip.index, .{ .focusable = true });
        _ = chip.border(if (it.hovered or it.focus_visible) p.outline else c.theme.border);
        if (it.hovered or it.focus_visible) _ = chip.bg(p.hover);
        if (it.clicked) {
            const existing = t.draft.text();
            const separator = if (existing.len == 0 or existing[existing.len - 1] == '\n') "" else "\n";
            _ = t.draft.insert(existing.len, c.print("{s}{s}", .{ separator, prompt[1] }));
            t.draft.want_caret = t.draft.text().len;
            t.draft.focus();
            c.changed = true;
        }
        ui.text(c, prompt[0], .{ .size = 12.5, .weight = .medium, .color = if (it.hovered) c.theme.text else c.theme.muted });
    }
}

fn advanceDescent(c: *ui.Context, t: *Thread, scroll: u64) void {
    const motion = t.descent orelse return;
    const offset = ui.scrollOffset(c, scroll, .y);
    // Wheel and scrollbar input update the offset before the view is built.
    if (motion.id != scroll or offset != motion.offset or c.input.scroll.y != 0 or c.scrollbar_drag != null) {
        t.descent = null;
        return;
    }
    // NanoUI can rebuild the view several times at the same frame timestamp.
    const elapsed: f32 = @floatCast(@max(0, c.time - motion.last_time));
    const next = offset + motion.speed * elapsed;
    if (c.reduce_motion or c.reduced_motion or next >= ui.scrollMax(c, scroll) - 1) {
        ui.scrollToEnd(c, scroll);
        t.descent = null;
    } else {
        ui.setScrollOffset(c, scroll, .y, next);
        t.descent.?.offset = next;
        t.descent.?.last_time = c.time;
        c.animating = true;
    }
}

fn timelineFade(c: *ui.Context, width: f32, height: f32, overlap: f32) void {
    const fade = ui.div(c).absolute().offset(0, -height).size(width, height + overlap);
    defer fade.end();
    // Frost has a uniform radius. Blend low-opacity layers under a continuous fade.
    for ([_]f32{ 0.2, 0.44, 0.68 }, 0..) |fraction, index| {
        const y = height * fraction;
        const level: f32 = @floatFromInt(index + 1);
        ui.div(c).absolute().offset(0, y).size(width, height + overlap - y)
            .glass(.{ .style = .frost, .blur = level * 1.5 }).opacity(level * 0.12).end();
    }
    const surface = c.theme.surface;
    const stops = c.alloc().dupe(ui.GradientStop, &.{
        .{ .at = 0, .color = surface.alpha(0) },
        .{ .at = 0.18, .color = surface.alpha(0.09) },
        .{ .at = 0.5, .color = surface.alpha(0.62) },
        .{ .at = 0.8, .color = surface.alpha(0.96) },
        .{ .at = 1, .color = surface },
    }) catch return;
    ui.div(c).absolute().size(width, height + overlap).bg(surface).gradientStops(stops, null).end();
}

fn replyParagraphs(c: *ui.Context, p: Palette, content: []const u8) void {
    const style: ui.TextStyle = .{ .wrap = true, .size = p.reading_size, .line_height = p.reading_size * 1.6 };
    const options: ui.markdown.Options = .{ .code_background = p.inset };
    // Use the column gap for paragraph breaks. Keep hard line breaks and fenced code intact.
    var lines = std.mem.splitScalar(u8, content, '\n');
    var fenced = false;
    var paragraph: ?usize = null;
    while (lines.index) |offset| {
        const line = lines.next().?;
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "```")) fenced = !fenced;
        if (!fenced and std.mem.trim(u8, line, " \r\t").len == 0) {
            if (paragraph) |from| ui.markdown.view(c, content[from .. offset - 1], style, options);
            paragraph = null;
        } else if (paragraph == null) paragraph = offset;
    }
    if (paragraph) |from| ui.markdown.view(c, content[from..], style, options);
}

fn replyBody(c: *ui.Context, p: Palette, content: []const u8) void {
    const body = ui.div(c).column().wFull().gap(11);
    defer body.end();
    c.node(body.index).style.selectable = true;
    replyParagraphs(c, p, content);
}

fn message(s: *Workbench, c: *ui.Context, t: *Thread, index: usize, width: f32, model: ?[]const u8) void {
    const m = t.chat.history.items[index];
    const user = m.role == .user;
    const block = ui.div(c).column().wFull().gap(3);
    defer block.end();
    if (user) {
        _ = block.itemsEnd();
        const bubble = ui.div(c).column().maxW(width * 0.84).rounded(14).px(14).py(9).bg(s.palette.bubble);
        c.node(bubble.index).style.selectable = true;
        defer bubble.end();
        ui.text(c, m.content, .{ .wrap = true, .size = s.palette.reading_size, .line_height = s.palette.reading_size * 1.54 });
    } else {
        replyBody(c, s.palette, m.content);
    }
    const minute = if (index < t.message_minutes.items.len) t.message_minutes.items[index] else null;
    if (message_actions.draw(c, s.palette, block, &t.copied, m.content, user, minute, model, !user and m.tool_calls == null)) {
        s.pending_fork = .{ .id = t.id, .end = index + 1 };
        c.changed = true;
    }
}

fn status(chat: *Chat, controller: *runtime.Controller, c: *ui.Context) []const u8 {
    if (chat.stopping()) return "正在停止…";
    if (controller.pendingApproval() != null) return "等待工具审批";
    if (chat.running_command) return "正在执行项目命令…";
    if (chat.history.items.len != 0 and chat.config.tool_model.len == 0 and chat.failure == null and !controller.isRunning(chat)) return i18n.tr(.tools_off);
    if (controller.isRunning(chat)) return "正在生成…";
    const err = chat.failure orelse return "";
    if (@import("network_form.zig").failure(err)) |text| return text;
    if (runtime.Workflow.describeError(err)) |text| {
        return switch (err) {
            error.ToolDenied => "已拒绝工具请求，本轮已结束。",
            error.ToolLimit => "已达到单轮工具调用上限。",
            error.InvalidPath => "工具路径无效，未访问文件。",
            error.ParallelCalls => "当前仅支持顺序调用工具。",
            error.InvalidToolCall, error.IncompleteToolCall, error.UnknownTool, error.DuplicateCall => "模型返回了无效、不完整或重复的工具调用。",
            error.Truncated => "已达到模型输出长度限制。",
            error.ContextTooLarge => "本轮消息超过发送上限，请缩短输入、减少工具输出或调整模型配置。",
            error.StreamTooLong => "无法解析模型返回的数据。",
            error.TlsInitializationFailed => "无法建立安全连接，请检查服务器证书和系统时间。",
            else => text,
        };
    }
    return switch (err) {
        error.MissingEndpoint => "请在设置中的“供应商与模型”配置服务。",
        error.InvalidConfig => "请检查端点地址和密钥格式。",
        error.QueryNotAllowed => "请移除端点查询参数，密钥应单独填写。",
        error.InsecureEndpoint => "远程端点必须使用 HTTPS。",
        error.MissingModel => "请输入模型名称。",
        error.MissingKey => "请在供应商与模型中重新填写此服务的 API 密钥并保存。",
        error.EndpointChanged => "连接已更改。请切回原端点和协议，或新建对话。",
        error.ProjectSelection => "无法打开项目选择器。",
        error.Canceled => "已停止",
        error.HttpStatus => c.print("请求失败（HTTP {d}），请检查端点、密钥和模型。", .{chat.http_status}),
        error.InvalidStream => "无法解析模型返回的数据。",
        error.CertificateBundleLoadFailure => "无法建立安全连接，请检查服务器证书和系统时间。",
        error.ProviderError, error.UnsupportedFinish => "模型未能完成回答。",
        error.EmptyResponse => "模型没有返回文本。",
        error.EndOfStream, error.ReadFailed => "连接中断，已保留收到的内容。",
        error.OutOfMemory, error.ConcurrencyUnavailable => "系统资源不足，无法继续。",
        else => "请求失败，请检查网络、端点和证书。",
    };
}

fn launch(s: *Workbench, c: *ui.Context, t: *Thread, width: f32) void {
    const small = c.size.h < 530 or (width < 490 and c.size.h < 610);
    const group = ui.div(c).column().sizeFull().grow().center().gap(if (small) 10 else 16).pb(@max(0, (c.size.h - 500) * 0.34));
    defer group.end();
    if (!small) controls.logo(c, 52);
    ui.text(c, "今天想做什么？", .{ .size = if (small) 20 else 25, .weight = .semibold });
    ui.key(c, c.print("composer-{d}", .{t.id}));
    s.composer.draw(c, s.palette, &t.chat, &t.runtime, &t.draft, @min(width, 680));
    if (width < 490) {
        promptsRow(t, c, s.palette, 0, 2);
        promptsRow(t, c, s.palette, 2, 4);
    } else promptsRow(t, c, s.palette, 0, 4);
}

pub fn restoreModel(s: *Workbench) void {
    const requests = s.threads.items[s.active].chat.sent_requests.items;
    s.composer.model.set(if (requests.len > 0) requests[requests.len - 1].model else s.settings.catalog.active.model);
    s.composer.open = false;
}

pub fn view(s: *Workbench, c: *ui.Context) void {
    if (s.delete_pending) s.removeActive() catch |err| {
        s.threads.items[s.active].chat.failure = err;
    };
    if (s.pending_fork) |fork| {
        s.pending_fork = null;
        s.forkThreadById(fork) catch |err| {
            s.threads.items[s.active].chat.failure = err;
        };
    }
    defer s.checkpoint(c);
    // NanoUI 0.16.3 on macOS recomputes cursor_text from selectable lines
    // between frames, excluding editors. An explicit cursor lasts until the next frame.
    defer if (@import("builtin").os.tag == .macos and c.cursor == null and c.cursor_text and c.hot_index < c.nodes.items.len) {
        const hit = c.nodes.items[c.hot_index];
        if (hit.id == c.hot and hit.text_input) c.cursor = .text;
    };
    for (s.threads.items) |t| {
        const active = t.runtime.poll(&t.chat) catch |err| blk: {
            t.runtime.cancel(&t.chat);
            t.chat.failure = err;
            break :blk false;
        };
        if (active) c.frameIn(0.033);
    }
    s.palette = @import("theme.zig").apply(c, s.appearance orelse c.theme.dark);
    s.palette.reading_size = @floatFromInt(s.reading_size);
    const p = s.palette;
    if (s.composer.show_workflow) {
        s.composer.show_workflow = false;
        const selected = s.threads.items[s.active];
        s.files.owner = null;
        s.runtime_panel.toggle(c, selected.id, &selected.chat, &selected.runtime);
    }
    s.settings.poll(s, c);
    s.composer.models = s.settings.catalog.active.models;
    s.composer.send_modified = s.send_modified;
    if (s.files.editor.active) return s.files.editor.view(c, p, s.files.job.?);
    if (!s.settings.visible and (s.composer.configure or c.shortcut(.{ .key = ',', .cmd = true }) or c.shortcut(.{ .key = ',', .ctrl = true }))) {
        s.composer.configure = false;
        s.composer.open = false;
        s.compact_menu = false;
        s.settings.show(.endpoint);
        c.changed = true;
    }
    if (s.settings.visible) {
        ui.key(c, "settings");
        return s.settings.view(c, s);
    }
    const wide = c.size.w >= 800;
    const rail: f32 = if (wide and !s.collapsed) 236 else 0;
    const root = ui.div(c).row().sizeFull().p(8).bg(c.theme.background);
    defer root.end();
    if (!wide and s.compact_menu) {
        const shade = ui.div(c).fixed().sizeFull().layer(5).bg(ui.Color.black.alpha(if (c.theme.dark) 0.5 else 0.28)).occlude();
        if (shade.clicked() or c.shortcut(.{ .key = ui.Shortcut.escape })) s.compact_menu = false;
        shade.end();
        const drawer = ui.div(c).fixed().w(244).hFull().layer(6).bg(c.theme.background).border(c.theme.border).occlude().shadowLg().p(6);
        defer drawer.end();
        s.sidebar(c, 232);
    }
    if (wide) s.compact_menu = false;
    if (rail > 0) s.sidebar(c, rail);
    const current = s.threads.items[s.active];
    s.files.update(c, current.id, current.chat.project);
    s.runtime_panel.update(c, current.id);
    const available = c.size.w - rail - 16;
    const panel_open = s.files.owner == current.id or s.runtime_panel.owner == current.id;
    const file_width: f32 = if (panel_open) @min(470, @max(340, available * 0.41)) else 0;
    if (file_width > 0 and available - file_width < 420) {
        if (s.runtime_panel.owner == current.id) {
            return s.runtime_panel.view(c, p, &current.chat, &current.runtime, s.composer.model.text(), s.environ, available);
        }
        return s.files.view(c, p, &current.chat, &current.draft, available);
    }
    defer if (file_width > 0) {
        if (s.runtime_panel.owner == current.id) {
            ui.div(c).w(8).end();
            s.runtime_panel.view(c, p, &current.chat, &current.runtime, s.composer.model.text(), s.environ, file_width);
        } else if (s.files.owner == current.id and current.chat.project.len != 0) {
            ui.div(c).w(8).end();
            s.files.view(c, p, &current.chat, &current.draft, file_width);
        }
    };
    ui.key(c, "stage");
    const panel = ui.div(c).column().sizeFull().grow().rounded(12).bg(c.theme.surface).border(c.theme.border).clip().itemsCenter().pb(14);
    defer panel.end();
    {
        const mac = @import("builtin").os.tag == .macos;
        const header = ui.div(c).row().wFull().h(44).pl(if (mac and rail == 0) 76 else 14).pr(if (mac) 14 else 144).itemsCenter().gap(8).windowDrag();
        defer header.end();
        if (rail == 0) {
            if (controls.iconButton(c, p, "sidebar.left", "展开侧栏", false)) {
                if (wide) s.collapsed = false else s.compact_menu = true;
            }
            s.newChatButton(c, true);
            controls.vDivider(c, p, 16);
        }
        const selected = s.threads.items[s.active];
        const title_max = @max(96, available - file_width - 260);
        const title_wrap = ui.div(c).row().maxW(title_max).itemsCenter().clip();
        ui.text(c, Thread.preview(c, selected.title()), .{ .size = 13.5, .weight = .semibold, .truncate = .middle });
        title_wrap.end();
        const had_project = selected.chat.project.len != 0;
        @import("project.zig").select(c, p, &selected.chat, s.threads.items, selected.id);
        selected.runtime.syncProject(&selected.chat);
        if (!had_project and selected.chat.project.len != 0) selected.visited = std.Io.Timestamp.now(selected.chat.io, .real).toMilliseconds();
        ui.div(c).grow().end();
        {
            const active = s.runtime_panel.owner == selected.id;
            const btn = ui.div(c).row().control().itemsCenter().gap(5).h(26).px(9).rounded(7);
            defer btn.end();
            c.addA11y(btn.index, .button, "工作流", "", active, true);
            const it = c.interact(btn.index, .{ .focusable = true });
            if (active) {
                _ = btn.bg(p.inset).border(p.outline);
            } else if (it.hovered or it.focus_visible) {
                _ = btn.bg(p.hover);
            }
            const fg = if (active or it.hovered) c.theme.text else c.theme.muted;
            ui.icon(c, "slider.horizontal.3", .{ .size = 12, .color = fg });
            ui.text(c, "工作流", .{ .size = 12, .weight = if (active) .semibold else .medium, .color = fg });
            if (it.clicked) {
                s.files.owner = null;
                s.runtime_panel.toggle(c, selected.id, &selected.chat, &selected.runtime);
                c.changed = true;
            }
        }
        if (selected.chat.project.len != 0) {
            const active = s.files.owner == selected.id;
            const btn = ui.div(c).row().control().itemsCenter().gap(5).h(26).px(9).rounded(7);
            defer btn.end();
            c.addA11y(btn.index, .button, "文件", "", active, true);
            const it = c.interact(btn.index, .{ .focusable = true });
            if (active) {
                _ = btn.bg(p.inset).border(p.outline);
            } else if (it.hovered or it.focus_visible) {
                _ = btn.bg(p.hover);
            }
            const fg = if (active or it.hovered) c.theme.text else c.theme.muted;
            ui.icon(c, "folder", .{ .size = 12, .color = fg });
            ui.text(c, "文件", .{ .size = 12, .weight = if (active) .semibold else .medium, .color = fg });
            if (it.clicked) {
                s.runtime_panel.owner = null;
                s.files.toggle(c, selected.id, &selected.chat);
                c.changed = true;
            }
        }
        if (!selected.runtime.isRunning(&selected.chat) and (selected.chat.history.items.len > 0 or selected.draft.text().len > 0 or s.threads.items.len > 1)) {
            if (s.confirm_delete == selected.id) {
                if (ui.button(c, "取消", .{ .variant = .ghost, .size = 12 }).clicked) s.confirm_delete = null;
                if (ui.button(c, "确认删除", .{ .variant = .danger, .size = 12 }).clicked) {
                    s.delete_pending = true;
                    c.changed = true;
                }
            } else if (controls.iconButton(c, p, "trash", "删除对话", false)) s.confirm_delete = selected.id;
        }
    }
    controls.divider(c, p);

    const t = s.threads.items[s.active];
    const width = @max(260, @min(740, available - 32 - file_width - @as(f32, if (file_width > 0) 8 else 0)));
    const warning = if (s.store != null and s.store.?.failed) "会话保存失败，请检查存储空间和目录权限。" else s.storage_warning;
    if (warning.len != 0) {
        const box = ui.div(c).column().w(width).pt(8);
        defer box.end();
        controls.banner(c, p, warning, .danger);
    }
    const notice = if (t.chat.changedEndpoint()) "连接已更改。请切回原端点和协议，或新建对话。" else status(&t.chat, &t.runtime, c);
    if (notice.len != 0) {
        const failed = t.chat.changedEndpoint() or (if (t.chat.failure) |err| err != error.Canceled else false);
        const strip = ui.div(c).row().w(width).pt(8).justifyCenter();
        defer strip.end();
        const pill = ui.div(c).row().maxW(width).itemsCenter().gap(6).px(10).py(4).rounded(10).bg(if (failed) p.danger_bg else p.inset);
        defer pill.end();
        if (failed) {
            ui.icon(c, "exclamationmark.triangle", .{ .size = 12, .color = c.theme.danger });
        } else if (t.runtime.isRunning(&t.chat)) {
            dot(c, c.theme.success);
        }
        ui.text(c, notice, .{ .size = 12, .color = if (failed) c.theme.danger else c.theme.muted, .wrap = true });
    }
    if (t.chat.history.items.len == 0) return s.launch(c, t, width);
    if (!s.compact_menu and !s.composer.open and (c.shortcut(.{ .key = 'j', .cmd = true, .shift = true }) or c.shortcut(.{ .key = 'j', .ctrl = true, .shift = true }))) {
        t.page_end = null;
        t.jump_to_latest = true;
    }
    const history = t.chat.history.items;
    const end = t.page_end orelse history.len;
    const first_visible = pageStart(history, end);
    if (first_visible > 0 or t.page_end != null) {
        const nav = ui.div(c).row().w(width).pt(10).pb(2).itemsCenter().justifyBetween().gap(8);
        defer nav.end();
        const btns = ui.div(c).row().itemsCenter().gap(6);
        if (ui.button(c, "更早消息", .{ .variant = .secondary, .size = 12, .disabled = first_visible == 0, .focusable = true }).clicked) t.page_end = first_visible;
        if (t.page_end != null) {
            if (ui.button(c, "较新消息", .{ .variant = .secondary, .size = 12, .focusable = true }).clicked) t.page_end = nextPage(history, end);
            if (ui.button(c, "回到最新", .{ .size = 12, .variant = .ghost, .focusable = true }).clicked) {
                t.page_end = null;
                t.jump_to_latest = true;
            }
        }
        btns.end();
        if (width > 460) ui.text(c, c.print("第 {d}–{d} 条，共 {d} 条", .{ first_visible + 1, end, history.len }), .{ .size = 11.5, .color = p.hint });
    }
    const timeline_width = available - file_width - @as(f32, if (file_width > 0) 8 else 0);
    const follow = s.settings.follow and end == history.len;
    const gutter = @max(0, (timeline_width - width) / 2);
    const fade_height: f32 = if (c.size.h < 560) 48 else 64;
    const overlap = 12;
    const conversation = ui.div(c).column().wFull().grow().itemsCenter().gap(-overlap);
    defer conversation.end();
    const scroll = ui.scrollBox(c, .{
        .width = .fill,
        .height = .fill,
        .grow = 1,
        .gap = if (c.size.h < 560) 9 else 14,
        .follow_end = follow,
        .padding = .{ .left = gutter, .right = gutter, .top = 18, .bottom = fade_height + overlap },
    }, c.print("timeline-{d}-{d}", .{ t.id, if (end == history.len) 0 else end }));
    const following = follow and (c.scroll_follow.get(scroll) orelse false);
    // Navigation changes the scroll box ID. Target the new page, not the one being left.
    if (t.jump_to_latest and end == history.len) {
        ui.scrollToEnd(c, scroll);
        t.jump_to_latest = false;
        t.descent = null;
    } else if (t.descent != null) {
        advanceDescent(c, t, scroll);
    } else if (following and !c.reduce_motion and !c.reduced_motion) {
        // Cap only automatic movement. NanoUI still owns wheel input and detaches on scroll-up.
        const offset = ui.scrollOffset(c, scroll, .y);
        const remaining = ui.scrollMax(c, scroll) - offset;
        if (t.chat.reply.items.len != 0 or remaining > 0) {
            // Layout discovers new lines after this frame's view. Allow a small first step
            // so the new offset schedules another frame, then ease toward the measured end.
            const scroll_step = @max(1, remaining * (1 - @exp(-22 * c.dt)));
            c.capScroll(scroll, offset + scroll_step);
        }
    }
    var request_index: usize = 0;
    while (request_index < t.chat.sent_requests.items.len and t.chat.sent_requests.items[request_index].end <= first_visible) request_index += 1;
    var outcome_index: usize = 0;
    while (outcome_index < t.chat.outcomes.items.len and t.chat.outcomes.items[outcome_index].end <= first_visible) outcome_index += 1;
    for (history[first_visible..end], first_visible..) |m, index| {
        ui.keyInt(c, index);
        if (m.role != .tool and m.content.len != 0) {
            const request = if (request_index > 0) t.chat.sent_requests.items[request_index - 1] else null;
            const model = if (m.role == .assistant and request != null and request.?.end == index) request.?.model else null;
            s.message(c, t, index, width, model);
        }
        if (m.role == .tool or m.tool_calls != null) @import("project.zig").activity(c, p, m);
        if (request_index < t.chat.sent_requests.items.len and t.chat.sent_requests.items[request_index].end == index + 1) {
            sentDetails(c, p, &t.chat, request_index);
            request_index += 1;
        }
        if (outcome_index < t.chat.outcomes.items.len and t.chat.outcomes.items[outcome_index].end == index + 1) {
            const outcome = t.chat.outcomes.items[outcome_index];
            outcome_index += 1;
            const reason: []const u8 = switch (outcome.kind) {
                .complete => continue,
                .stopped => "本轮已停止",
                .truncated => "回复已截断 · 达到模型输出限制",
                .denied => "本轮已结束 · 工具请求被拒绝",
                .tool_limit => "本轮已结束 · 达到工具调用上限",
                .context_limit => "本轮已结束 · 超出上下文预算",
                .failed => if (outcome.http_status == 0) "本轮请求失败" else c.print("本轮请求失败 · HTTP {d}", .{outcome.http_status}),
            };
            const row = ui.div(c).row().itemsCenter().gap(6);
            defer row.end();
            ui.icon(c, if (outcome.kind == .failed) "xmark.octagon" else "info.circle", .{
                .size = 12,
                .color = if (outcome.kind == .failed) c.theme.danger else p.hint,
            });
            ui.text(c, reason, .{ .size = 12, .color = if (outcome.kind == .failed) c.theme.danger else c.theme.muted, .wrap = true });
        }
    }
    if (end == history.len and t.chat.reply.items.len > 0) replyBody(c, p, t.chat.reply.items);
    ui.end(c);
    ui.key(c, c.print("composer-{d}", .{t.id}));
    const dock = ui.div(c).column().w(width).gap(8);
    defer dock.end();
    const above_end = !ui.scrollAtEnd(c, scroll);
    if (above_end) timelineFade(c, width, fade_height, overlap);
    if (!following and above_end and t.descent == null) {
        const jump = ui.div(c).absolute().offset(0, -38).w(width).row().justifyCenter().layer(2);
        defer jump.end();
        const pill = ui.div(c).control().size(30, 30).center().roundedFull().bg(p.elevated).border(p.outline).shadowMd().tooltip(i18n.tr(.to_bottom), .{});
        defer pill.end();
        c.addA11y(pill.index, .button, i18n.tr(.to_bottom), "", false, true);
        const it = c.interact(pill.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = pill.bg(p.inset);
        ui.icon(c, "chevron.down", .{ .size = 11, .weight = .semibold, .color = c.theme.text });
        if (it.clicked) {
            const offset = ui.scrollOffset(c, scroll, .y);
            const distance = ui.scrollMax(c, scroll) - offset;
            const duration = std.math.clamp(distance / 3200, 0.18, 0.55);
            t.descent = .{ .id = scroll, .offset = offset, .speed = distance / duration, .last_time = c.time };
            c.changed = true;
            c.animating = true;
        }
    }
    if (t.runtime.canResume(&t.chat)) {
        recoveryBar(s, c, p, t);
    }
    @import("project.zig").approval(c, p, &t.chat, &t.runtime);
    ui.key(c, "input");
    s.composer.draw(c, p, &t.chat, &t.runtime, &t.draft, width);
    if (t.chat.history.items.len != history.len) {
        t.page_end = null;
        t.jump_to_latest = true;
    }
}

fn recoveryBar(s: *Workbench, c: *ui.Context, p: Palette, t: *Thread) void {
    const bar = ui.div(c).row().wFull().wrapRows(2).itemsCenter().justifyBetween().gap(8).px(11).py(8).rounded(10).bg(p.inset).border(p.divider);
    defer bar.end();
    const summary = runtime.Recovery.inspect(c.alloc(), &t.chat, null) catch runtime.Recovery.Summary{};
    const label = if (summary.writes.len > 0)
        c.print("任务已暂停 · 已记录 {d} 次文件写入，续做前请核对", .{summary.writes.len})
    else if (summary.incomplete)
        "任务已暂停 · 部分写入记录无法确认"
    else
        "任务已暂停，可继续或紧凑续做";
    ui.text(c, label, .{ .size = 12, .color = c.theme.muted, .wrap = true });
    const actions = ui.div(c).row().itemsCenter().gap(6);
    defer actions.end();
    if (t.chat.project.len != 0 and ui.button(c, "核对文件", .{ .variant = .ghost, .size = 12 }).clicked) {
        s.files.owner = null;
        s.runtime_panel.requestRecoveryCheck(c, t.id, &t.chat, &t.runtime);
    }
    if (ui.button(c, "紧凑续做", .{ .variant = .secondary, .size = 12 }).clicked) {
        t.runtime.startTurn(&t.chat, s.composer.model.text(), runtime.Handoff.prompt, .handoff) catch |err| {
            t.chat.failure = err;
        };
        c.frameIn(0.033);
    }
    if (ui.button(c, "继续任务", .{ .variant = .primary, .size = 12 }).clicked) {
        t.runtime.startTurn(&t.chat, s.composer.model.text(), runtime.Handoff.prompt, .continuation) catch |err| {
            t.chat.failure = err;
        };
        c.frameIn(0.033);
    }
}

fn sentDetails(c: *ui.Context, p: Palette, chat: *Chat, index: usize) void {
    const record = chat.sent_requests.items[index];
    ui.key(c, c.print("sent-{d}", .{index}));
    const box = ui.div(c).column().wFull().gap(6);
    defer box.end();
    const state = c.state(struct { open: bool = false }, "sent");
    const label = if (record.first == 0) c.print("发送详情 · {d} 条消息", .{record.end}) else c.print("发送详情 · 已省略最早 {d} 条消息", .{record.first});
    {
        const trigger = ui.div(c).row().control().itemsCenter().gap(5).h(24).px(7).rounded(6);
        defer trigger.end();
        c.addA11y(trigger.index, .button, label, "", state.open, true);
        const it = c.interact(trigger.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = trigger.bg(p.hover);
        const fg = if (state.open or it.hovered) c.theme.text else p.hint;
        ui.icon(c, if (state.open) "chevron.down" else "chevron.right", .{ .size = 9, .color = fg });
        ui.text(c, label, .{ .size = 11.5, .color = fg });
        if (it.clicked) {
            state.open = !state.open;
            c.changed = true;
        }
    }
    if (!state.open) return;
    const card = ui.div(c).column().wFull().p(11).gap(7).rounded(9).bg(p.inset).border(c.theme.border);
    defer card.end();
    const usage = if (record.usage) |u| c.print("供应商报告的 Token：输入 {s} · 输出 {s} · 总计 {s}", .{
        if (u.prompt_tokens) |n| c.print("{d}", .{n}) else "—",
        if (u.completion_tokens) |n| c.print("{d}", .{n}) else "—",
        if (u.total_tokens) |n| c.print("{d}", .{n}) else "—",
    }) else "暂无供应商报告的 Token 用量";
    ui.text(c, usage, .{ .size = 12, .weight = .medium, .wrap = true, .color = c.theme.muted });
    const target = if (chat.changedEndpoint()) record.destination else chat.config.endpoint;
    ui.text(c, c.print("模型：{s}\n目标：{s}\n请求正文：{d} 字节 · 工具：{s}\n发送范围：第 {d} 至 {d} 条消息", .{ record.model, target, record.body_bytes, if (record.tools) "已启用" else "未启用", record.first + 1, record.end }), .{ .size = 12, .wrap = true, .leading = 1.4, .color = c.theme.muted });
    controls.divider(c, p);
    _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = 155 }, .gap = 6 }, c.print("sent-body-{d}", .{index}));
    defer ui.end(c);
    for (chat.history.items[record.first..record.end], record.first + 1..) |message_item, n| {
        const role: []const u8 = switch (message_item.role) {
            .user => "用户",
            .assistant => "助手",
            .tool => "工具",
        };
        ui.text(c, c.print("{d} · {s}", .{ n, role }), .{ .size = 11.5, .weight = .semibold, .color = c.theme.muted });
        if (message_item.tool_calls) |calls| ui.text(c, c.print("{s} · {s}\n{s}", .{ calls[0].id, calls[0].function.name, calls[0].function.arguments }), .{ .size = 12, .wrap = true, .mono = true });
        if (message_item.tool_call_id) |id| ui.text(c, id, .{ .size = 11.5, .color = p.hint });
        if (message_item.content.len != 0) ui.text(c, message_item.content, .{ .size = 12, .wrap = true, .mono = true });
    }
}

const turns_per_page = 24;
const Message = @import("../core/provider.zig").Message;

fn pageStart(history: []const Message, end: usize) usize {
    var remaining: usize = turns_per_page;
    var i = end;
    while (i > 0) {
        i -= 1;
        if (history[i].role != .user) continue;
        remaining -= 1;
        if (remaining == 0) return i;
    }
    return 0;
}

fn nextPage(history: []const Message, end: usize) ?usize {
    var count: usize = 0;
    for (history[end..], end..) |m, i| {
        if (m.role != .user) continue;
        if (count == turns_per_page) return i;
        count += 1;
    }
    return null;
}
