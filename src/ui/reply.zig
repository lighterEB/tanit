//! Native reply blocks. Only explicit clicks open remote links.
const std = @import("std");
const ui = @import("nanoui").ui;
const Palette = @import("theme.zig").Palette;
const i18n = @import("../i18n.zig");
const Text = []const u8;
const trim = std.mem.trim;

pub fn draw(c: *ui.Context, p: Palette, content: Text) void {
    var lines = std.mem.splitScalar(u8, content, '\n');
    var start: ?usize = null;
    var code: ?usize = null;
    var language: Text = "";
    while (lines.index) |offset| {
        const line = trim(u8, lines.next().?, " \t\r");
        const fence = std.mem.startsWith(u8, line, "```");
        if (code) |from| {
            if (fence) {
                snippet(c, p, language, content[from..offset]);
                code = null;
            }
            continue;
        }
        if (fence or line.len == 0 or std.mem.eql(u8, line, "---")) {
            if (start) |from| paragraph(c, p, content[from .. offset - 1]);
            start = null;
            if (fence) {
                code = lines.index orelse content.len;
                language = trim(u8, line[3..], " \t");
            } else if (line.len != 0) @import("controls.zig").divider(c, p);
        } else if (start == null) start = offset;
    }
    if (code) |from| snippet(c, p, language, content[from..]) else if (start) |from| paragraph(c, p, content[from..]);
}

fn paragraph(c: *ui.Context, p: Palette, text: Text) void {
    if (std.mem.find(u8, text, "|") != null and table(c, p, text)) return;
    const quoted = std.mem.startsWith(u8, text, "> ");
    const block = ui.div(c).column().wFull().gap(4);
    defer block.end();
    var body = text;
    if (quoted) {
        _ = block.bg(p.inset).px(12).py(7).rounded(6);
        body = std.mem.replaceOwned(u8, c.alloc(), text[2..], "\n> ", "\n") catch text;
    }
    var display: std.ArrayList(u8) = .empty;
    var links: [16]Text = undefined;
    var n: usize = 0;
    var pos: usize = 0;
    while (n < links.len) {
        const secure = std.mem.findPos(u8, body, pos, "https://") orelse body.len;
        const from = std.mem.findPos(u8, body[0..secure], pos, "http://") orelse secure;
        if (from == body.len) break;
        const markdown = from >= 2 and std.mem.eql(u8, body[from - 2 .. from], "](");
        const end = std.mem.findAnyPos(u8, body, from, " \t\r\n)<>\"") orelse body.len;
        const link = std.mem.trimEnd(u8, body[from..end], ".,;");
        if (!@import("browser.zig").valid(link)) break;
        links[n] = link;
        n += 1;
        if (markdown and end < body.len and body[end] == ')') {
            tryAppend(c, &display, body[pos..@max(pos, from - 1)]);
            pos = end + 1;
        } else {
            tryAppend(c, &display, body[pos..end]);
            pos = end;
        }
    }
    if (n != 0) {
        tryAppend(c, &display, body[pos..]);
        body = display.items;
    }
    const math = body.len >= 4 and std.mem.startsWith(u8, body, "$$") and std.mem.endsWith(u8, body, "$$");
    if (math) body = formula(c, trim(u8, body, "$\r\n "));
    ui.markdown.view(c, body, .{ .size = p.reading_size, .line_height = p.reading_size * 1.6, .wrap = true, .mono = math }, .{ .code_background = p.inset });
    for (links[0..n]) |url| source(c, p, url);
}

fn tryAppend(c: *ui.Context, out: *std.ArrayList(u8), text: Text) void {
    out.appendSlice(c.alloc(), text) catch return;
}

fn formula(c: *ui.Context, input: Text) Text {
    var text = input;
    for ([_]Text{ "\\times", "\\cdot", "\\sum", "\\sqrt", "\\pi", "\\alpha", "\\beta", "\\leq", "\\geq", "\\infty", "\\neq", "\\rightarrow", "^2", "^3" }, [_]Text{ "×", "·", "∑", "√", "π", "α", "β", "≤", "≥", "∞", "≠", "→", "²", "³" }) |pattern, value| {
        if (std.mem.find(u8, text, pattern) != null) text = std.mem.replaceOwned(u8, c.alloc(), text, pattern, value) catch return text;
    }
    return text;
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
    if (hit.clicked and !@import("nanoui").shell.openUrl(url)) @import("controls.zig").notify(i18n.tr(.source_failed), .danger);
    ui.icon(c, "globe", .{ .size = 11, .color = p.ring });
    ui.text(c, host, .{ .size = 12, .color = p.ring, .truncate = .middle });
}

fn table(c: *ui.Context, p: Palette, text: Text) bool {
    var rows = std.mem.splitScalar(u8, text, '\n');
    const head = trim(u8, rows.first(), " |");
    const line = rows.next() orelse return false;
    if (std.mem.find(u8, line, "---") == null or trim(u8, line, " |:-\r").len != 0) return false;
    const columns = std.mem.countScalar(u8, head, '|') + 1;
    if (columns < 2 or columns > 12) return false;
    while (rows.next()) |row| if (std.mem.countScalar(u8, trim(u8, row, " |"), '|') + 1 != columns) return false;
    rows.reset();
    var index: usize = 0;
    while (rows.next()) |raw| : (index += 1) {
        if (index == 1) continue;
        const row = ui.div(c).row().wFull().px(7).py(6).gap(8).rounded(4);
        defer row.end();
        if (index == 0 or index % 2 == 1) _ = row.bg(p.inset);
        var cells = std.mem.splitScalar(u8, trim(u8, raw, " |\r"), '|');
        while (cells.next()) |cell| {
            const box = ui.div(c).w(0).grow();
            defer box.end();
            ui.markdown.view(c, trim(u8, cell, " "), .{ .wrap = true, .size = p.reading_size - 1, .weight = if (index == 0) .semibold else .regular }, .{});
        }
    }
    return true;
}

fn snippet(c: *ui.Context, p: Palette, language: Text, text: Text) void {
    const card = ui.div(c).column().wFull().bg(p.inset).rounded(10).px(12).py(9).gap(6);
    defer card.end();
    const head = ui.div(c).row().wFull().itemsCenter().justifyBetween();
    ui.text(c, language, .{ .size = 12, .color = p.hint, .truncate = .middle });
    const until = &c.state(struct { value: f64 = 0 }, "copied-code").value;
    const copied = until.* > c.time;
    if (copied) c.frameIn(@floatCast(until.* - c.time));
    if (@import("controls.zig").iconButton(c, p, if (copied) "checkmark" else "doc.on.doc", i18n.tr(if (copied) .message_copied else .copy_code_block), false)) {
        c.clipboard.write(c.clipboard.ctx, text);
        until.* = c.time + 1.5;
        c.changed = true;
    }
    head.end();
    var spans: std.ArrayList(ui.Span) = .empty;
    var i: usize = 0;
    while (i < text.len and spans.items.len < 4096) {
        const from = i;
        const ch = text[i];
        i += 1;
        var color: ui.Color = undefined;
        if (ch == '#' or (ch == '/' and i < text.len and text[i] == '/')) {
            i = std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
            color = p.hint;
        } else if (ch == '"' or ch == '\'') {
            while (i < text.len and text[i] != '\n') {
                const b = text[i];
                i += 1;
                if (b == ch) break;
                if (b == '\\' and i < text.len) i += 1;
            }
            color = c.theme.success;
        } else if (std.ascii.isAlphanumeric(ch) or ch == '_') {
            while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_')) i += 1;
            if (std.ascii.isDigit(ch)) color = p.warning else {
                var keywords = std.mem.tokenizeScalar(u8, "const var let pub fn def class import from return try catch if else while for in true false null switch case struct enum async await function export break continue throw self void int string bool", ' ');
                while (keywords.next()) |word| {
                    if (std.mem.eql(u8, text[from..i], word)) break;
                } else continue;
                color = p.ring;
            }
        } else continue;
        spans.append(c.alloc(), .{ .start = @intCast(from), .end = @intCast(i), .color = color }) catch break;
    }
    ui.richText(c, text, spans.items, .{ .size = 13, .wrap = true, .mono = true, .leading = 1.55 });
}
