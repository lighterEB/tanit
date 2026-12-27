const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Chat = @import("../core/chat.zig");

pub fn select(c: *ui.Context, chat: *Chat, threads: anytype, id: usize) void {
    if (chat.project.len != 0) {
        ui.text(c, c.print("项目 · {s}", .{std.fs.path.basename(chat.project)}), .{ .size = 12, .color = c.theme.muted, .truncate = .ellipsis });
        if (chat.history.items.len == 0 and ui.button(c, "移除项目", .{ .size = 12, .variant = .ghost }).clicked) {
            chat.allocator.free(chat.project);
            chat.project = "";
        }
    } else if (chat.history.items.len == 0 and ui.button(c, "选择项目", .{ .icon = "folder", .size = 12, .variant = .ghost }).clicked) {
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
    if (chat.history.items.len != 0 or chat.project.len != 0) return;
    for (threads) |t| {
        if (t.chat.project.len != 0) break;
    } else return;
    ui.key(c, c.print("recent-{d}", .{id}));
    const trigger = ui.div(c).row().control().itemsCenter().px(6).h(28).rounded(6);
    const state = c.state(struct { open: bool = false }, "open");
    const it = c.interact(trigger.index, .{ .focusable = true });
    c.addA11y(trigger.index, .button, "最近项目", "", state.open, true);
    if (it.clicked) {
        state.open = !state.open;
        c.changed = true;
    }
    if (it.hovered or state.open) _ = trigger.bg(c.theme.background);
    ui.text(c, "最近项目", .{ .size = 12, .color = c.theme.muted });
    trigger.end();
    if (nanoui.kit.popover(c, "recent-projects", &state.open, c.rects.get(trigger.id()), .{ .width = @min(380, c.size.w - 32) })) |popup| {
        defer popup.end();
        _ = popup.div.bg(c.theme.surface).border(c.theme.border);
        ui.text(c, "选择已有会话的项目目录", .{ .size = 12, .color = c.theme.muted });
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
            ui.key(c, path);
            if (ui.button(c, std.fs.path.basename(path), .{ .size = 13, .variant = .ghost, .focusable = true }).clicked) {
                chat.project = chat.allocator.dupe(u8, path) catch {
                    chat.failure = error.OutOfMemory;
                    return;
                };
                chat.failure = null;
                state.open = false;
                return;
            }
            ui.text(c, path, .{ .size = 11, .color = c.theme.muted, .truncate = .middle });
        }
    }
}

pub fn approval(c: *ui.Context, chat: *Chat) void {
    const request = chat.approval orelse return;
    if (chat.stopping()) return;
    ui.keyInt(c, request.round);
    const card = ui.div(c).column().wFull().p(10).gap(6).rounded(10).border(c.theme.border).bg(c.theme.background);
    defer card.end();
    const op = request.request;
    ui.text(c, switch (op.kind) {
        .read => "读取文件并将内容发给模型？",
        .edit => "确认替换文件中的一处文本？",
        .create => "确认创建新文件？",
        .search => if (op.lookup.?.mode == .filename) "搜索项目并发送匹配的文件路径？" else "搜索项目并发送匹配的路径和文本片段？",
        .command => if (@import("builtin").os.tag == .windows) "使用 cmd.exe 运行并发送输出？非沙箱。" else "使用 /bin/sh 运行并发送输出？非沙箱。",
    }, .{ .weight = .semibold, .size = 14 });
    {
        _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = if (op.kind == .read or c.size.h < 560) 76 else 155 }, .gap = 5 }, c.print("approval-{d}", .{request.round}));
        defer ui.end(c);
        if (op.lookup) |q| {
            ui.text(c, c.print("搜索：{s}\n项目：{s}\n发送至：{s}\n跳过隐藏项、链接和常见依赖目录。不应用 .gitignore，结果可能包含敏感信息。", .{ q.query, chat.project, chat.config.endpoint }), .{ .wrap = true, .size = 13 });
        } else if (op.kind == .command) {
            ui.text(c, op.script, .{ .mono = true, .wrap = true, .size = 14 });
            ui.text(c, c.print("工作目录：{s}\n输出发送至：{s}\n命令可访问其他文件和网络。仅批准你理解并信任的命令。", .{ chat.project, chat.config.endpoint }), .{ .size = 13, .wrap = true, .color = c.theme.danger });
        } else ui.text(c, c.print("项目：{s}\n文件：{s}\n发送至：{s}", .{ chat.project, op.path, chat.config.endpoint }), .{ .size = 13, .wrap = true });
        if (op.kind == .edit) ui.text(c, c.print("− 原文\n{s}", .{op.before}), .{ .mono = true, .wrap = true, .size = 13, .color = c.theme.danger });
        if (op.kind == .edit or op.kind == .create) ui.text(c, c.print("+ 新文本（{d} 字节）\n{s}", .{ op.after.len, op.after }), .{ .mono = true, .wrap = true, .size = 13, .color = c.theme.success });
    }
    const actions = ui.div(c).row().gap(8);
    defer actions.end();
    if (ui.button(c, "拒绝", .{ .focusable = true }).clicked) chat.decide(request.round, false);
    const label = switch (op.kind) {
        .read => "允许一次",
        .edit => "确认修改",
        .create => "确认创建",
        .search => "确认搜索",
        .command => "确认运行",
    };
    if (ui.button(c, label, .{ .variant = .primary, .focusable = true }).clicked) chat.decide(request.round, true);
}

pub fn activity(c: *ui.Context, message: @import("../core/provider.zig").Message) void {
    const block = ui.div(c).column().wFull().p(10).gap(6).rounded(8).bg(c.theme.background);
    defer block.end();
    if (message.tool_calls) |calls| {
        const call = calls[0];
        ui.text(c, c.print("工具请求 · {s} · {s}", .{ call.function.name, call.id }), .{ .size = 13, .weight = .medium });
        ui.text(c, call.function.arguments, .{ .size = 13, .wrap = true });
    } else {
        const details = c.state(struct { expanded: bool = false, status: ?[]const u8 = null }, "tool-details");
        const Result = @import("../core/tools.zig").Result;
        if (details.status == null) {
            const parsed = std.json.parseFromSliceLeaky(Result, c.alloc(), message.content, .{}) catch {
                ui.text(c, "无法解析工具记录。", .{ .color = c.theme.danger });
                return;
            };
            details.status = switch (parsed.status) {
                .success => "成功",
                .failed => "失败",
                .denied => "已拒绝",
                .canceled => "已中断",
            };
        }
        const label = c.print("{s} · {s} · {s}", .{ details.status.?, message.tool_call_id.?, if (details.expanded) "收起结果" else "查看结果" });
        if (ui.button(c, label, .{ .variant = .ghost, .size = 13 }).clicked) details.expanded = !details.expanded;
        if (details.expanded) {
            const result = std.json.parseFromSliceLeaky(@import("../core/tools.zig").Result, c.alloc(), message.content, .{}) catch {
                ui.text(c, "无法解析工具记录。", .{ .color = c.theme.danger });
                return;
            };
            const body = ui.div(c).column().wFull();
            c.node(body.index).style.selectable = true;
            defer body.end();
            ui.text(c, result.text, .{ .size = 13, .wrap = true });
        }
    }
}
