const i18n = @import("../i18n.zig");
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");

pub fn select(c: *ui.Context, p: Palette, chat: *Chat, threads: anytype, id: usize) void {
    if (chat.project.len != 0) {
        {
            const pill = ui.div(c).row().itemsCenter().gap(5).h(24).px(9).roundedFull().bg(p.inset).border(p.divider);
            defer pill.end();
            ui.icon(c, "folder", .{ .size = 11, .color = c.theme.muted });
            ui.text(c, c.print("项目 · {s}", .{std.fs.path.basename(chat.project)}), .{ .size = 11.5, .weight = .medium, .color = c.theme.muted, .truncate = .ellipsis });
        }
        if (chat.history.items.len == 0) {
            const rm = ui.div(c).row().control().itemsCenter().gap(4).h(24).px(7).rounded(6);
            defer rm.end();
            c.addA11y(rm.index, .button, "移除项目", "", false, true);
            const it = c.interact(rm.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = rm.bg(p.hover);
            ui.text(c, "移除项目", .{ .size = 11.5, .color = if (it.hovered) c.theme.text else p.hint });
            if (it.clicked) {
                chat.allocator.free(chat.project);
                chat.project = "";
                c.changed = true;
            }
        }
    } else if (chat.history.items.len == 0) {
        const pick = ui.div(c).row().control().itemsCenter().gap(5).h(26).px(9).roundedFull().bg(p.inset).border(p.divider);
        defer pick.end();
        c.addA11y(pick.index, .button, "选择项目", "", false, true);
        const it = c.interact(pick.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = pick.bg(p.hover).border(p.outline);
        const fg = if (it.hovered) c.theme.text else c.theme.muted;
        ui.icon(c, "folder", .{ .size = 11.5, .color = fg });
        ui.text(c, "选择项目", .{ .size = 11.5, .weight = .medium, .color = fg });
        if (it.clicked) {
            c.changed = true;
            const paths = nanoui.dialog.open(chat.allocator, .{ .title = "选择项目目录", .files = false, .directories = true }) catch {
                chat.failure = error.ProjectSelection;
                return;
            } orelse return;
            defer nanoui.dialog.freePaths(chat.allocator, paths);
            if (paths.len == 0) return;
            chat.project = chat.allocator.dupe(u8, paths[0]) catch {
                chat.failure = error.OutOfMemory;
                return;
            };
            chat.failure = null;
        }
    }
    if (chat.history.items.len != 0 or chat.project.len != 0) return;
    for (threads) |t| {
        if (t.chat.project.len != 0) break;
    } else return;
    ui.key(c, c.print("recent-{d}", .{id}));
    const trigger = ui.div(c).row().control().itemsCenter().gap(4).px(8).h(26).roundedFull();
    const state = c.state(struct { open: bool = false }, "open");
    const it = c.interact(trigger.index, .{ .focusable = true });
    c.addA11y(trigger.index, .button, "最近项目", "", state.open, true);
    if (it.clicked) {
        state.open = !state.open;
        c.changed = true;
    }
    if (it.hovered or state.open or it.focus_visible) _ = trigger.bg(p.hover);
    const fg = if (it.hovered or state.open) c.theme.text else c.theme.muted;
    ui.text(c, "最近项目", .{ .size = 11.5, .weight = .medium, .color = fg });
    ui.icon(c, "chevron.down", .{ .size = 9, .color = p.hint });
    trigger.end();
    if (nanoui.kit.popover(c, "recent-projects", &state.open, c.rects.get(trigger.id()), .{ .width = @min(380, c.size.w - 32) })) |popup| {
        defer popup.end();
        _ = popup.div.bg(p.elevated).border(p.outline).gap(4);
        const head = ui.div(c).row().wFull().px(6).pb(4);
        ui.text(c, "选择已有会话的项目目录", .{ .size = 11.5, .weight = .semibold, .color = p.hint });
        head.end();
        controls.divider(c, p);
        var shown: [6][]const u8 = undefined;
        for (0..shown.len) |i| {
            var latest: ?usize = null;
            outer: for (threads, 0..) |t, index| {
                if (t.chat.project.len == 0) continue;
                for (shown[0..i]) |path| if (std.mem.eql(u8, path, t.chat.project)) continue :outer;
                if (latest == null or t.visited >= threads[latest.?].visited) latest = index;
            }
            const path = threads[latest orelse break].chat.project;
            shown[i] = path;
            const base = std.fs.path.basename(path);
            ui.key(c, path);
            const row = ui.div(c).column().control().wFull().px(8).py(6).gap(2).rounded(7);
            defer row.end();
            c.addA11y(row.index, .button, base, path, false, true);
            const rit = c.interact(row.index, .{ .focusable = true });
            if (rit.hovered or rit.focus_visible) _ = row.bg(p.hover);
            const top = ui.div(c).row().wFull().itemsCenter().gap(6);
            ui.icon(c, "folder", .{ .size = 12, .color = if (rit.hovered) c.theme.text else c.theme.muted });
            ui.text(c, base, .{ .size = 13, .weight = .medium, .color = c.theme.text, .truncate = .ellipsis });
            top.end();
            ui.text(c, path, .{ .size = 11, .mono = true, .color = p.hint, .truncate = .middle });
            if (rit.clicked) {
                chat.project = chat.allocator.dupe(u8, path) catch {
                    chat.failure = error.OutOfMemory;
                    return;
                };
                chat.failure = null;
                state.open = false;
                c.changed = true;
                return;
            }
        }
    }
}

pub fn approval(
    c: *ui.Context,
    p: Palette,
    chat: *Chat,
    controller: *@import("../runtime.zig").Controller,
) void {
    const request = controller.pendingApproval() orelse return;
    if (chat.stopping()) return;
    ui.keyInt(c, request.round);
    const op = request.request;
    const is_mcp = op.external != null;
    const is_process = op.process != null;
    const risky = op.kind == .command;
    const card = ui.div(c).column().wFull().p(12).gap(10).rounded(12).border(if (risky) p.warning.alpha(0.55) else p.outline).bg(p.elevated).shadowMd();
    defer card.end();

    {
        const header = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
        defer header.end();
        const left = ui.div(c).row().grow().itemsCenter().gap(7);
        const icon_name: []const u8 = if (is_mcp) "puzzlepiece.extension" else switch (op.kind) {
            .clock => "clock",
            .read => "doc.text",
            .edit => "pencil",
            .create => "plus.square",
            .search => "magnifyingglass",
            .command => "terminal",
        };
        ui.icon(c, icon_name, .{ .size = 14, .color = if (risky) p.warning else c.theme.text });
        const title: []const u8 = if (is_mcp)
            "调用外部 MCP 服务并将结果发给模型？"
        else if (is_process)
            switch (op.process.?) {
                .start => "启动后台命令并记录输出？非沙箱。",
                .output => "读取后台任务输出并发给模型？",
                .stop => "停止指定的后台任务？",
                .wait => "等待指定的后台任务结束？",
                .status => "查看指定的后台任务状态？",
            }
        else switch (op.kind) {
            .clock => i18n.tr(.approve_clock),
            .read => if (op.batch != null)
                "并发读取多份文件并将内容发给模型？"
            else if (op.range != null)
                "读取文件指定行并将内容发给模型？"
            else
                "读取文件并将内容发给模型？",
            .edit => if (op.edits != null) "确认一次替换文件中的多处文本？" else "确认替换文件中的一处文本？",
            .create => "确认创建新文件？",
            .search => if (op.lookup.?.mode == .filename) "搜索项目并发送匹配的文件路径？" else "搜索项目并发送匹配的路径和文本片段？",
            .command => if (@import("builtin").target.os.tag == .windows) "使用 cmd.exe 运行并发送输出？非沙箱。" else "使用 /bin/sh 运行并发送输出？非沙箱。",
        };
        ui.text(c, title, .{ .weight = .semibold, .size = 13.5, .wrap = true });
        left.end();
        if (risky) {
            controls.badge(c, if (is_mcp) "外部服务" else "非沙箱", p.warning_bg, c.theme.text, null);
        } else {
            controls.badge(c, "需确认", p.inset, c.theme.muted, p.divider);
        }
    }

    {
        const body = ui.div(c).column().wFull().p(9).rounded(8).bg(p.inset).border(p.divider);
        defer body.end();
        _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = if (op.kind == .read and op.batch == null or c.size.h < 560) 74 else 148 }, .gap = 5 }, c.print("approval-{d}", .{request.round}));
        defer ui.end(c);
        if (op.kind == .clock) {
            ui.text(c, i18n.fmt(c, .clock_details, .{chat.config.endpoint}), .{ .size = 12.5, .wrap = true, .color = c.theme.muted });
        } else if (op.external) |ext| {
            ui.text(c, c.print("工具：{s}\n参数：{s}\n结果发送至：{s}\n外部服务将以你的权限运行，请确认参数不含敏感信息。", .{ ext.name, ext.arguments, chat.config.endpoint }), .{ .mono = true, .wrap = true, .size = 12, .leading = 1.4, .color = c.theme.muted });
        } else if (op.process) |action| {
            if (action == .start) {
                ui.text(c, op.script, .{ .mono = true, .wrap = true, .size = 13.5, .color = c.theme.text });
                ui.text(c, c.print("工作目录：{s}\n命令可访问其他文件和网络。仅批准你理解并信任的命令。", .{chat.toolRoot()}), .{ .size = 12, .wrap = true, .leading = 1.4, .color = c.theme.danger });
            } else {
                const verb: []const u8 = switch (action) {
                    .output => "查看输出",
                    .stop => "停止",
                    .wait => "等待结束",
                    .status => "查看状态",
                    .start => unreachable,
                };
                ui.text(c, c.print("后台任务 #{d} · {s}\n发送至：{s}", .{ op.process_id orelse 0, verb, chat.config.endpoint }), .{ .size = 12.5, .wrap = true, .leading = 1.4, .color = c.theme.muted });
            }
        } else if (op.lookup) |q| {
            const filter_dir = q.directory orelse "（整个项目）";
            const filter_ext = q.extension orelse "（全部）";
            ui.text(c, c.print("搜索：{s}\n目录：{s} · 扩展名：{s}\n项目：{s}\n发送至：{s}\n跳过隐藏项、链接和常见依赖目录。不应用 .gitignore，结果可能包含敏感信息。", .{ q.query, filter_dir, filter_ext, chat.toolRoot(), chat.config.endpoint }), .{ .wrap = true, .size = 12.5, .leading = 1.4, .color = c.theme.muted });
        } else if (op.kind == .command) {
            ui.text(c, op.script, .{ .mono = true, .wrap = true, .size = 13.5, .color = c.theme.text });
            ui.text(c, c.print("工作目录：{s}\n输出发送至：{s}\n命令可访问其他文件和网络。仅批准你理解并信任的命令。", .{ chat.toolRoot(), chat.config.endpoint }), .{ .size = 12, .wrap = true, .leading = 1.4, .color = c.theme.danger });
        } else if (op.batch) |batch| {
            ui.text(c, c.print("项目：{s}\n发送至：{s}\n文件列表（{d} 份）：", .{ chat.toolRoot(), chat.config.endpoint, batch.count }), .{ .size = 12.5, .wrap = true, .leading = 1.4, .color = c.theme.muted });
            for (batch.paths[0..batch.count]) |path| {
                ui.text(c, c.print("• {s}", .{path}), .{ .mono = true, .wrap = true, .size = 12, .color = c.theme.text });
            }
        } else if (op.range) |range| {
            ui.text(c, c.print("项目：{s}\n文件：{s}（第 {d}–{d} 行）\n发送至：{s}", .{ chat.toolRoot(), op.path, range.start_line, range.end_line, chat.config.endpoint }), .{ .size = 12.5, .wrap = true, .leading = 1.4, .color = c.theme.muted });
        } else {
            ui.text(c, c.print("项目：{s}\n文件：{s}\n发送至：{s}", .{ chat.toolRoot(), op.path, chat.config.endpoint }), .{ .size = 12.5, .wrap = true, .leading = 1.4, .color = c.theme.muted });
        }
        if (op.edits) |edits| {
            for (edits, 1..) |item, i| {
                ui.text(c, c.print("第 {d} 处\n− 原文\n{s}", .{ i, item.old_text }), .{ .mono = true, .wrap = true, .size = 12, .color = c.theme.danger });
                ui.text(c, c.print("+ 新文本（{d} 字节）\n{s}", .{ item.new_text.len, item.new_text }), .{ .mono = true, .wrap = true, .size = 12, .color = c.theme.success });
            }
        } else {
            if (op.kind == .edit) ui.text(c, c.print("− 原文\n{s}", .{op.before}), .{ .mono = true, .wrap = true, .size = 12.5, .color = c.theme.danger });
            if (op.kind == .edit or op.kind == .create) ui.text(c, c.print("+ 新文本（{d} 字节）\n{s}", .{ op.after.len, op.after }), .{ .mono = true, .wrap = true, .size = 12.5, .color = c.theme.success });
        }
    }

    const actions = ui.div(c).row().wFull().justifyEnd().itemsCenter().gap(8);
    defer actions.end();
    if (ui.button(c, "拒绝", .{ .variant = .secondary, .size = 12.5, .focusable = true }).clicked) {
        controller.decide(chat, request.round, false) catch {};
    }
    if (op.kind == .read and op.batch == null and op.range == null) {
        if (ui.button(c, "本任务允许", .{ .variant = .secondary, .size = 12.5, .focusable = true }).clicked) {
            controller.grantReadAndApprove(chat, request.round, .task) catch {};
        }
    }
    const label: []const u8 = if (is_mcp)
        "确认调用"
    else if (is_process)
        "确认后台操作"
    else switch (op.kind) {
        .clock, .read => i18n.tr(.allow_once),
        .edit => "确认修改",
        .create => "确认创建",
        .search => "确认搜索",
        .command => "确认运行",
    };
    if (ui.button(c, label, .{ .variant = .primary, .size = 12.5, .focusable = true }).clicked) {
        controller.decide(chat, request.round, true) catch {};
    }
}

pub fn activity(c: *ui.Context, p: Palette, message: @import("../core/provider.zig").Message) void {
    const block = ui.div(c).column().wFull().px(12).py(9).gap(6).rounded(9).bg(p.inset).border(p.divider);
    defer block.end();
    if (message.tool_calls) |calls| {
        const call = calls[0];
        const head = ui.div(c).row().wFull().itemsCenter().gap(6);
        ui.icon(c, "wrench.and.screwdriver", .{ .size = 12, .color = c.theme.muted });
        ui.text(c, c.print("工具请求 · {s} · {s}", .{ call.function.name, call.id }), .{ .size = 12.5, .weight = .medium, .color = c.theme.text, .truncate = .ellipsis });
        head.end();
        ui.text(c, call.function.arguments, .{ .size = 12, .mono = true, .color = c.theme.muted, .wrap = true });
    } else {
        const details = c.state(struct { expanded: bool = false, status: ?[]const u8 = null, ok: bool = false, failed: bool = false }, "tool-details");
        const Result = @import("../core/tools.zig").Result;
        if (details.status == null) {
            const parsed = std.json.parseFromSliceLeaky(Result, c.alloc(), message.content, .{}) catch {
                ui.text(c, "无法解析工具记录。", .{ .color = c.theme.danger });
                return;
            };
            details.ok = parsed.status == .success;
            details.failed = parsed.status == .failed;
            details.status = switch (parsed.status) {
                .success => "成功",
                .failed => "失败",
                .denied => "已拒绝",
                .canceled => "已中断",
            };
        }
        const label = c.print("{s} · {s} · {s}", .{ details.status.?, message.tool_call_id.?, if (details.expanded) "收起结果" else "查看结果" });
        {
            const row = ui.div(c).row().control().wFull().itemsCenter().gap(7).py(2).rounded(6);
            defer row.end();
            c.addA11y(row.index, .button, label, "", details.expanded, true);
            const it = c.interact(row.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = row.bg(p.hover);
            ui.div(c).size(6, 6).roundedFull().bg(if (details.ok) c.theme.success else if (details.failed) c.theme.danger else p.hint).end();
            ui.text(c, label, .{ .size = 12.5, .weight = .medium, .color = if (it.hovered) c.theme.text else c.theme.muted, .truncate = .ellipsis });
            ui.div(c).grow().end();
            ui.icon(c, if (details.expanded) "chevron.down" else "chevron.right", .{ .size = 10, .color = p.hint });
            if (it.clicked) {
                details.expanded = !details.expanded;
                c.changed = true;
            }
        }
        if (details.expanded) {
            const result = std.json.parseFromSliceLeaky(@import("../core/tools.zig").Result, c.alloc(), message.content, .{}) catch {
                ui.text(c, "无法解析工具记录。", .{ .color = c.theme.danger });
                return;
            };
            controls.divider(c, p);
            const body = ui.div(c).column().wFull().pt(4);
            c.node(body.index).style.selectable = true;
            defer body.end();
            ui.text(c, result.text, .{ .size = 12, .mono = true, .wrap = true, .leading = 1.45 });
        }
    }
}
