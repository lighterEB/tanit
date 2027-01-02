//! Native reply blocks. Only explicit clicks open remote links.
const std = @import("std");
const ui = @import("nanoui").ui;
const Palette = @import("theme.zig").Palette;
const i18n = @import("../i18n.zig");
const md = @import("markdown.zig");
const controls = @import("controls.zig");
const Icon = @import("composer_icons.zig").Icon;
const Text = []const u8;

const max_quote_depth = 4;

pub fn draw(c: *ui.Context, p: Palette, content: Text) void {
    drawDepth(c, p, content, 0);
}

fn drawDepth(c: *ui.Context, p: Palette, content: Text, depth: u8) void {
    const blocks = md.parseBlocks(c.alloc(), content) catch {
        ui.text(c, content, .{ .size = p.reading_size, .line_height = p.reading_size * 1.6, .wrap = true });
        return;
    };
    for (blocks, 0..) |block, idx| {
        switch (block) {
            .heading => |h| heading(c, p, h, idx == 0),
            .divider => {
                const wrap = ui.div(c).wFull().py(4);
                defer wrap.end();
                controls.divider(c, p);
            },
            .code => |code| snippet(c, p, code),
            .math => |body| mathBlock(c, p, body),
            .quote => |body| quoteBlock(c, p, body, depth),
            .table => |tbl| tableBlock(c, p, tbl),
            .list => |items| listBlock(c, p, items),
            .paragraph => |text| paragraph(c, p, text, null),
        }
    }
}

fn inlineCodeBg(c: *ui.Context) ui.Color {
    return if (c.theme.dark) ui.Color.hex(0xffffff).alpha(0.09) else ui.Color.hex(0x121418).alpha(0.065);
}

fn heading(c: *ui.Context, p: Palette, h: md.Heading, first: bool) void {
    const size: f32 = switch (h.level) {
        1 => p.reading_size + 7,
        2 => p.reading_size + 4,
        3 => p.reading_size + 2,
        4 => p.reading_size + 0.5,
        else => p.reading_size,
    };
    const top_pad: f32 = if (first) 0 else switch (h.level) {
        1 => 8,
        2 => 6,
        3 => 4,
        4 => 2,
        else => 0,
    };
    const weight: ui.Weight = if (h.level <= 2) .bold else .semibold;
    const base_color: ?ui.Color = if (h.level == 6) c.theme.muted else null;
    const wrap = ui.div(c).column().wFull().pt(top_pad).gap(5);
    defer wrap.end();
    const rich = md.parseInline(c.alloc(), h.text, .{
        .code_bg = inlineCodeBg(c),
        .link_color = p.ring,
        .base_weight = weight,
        .base_color = base_color,
    }) catch {
        ui.text(c, h.text, .{ .size = size, .weight = weight, .color = base_color, .line_height = size * 1.35, .wrap = true });
        return;
    };
    ui.richText(c, rich.text, rich.spans, .{
        .size = size,
        .weight = weight,
        .color = base_color,
        .line_height = size * 1.35,
        .wrap = true,
        .span_box = .{ .pad_x = 3, .inset_y = 2, .radius = 4 },
    });
    if (h.level <= 2) controls.divider(c, p);
    if (rich.links.len > 0) sourceChips(c, p, rich.links);
}

fn quoteBlock(c: *ui.Context, p: Palette, body: Text, depth: u8) void {
    const outer = ui.div(c).row().wFull().itemsStretch().bg(p.inset).rounded(6).pl(8).pr(12).py(8).gap(10);
    defer outer.end();
    const bar_color = if (depth == 0) p.ring.alpha(0.65) else p.outline;
    ui.div(c).w(3).rounded(1.5).bg(bar_color).end();
    const col = ui.div(c).column().w(0).grow().gap(6);
    defer col.end();
    if (depth < max_quote_depth) {
        drawDepth(c, p, body, depth + 1);
    } else {
        paragraph(c, p, body, c.theme.muted);
    }
}

fn listBlock(c: *ui.Context, p: Palette, items: []const md.ListItem) void {
    const col = ui.div(c).column().wFull().gap(5);
    defer col.end();
    for (items) |item| {
        const row = ui.div(c).row().wFull().itemsStart().gap(8).pl(@floatFromInt(@as(u32, item.indent) * 16));
        defer row.end();
        switch (item.kind) {
            .bullet => {
                const glyph: Text = switch (item.indent % 3) {
                    0 => "•",
                    1 => "◦",
                    else => "▪",
                };
                const marker = ui.div(c).row().w(14).justifyCenter();
                defer marker.end();
                ui.text(c, glyph, .{ .size = p.reading_size, .line_height = p.reading_size * 1.6, .color = p.hint });
            },
            .ordered => |label| {
                const marker = ui.div(c).row().minW(20).justifyEnd();
                defer marker.end();
                ui.text(c, label, .{ .size = p.reading_size - 0.5, .line_height = p.reading_size * 1.6, .color = p.hint, .tabular = true });
            },
            .task => |done| {
                const slot = ui.div(c).row().w(16).justifyCenter().pt(5);
                defer slot.end();
                var box = ui.div(c).size(14, 14).center().rounded(3.5);
                if (done) {
                    box = box.bg(p.ring);
                } else {
                    box = box.border(p.outline);
                }
                defer box.end();
                if (done) {
                    const check_color: ui.Color = if (c.theme.dark) .hex(0x0e1014) else .white;
                    Icon.check.draw(c, 9, check_color);
                }
            },
        }
        const content_col = ui.div(c).column().w(0).grow().gap(4);
        defer content_col.end();
        const done_color: ?ui.Color = switch (item.kind) {
            .task => |done| if (done) c.theme.muted else null,
            else => null,
        };
        paragraph(c, p, item.text, done_color);
    }
}

fn paragraph(c: *ui.Context, p: Palette, text: Text, base_color: ?ui.Color) void {
    const rich = md.parseInline(c.alloc(), text, .{
        .code_bg = inlineCodeBg(c),
        .link_color = p.ring,
        .strike_color = c.theme.muted,
        .base_color = base_color,
    }) catch {
        ui.text(c, text, .{ .size = p.reading_size, .line_height = p.reading_size * 1.6, .wrap = true, .color = base_color });
        return;
    };
    ui.richText(c, rich.text, rich.spans, .{
        .size = p.reading_size,
        .line_height = p.reading_size * 1.6,
        .wrap = true,
        .color = base_color,
        .span_box = .{ .pad_x = 3, .inset_y = 2, .radius = 4 },
    });
    if (rich.links.len > 0) sourceChips(c, p, rich.links);
}

fn sourceChips(c: *ui.Context, p: Palette, links: []const Text) void {
    const row = ui.div(c).row().wFull().wrapRows(6).gap(6);
    defer row.end();
    for (links) |url| source(c, p, url);
}

fn mathBlock(c: *ui.Context, p: Palette, body: Text) void {
    const box = ui.div(c).wFull().bg(p.inset).rounded(8).px(12).py(8);
    defer box.end();
    const formatted = md.formatMath(c.alloc(), body);
    ui.text(c, formatted, .{ .size = p.reading_size, .line_height = p.reading_size * 1.6, .wrap = true, .mono = true });
}

pub fn source(c: *ui.Context, p: Palette, url: Text) void {
    const uri = std.Uri.parse(url) catch return;
    if (!@import("browser.zig").valid(url)) return;
    const host = (uri.host orelse return).toRawMaybeAlloc(c.alloc()) catch return;
    const row = ui.div(c).control().row().itemsCenter().gap(5).px(7).h(24).rounded(6).tooltip(url, .{});
    defer row.end();
    c.addA11y(row.index, .button, url, "", false, true);
    const hit = c.interact(row.index, .{ .focusable = true });
    if (hit.hovered or hit.focus_visible) _ = row.bg(p.hover);
    if (hit.clicked and !@import("nanoui").shell.openUrl(url)) controls.notify(i18n.tr(.source_failed), .danger);
    ui.icon(c, "globe", .{ .size = 11, .color = p.ring });
    ui.text(c, host, .{ .size = 12, .color = p.ring, .truncate = .middle });
}

fn tableBlock(c: *ui.Context, p: Palette, tbl: md.Table) void {
    const wide = tbl.cols > 4 or tbl.desired_width > 560;
    const frame = ui.div(c).column().wFull().rounded(8).border(c.theme.border).clip();
    defer frame.end();
    if (wide) {
        ui.keyInt(c, tbl.offset ^ 0x7AB1E);
        const scroller = ui.div(c).row().wFull();
        c.node(scroller.index).style.scroll_x = true;
        defer scroller.end();
        const total_w = tbl.desired_width + @as(f32, @floatFromInt(tbl.cols -| 1)) * 10.0 + 20.0;
        const inner = ui.div(c).column().w(total_w);
        defer inner.end();
        renderTableRows(c, p, tbl, true);
    } else {
        renderTableRows(c, p, tbl, false);
    }
}

fn renderTableRows(c: *ui.Context, p: Palette, tbl: md.Table, fixed_widths: bool) void {
    renderTableRow(c, p, tbl, tbl.headers, true, false, fixed_widths);
    for (tbl.rows, 0..) |cells, r_idx| {
        controls.divider(c, p);
        renderTableRow(c, p, tbl, cells, false, r_idx % 2 == 1, fixed_widths);
    }
}

fn renderTableRow(c: *ui.Context, p: Palette, tbl: md.Table, cells: []const Text, is_header: bool, striped: bool, fixed_widths: bool) void {
    var row = ui.div(c).row().wFull().px(10).py(7).gap(10);
    if (is_header) {
        row = row.bg(p.subtle);
    } else if (striped) {
        row = row.bg(p.inset);
    }
    defer row.end();
    for (0..tbl.cols) |col| {
        const cell = if (fixed_widths)
            ui.div(c).w(tbl.col_widths[col])
        else blk: {
            const box = ui.div(c).w(0);
            c.node(box.index).style.grow = tbl.col_weights[col];
            break :blk box;
        };
        defer cell.end();
        const text_align: ui.TextAlign = switch (tbl.aligns[col]) {
            .left => .start,
            .center => .center,
            .right => .end,
        };
        const weight: ui.Weight = if (is_header) .semibold else .regular;
        const style: ui.TextStyle = .{
            .wrap = true,
            .size = p.reading_size - 1,
            .weight = weight,
            .text_align = text_align,
            .line_height = (p.reading_size - 1) * 1.45,
            .span_box = .{ .pad_x = 3, .inset_y = 1, .radius = 3 },
        };
        const rich = md.parseInline(c.alloc(), cells[col], .{
            .code_bg = inlineCodeBg(c),
            .link_color = p.ring,
            .strike_color = c.theme.muted,
            .base_weight = weight,
        }) catch {
            ui.text(c, cells[col], style);
            continue;
        };
        ui.richText(c, rich.text, rich.spans, style);
    }
}

fn snippet(c: *ui.Context, p: Palette, code: md.CodeBlock) void {
    ui.keyInt(c, code.offset ^ 0xB10C);
    const card = ui.div(c).column().wFull().bg(p.inset).border(c.theme.border).rounded(10).px(12).py(9).gap(6);
    defer card.end();
    const head = ui.div(c).row().wFull().itemsCenter().justifyBetween();
    ui.text(c, code.language, .{ .size = 12, .color = p.hint, .truncate = .middle });
    const until = &c.state(struct { value: f64 = 0 }, "copied-code").value;
    const copied = until.* > c.time;
    if (copied) c.frameIn(@floatCast(until.* - c.time));
    if (controls.iconButton(c, p, if (copied) "checkmark" else "doc.on.doc", i18n.tr(if (copied) .message_copied else .copy_code_block), false)) {
        c.clipboard.write(c.clipboard.ctx, code.body);
        until.* = c.time + 1.5;
        c.changed = true;
    }
    head.end();

    ui.keyInt(c, code.offset ^ 0xC0DE);
    const code_scroll = ui.div(c).row().wFull().pb(6);
    c.node(code_scroll.index).style.scroll_x = true;
    defer code_scroll.end();
    const lines_col = ui.div(c).column().gap(0);
    defer lines_col.end();
    const spans = md.highlightCode(c.alloc(), code.language, code.body, .{
        .comment = p.hint,
        .string = c.theme.success,
        .number = p.warning,
        .keyword = p.ring,
        .addition = c.theme.success,
        .deletion = c.theme.danger,
    }) catch &.{};
    const code_style: ui.TextStyle = .{ .size = 13, .wrap = false, .mono = true, .line_height = 20 };
    // Render one line per richText node because NanoUI's wrap=false layout
    // collapses newlines onto a single line.
    var line_start: usize = 0;
    var span_idx: usize = 0;
    while (line_start <= code.body.len) {
        const line_end = std.mem.findScalarPos(u8, code.body, line_start, '\n') orelse code.body.len;
        const line = code.body[line_start..line_end];
        if (line.len == 0) {
            ui.div(c).h(20).w(1).end();
        } else {
            var line_spans: std.ArrayList(ui.Span) = .empty;
            while (span_idx < spans.len and spans[span_idx].end <= line_start) span_idx += 1;
            var j = span_idx;
            while (j < spans.len and spans[j].start < line_end) : (j += 1) {
                const s = spans[j];
                const clipped_start = @max(s.start, @as(u32, @intCast(line_start))) - @as(u32, @intCast(line_start));
                const clipped_end = @min(s.end, @as(u32, @intCast(line_end))) - @as(u32, @intCast(line_start));
                if (clipped_end > clipped_start) {
                    var ls = s;
                    ls.start = clipped_start;
                    ls.end = clipped_end;
                    line_spans.append(c.alloc(), ls) catch break;
                }
            }
            ui.richText(c, line, line_spans.items, code_style);
        }
        if (line_end == code.body.len) break;
        line_start = line_end + 1;
    }
}

test "multiple code blocks keep independent copied states" {
    const State = struct {
        content: Text,
        fn view(self: *@This(), c: *ui.Context) void {
            const p = @import("theme.zig").apply(c, false);
            const root = ui.div(c).column().wFull().p(16).gap(12).bg(c.theme.surface);
            defer root.end();
            draw(c, p, self.content);
        }
    };
    const content =
        \\```zig
        \\const first = 1;
        \\```
        \\```python
        \\second = 2
        \\```
    ;
    var state: State = .{ .content = content };
    var window: ui.Tester = undefined;
    try window.init(std.testing.allocator, .init(&state, State.view), .{ .width = 640, .height = 480 });
    defer window.deinit();
    window.settle(0.2);

    var first_copy: ?ui.Rect = null;
    var copy_count: usize = 0;
    const copy_label = i18n.tr(.copy_code_block);
    const copied_label = i18n.tr(.message_copied);
    for (window.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, copy_label)) {
            if (first_copy == null) first_copy = window.ctx.rects.get(item.id);
            copy_count += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), copy_count);
    const rect = first_copy orelse return error.MissingCopyButton;
    window.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
    window.settle(0.1);

    try std.testing.expectEqualStrings("const first = 1;", window.clipboard.items);
    var after_copy: usize = 0;
    var after_copied: usize = 0;
    for (window.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, copy_label)) after_copy += 1;
        if (std.mem.eql(u8, item.label, copied_label)) after_copied += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), after_copied);
    try std.testing.expectEqual(@as(usize, 1), after_copy);
}

test {
    _ = @import("markdown.zig");
}
