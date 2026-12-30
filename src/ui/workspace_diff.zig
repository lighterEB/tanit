//! Render the host's bounded, UTF-8 Git output without changing the underlying patch.
const std = @import("std");
const ui = @import("nanoui").ui;
const i18n = @import("../i18n.zig");
const controls = @import("controls.zig");
const Palette = @import("theme.zig").Palette;

pub fn status(c: *ui.Context, p: Palette, text: []const u8, query: []const u8, message: *ui.TextBuffer) void {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    var count: usize = 0;
    var changes = false;
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "## ")) {
            const summary = ui.div(c).column().wFull().p(10).gap(7).rounded(9).bg(c.theme.surface).border(c.theme.border);
            defer summary.end();
            const branch = ui.div(c).row().wFull().itemsCenter().gap(6);
            ui.icon(c, "arrow.triangle.branch", .{ .size = 13, .color = p.hint });
            ui.text(c, line[3..], .{ .size = 12, .mono = true, .weight = .semibold, .wrap = true });
            branch.end();
            ui.text(c, i18n.tr(.ws_git_message), .{ .size = 12, .weight = .semibold });
            const field = ui.div(c).column().wFull().px(9).py(7).rounded(7).border(p.outline).bg(p.inset);
            _ = ui.textArea(c, message, .{ .size = 12, .min_lines = 3, .max_lines = 6, .submit_on_return = false, .placeholder = i18n.tr(.ws_git_placeholder), .caret_color = p.ring });
            field.end();
            if (ui.button(c, i18n.tr(.ws_git_copy), .{ .variant = .primary, .size = 12, .focusable = true, .disabled = std.mem.trim(u8, message.text(), " \t\r\n").len == 0 }).clicked) c.clipboard.write(c.clipboard.ctx, message.text());
            ui.text(c, i18n.tr(.git_review_hint), .{ .size = 11.5, .color = p.hint, .wrap = true });
            continue;
        }
        changes = true;
        if (std.ascii.findIgnoreCase(line, query) == null) continue;
        if (count == 1000) return limit(c, p);
        count += 1;
        const card = ui.div(c).row().wFull().itemsCenter().px(11).py(10).gap(8).rounded(9).bg(c.theme.surface).border(c.theme.border);
        defer card.end();
        c.node(card.index).style.selectable = true;
        const code = if (line.len >= 3 and line[2] == ' ') line[0..2] else "";
        const path = ui.div(c).column().grow();
        ui.text(c, if (code.len == 0) line else line[3..], .{ .size = 12, .mono = true, .wrap = true });
        path.end();
        if (code.len > 0) {
            const removed = std.mem.findScalar(u8, code, 'D') != null;
            controls.badge(c, code, if (removed) p.danger_bg else p.subtle, if (removed) c.theme.danger else c.theme.muted, null);
        }
    }
    if (count == 0) ui.text(c, i18n.tr(if (changes) .no_matches else .clean), .{ .size = 12, .color = p.hint });
}

fn limit(c: *ui.Context, p: Palette) void {
    ui.text(c, i18n.tr(.match_limit), .{ .size = 12, .wrap = true, .color = p.hint });
}

fn start(range: []const u8) ?usize {
    if (range.len < 2) return null;
    return std.fmt.parseInt(usize, std.mem.sliceTo(range[1..], ','), 10) catch null;
}

pub fn patch(c: *ui.Context, p: Palette, text: []const u8, query: []const u8) void {
    annotated(c, p, text, query, null);
}

pub fn annotated(c: *ui.Context, p: Palette, text: []const u8, query: []const u8, draft: ?*ui.TextBuffer) void {
    var count: usize = 0;
    var rest = text;
    while (rest.len > 0) {
        const end = if (std.mem.find(u8, rest, "\ndiff --git ")) |i| i + 1 else rest.len;
        const chunk = rest[0..end];
        rest = rest[end..];
        if (std.ascii.findIgnoreCase(chunk, query) == null) continue;
        if (count == 1000) return limit(c, p);
        var lines = std.mem.tokenizeScalar(u8, chunk, '\n');
        const title = lines.next() orelse continue;
        const box = ui.div(c).column().wFull().rounded(9).bg(c.theme.surface).border(c.theme.border).clip();
        defer box.end();
        const head = ui.div(c).row().wFull().itemsCenter().px(10).py(6).gap(6).bg(p.inset);
        const path = ui.div(c).column().grow();
        const raw = if (std.mem.startsWith(u8, title, "diff --git ")) title[11..] else title;
        // Only collapse identical a/ and b/ paths; preserve rename and quoted headers.
        const half = raw.len / 2;
        const name = if (raw.len >= 7 and raw.len % 2 == 1 and std.mem.startsWith(u8, raw, "a/") and std.mem.startsWith(u8, raw[half..], " b/") and std.mem.eql(u8, raw[2..half], raw[half + 3 ..])) raw[2..half] else raw;
        ui.text(c, name, .{ .mono = true, .size = 12, .weight = .semibold, .wrap = true });
        path.end();
        const added = std.mem.count(u8, chunk, "\n+") -| @as(usize, @intFromBool(std.mem.find(u8, chunk, "\n+++ ") != null));
        const deleted = std.mem.count(u8, chunk, "\n-") -| @as(usize, @intFromBool(std.mem.find(u8, chunk, "\n--- ") != null));
        if (added > 0) ui.text(c, c.print("+{d}", .{added}), .{ .size = 11, .color = c.theme.success });
        if (deleted > 0) ui.text(c, c.print("−{d}", .{deleted}), .{ .size = 11, .color = c.theme.danger });
        head.end();
        controls.divider(c, p);
        count += 1;
        var old: usize = 0;
        var new: usize = 0;
        var in_hunk = false;
        while (lines.next()) |line| {
            const hunk = std.mem.startsWith(u8, line, "@@ ");
            if (hunk) {
                var ranges = std.mem.tokenizeScalar(u8, line[3..], ' ');
                old = start(ranges.next() orelse "") orelse 0;
                new = start(ranges.next() orelse "") orelse 0;
                in_hunk = true;
            }
            const add = in_hunk and line[0] == '+';
            const del = in_hunk and line[0] == '-';
            const context = in_hunk and line[0] == ' ';
            const number = if (del) old else if (add or context) new else 0;
            if (del or context) old +|= 1;
            if (add or context) new +|= 1;
            if (std.ascii.findIgnoreCase(line, query) == null) continue;
            if (count == 1000) return limit(c, p);
            count += 1;
            const row = ui.div(c).row().wFull().px(8);
            defer row.end();
            if (add or del) _ = row.bg(if (add) p.success_bg else p.danger_bg);
            if (draft) |buffer| if (number != 0) {
                ui.keyInt(c, count);
                if (controls.iconButton(c, p, "plus", i18n.tr(.comment_line), false)) {
                    const quote = c.print("{s}{s}:{d}\n> {s}\n", .{ if (buffer.text().len == 0) "" else "\n", name, number, line });
                    if (buffer.insert(buffer.text().len, quote) != quote.len) {
                        controls.banner(c, p, i18n.tr(.draft_failed), .danger);
                    } else {
                        buffer.want_caret = buffer.text().len;
                        buffer.focus();
                    }
                    c.changed = true;
                }
            };
            const gutter = ui.div(c).row().w(if (number >= 1000) 46 else 26).pr(7).justifyEnd();
            if (number != 0) ui.text(c, c.print("{d}", .{number}), .{ .size = 10.5, .mono = true, .color = p.hint, .leading = 1.55 });
            gutter.end();
            const code = ui.div(c).column().grow();
            ui.text(c, line, .{ .size = 11.5, .mono = true, .wrap = true, .leading = 1.55, .color = if (add) c.theme.success else if (del) c.theme.danger else if (hunk) p.ring else if (!in_hunk) c.theme.muted else c.theme.text });
            code.end();
        }
    }
    if (count == 0) ui.text(c, i18n.tr(.no_matches), .{ .size = 12, .color = p.hint });
}
