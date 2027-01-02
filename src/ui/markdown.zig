//! Pure Markdown block parsing, inline rich-text spans, table tolerance,
//! math symbolization, and language-aware code highlighting for Tanit replies.
const std = @import("std");
const ui = @import("nanoui").ui;
const browser = @import("browser.zig");

const Text = []const u8;
const trim = std.mem.trim;
const trimStart = std.mem.trimStart;
const trimEnd = std.mem.trimEnd;

pub const max_columns = 12;
pub const max_links = 16;
pub const max_highlight_spans = 4096;

pub const Alignment = enum { left, center, right };

pub const Heading = struct {
    level: u8,
    text: Text,
};

pub const CodeBlock = struct {
    offset: usize,
    language: Text,
    body: Text,
};

pub const ListKind = union(enum) {
    bullet,
    ordered: Text,
    task: bool,
};

pub const ListItem = struct {
    indent: u8,
    kind: ListKind,
    text: Text,
};

pub const Table = struct {
    offset: usize,
    cols: usize,
    aligns: []const Alignment,
    headers: []const Text,
    rows: []const []const Text,
    col_weights: []const f32,
    col_widths: []const f32,
    desired_width: f32,
};

pub const Block = union(enum) {
    heading: Heading,
    divider,
    code: CodeBlock,
    math: Text,
    quote: Text,
    table: Table,
    list: []const ListItem,
    paragraph: Text,
};

pub const InlineOptions = struct {
    code_bg: ?ui.Color = null,
    code_color: ?ui.Color = null,
    link_color: ui.Color,
    strike_color: ?ui.Color = null,
    base_weight: ?ui.Weight = null,
    base_color: ?ui.Color = null,
};

pub const Rich = struct {
    text: Text,
    spans: []const ui.Span,
    links: []const Text,
};

pub const HighlightColors = struct {
    comment: ui.Color,
    string: ui.Color,
    number: ui.Color,
    keyword: ui.Color,
    addition: ui.Color,
    deletion: ui.Color,
};

const Line = struct {
    offset: usize,
    raw: Text,
};

fn splitLines(a: std.mem.Allocator, content: Text) ![]const Line {
    var list: std.ArrayList(Line) = .empty;
    var start: usize = 0;
    while (start <= content.len) {
        const nl = std.mem.findScalarPos(u8, content, start, '\n') orelse content.len;
        const line = trimEnd(u8, content[start..nl], "\r");
        try list.append(a, .{ .offset = start, .raw = line });
        if (nl == content.len) break;
        start = nl + 1;
    }
    return list.toOwnedSlice(a);
}

fn leadingSpaces(line: Text) struct { spaces: usize, bytes: usize } {
    var spaces: usize = 0;
    var bytes: usize = 0;
    while (bytes < line.len) : (bytes += 1) {
        if (line[bytes] == ' ') {
            spaces += 1;
        } else if (line[bytes] == '\t') {
            spaces += 2;
        } else break;
    }
    return .{ .spaces = spaces, .bytes = bytes };
}

fn isBlank(line: Text) bool {
    return trim(u8, line, " \t").len == 0;
}

const FenceOpen = struct {
    ch: u8,
    len: usize,
    language: Text,
};

fn parseFenceOpen(line: Text) ?FenceOpen {
    const lead = leadingSpaces(line);
    if (lead.spaces > 3) return null;
    const rest = line[lead.bytes..];
    if (rest.len < 3) return null;
    const ch = rest[0];
    if (ch != '`' and ch != '~') return null;
    var n: usize = 0;
    while (n < rest.len and rest[n] == ch) n += 1;
    if (n < 3) return null;
    const info = rest[n..];
    // CommonMark forbids backticks in the info string of a backtick fence so
    // inline spans like ```code``` at line start do not open a fenced block.
    if (ch == '`' and std.mem.findScalar(u8, info, '`') != null) return null;
    const lang_full = trim(u8, info, " \t");
    const lang_end = std.mem.findAny(u8, lang_full, " \t") orelse lang_full.len;
    return .{ .ch = ch, .len = n, .language = lang_full[0..lang_end] };
}

fn isFenceClose(line: Text, ch: u8, min_len: usize) bool {
    const lead = leadingSpaces(line);
    if (lead.spaces > 3) return false;
    const rest = line[lead.bytes..];
    var n: usize = 0;
    while (n < rest.len and rest[n] == ch) n += 1;
    if (n < min_len) return false;
    return isBlank(rest[n..]);
}

fn parseHeading(line: Text) ?Heading {
    const lead = leadingSpaces(line);
    if (lead.spaces > 3) return null;
    const rest = line[lead.bytes..];
    var level: usize = 0;
    while (level < rest.len and level < 6 and rest[level] == '#') level += 1;
    if (level == 0) return null;
    if (level < rest.len and rest[level] != ' ' and rest[level] != '\t') return null;
    var body = trim(u8, rest[level..], " \t");
    // Strip optional closing hash sequence preceded by whitespace.
    var end = body.len;
    while (end > 0 and body[end - 1] == '#') end -= 1;
    if (end < body.len and (end == 0 or body[end - 1] == ' ' or body[end - 1] == '\t')) {
        body = trimEnd(u8, body[0..end], " \t");
    }
    return .{ .level = @intCast(level), .text = body };
}

fn isDivider(line: Text) bool {
    const lead = leadingSpaces(line);
    if (lead.spaces > 3) return false;
    const rest = line[lead.bytes..];
    var marker: u8 = 0;
    var count: usize = 0;
    for (rest) |ch| {
        if (ch == ' ' or ch == '\t') continue;
        if (ch != '-' and ch != '*' and ch != '_') return false;
        if (marker == 0) marker = ch else if (marker != ch) return false;
        count += 1;
    }
    return count >= 3;
}

fn isQuoteLine(line: Text) bool {
    const lead = leadingSpaces(line);
    if (lead.spaces > 3) return false;
    return lead.bytes < line.len and line[lead.bytes] == '>';
}

fn stripQuoteMarker(line: Text) Text {
    const lead = leadingSpaces(line);
    if (lead.bytes >= line.len or line[lead.bytes] != '>') return line;
    var after = line[lead.bytes + 1 ..];
    if (after.len > 0 and (after[0] == ' ' or after[0] == '\t')) after = after[1..];
    return after;
}

const ParsedListLine = struct {
    indent: u8,
    raw_spaces: usize,
    kind: ListKind,
    text: Text,
};

fn parseListLine(line: Text) ?ParsedListLine {
    const lead = leadingSpaces(line);
    const rest = line[lead.bytes..];
    if (rest.len < 2) return null;
    const indent: u8 = @intCast(@min(4, lead.spaces / 2));
    if ((rest[0] == '-' or rest[0] == '*' or rest[0] == '+') and (rest[1] == ' ' or rest[1] == '\t')) {
        const after = trimStart(u8, rest[2..], " \t");
        if (after.len >= 3 and after[0] == '[' and after[2] == ']' and (after.len == 3 or after[3] == ' ' or after[3] == '\t')) {
            const mark = after[1];
            if (mark == ' ' or mark == 'x' or mark == 'X') {
                const body = if (after.len > 3) trimStart(u8, after[4..], " \t") else "";
                return .{
                    .indent = indent,
                    .raw_spaces = lead.spaces,
                    .kind = .{ .task = mark != ' ' },
                    .text = body,
                };
            }
        }
        return .{ .indent = indent, .raw_spaces = lead.spaces, .kind = .bullet, .text = after };
    }
    var digits: usize = 0;
    while (digits < rest.len and digits < 4 and std.ascii.isDigit(rest[digits])) digits += 1;
    if (digits > 0 and digits + 1 < rest.len and rest[digits] == '.' and (rest[digits + 1] == ' ' or rest[digits + 1] == '\t')) {
        return .{
            .indent = indent,
            .raw_spaces = lead.spaces,
            .kind = .{ .ordered = rest[0 .. digits + 1] },
            .text = trimStart(u8, rest[digits + 2 ..], " \t"),
        };
    }
    return null;
}

fn containsUnescapedPipe(line: Text) bool {
    var i: usize = 0;
    while (i < line.len) {
        const ch = line[i];
        if (ch == '\\' and i + 1 < line.len) {
            i += 2;
            continue;
        }
        if (ch == '`') {
            var k: usize = 0;
            while (i + k < line.len and line[i + k] == '`') k += 1;
            if (findClosingBackticks(line, i + k, k)) |close| {
                i = close + k;
                continue;
            }
            i += k;
            continue;
        }
        if (ch == '|') return true;
        i += 1;
    }
    return false;
}

fn stripOuterPipes(line: Text) struct { slice: Text, had_outer: bool } {
    var s = trim(u8, line, " \t");
    var had_outer = false;
    if (s.len > 0 and s[0] == '|') {
        s = s[1..];
        had_outer = true;
    }
    if (s.len > 0 and s[s.len - 1] == '|') {
        var backslashes: usize = 0;
        var j = s.len - 1;
        while (j > 0 and s[j - 1] == '\\') {
            backslashes += 1;
            j -= 1;
        }
        if (backslashes % 2 == 0) {
            s = s[0 .. s.len - 1];
            had_outer = true;
        }
    }
    return .{ .slice = s, .had_outer = had_outer };
}

fn parseTableAligns(a: std.mem.Allocator, line: Text) !?[]const Alignment {
    if (!containsUnescapedPipe(line)) return null;
    const stripped = stripOuterPipes(line);
    if (stripped.slice.len == 0) return null;
    var aligns: std.ArrayList(Alignment) = .empty;
    var parts = std.mem.splitScalar(u8, stripped.slice, '|');
    while (parts.next()) |raw| {
        const cell = trim(u8, raw, " \t");
        if (cell.len == 0) return null;
        const left_colon = cell[0] == ':';
        const right_colon = cell[cell.len - 1] == ':';
        const inner_start: usize = if (left_colon) 1 else 0;
        const inner_end: usize = if (right_colon and cell.len > inner_start) cell.len - 1 else cell.len;
        const dashes = cell[inner_start..inner_end];
        if (dashes.len == 0) return null;
        for (dashes) |d| if (d != '-') return null;
        const al: Alignment = if (left_colon and right_colon) .center else if (right_colon) .right else .left;
        try aligns.append(a, al);
        if (aligns.items.len > max_columns) return null;
    }
    if (aligns.items.len == 0) return null;
    if (aligns.items.len < 2 and !stripped.had_outer) return null;
    return try aligns.toOwnedSlice(a);
}

fn splitTableRow(a: std.mem.Allocator, line: Text) ![]const Text {
    const stripped = stripOuterPipes(line);
    const s = stripped.slice;
    var cells: std.ArrayList(Text) = .empty;
    var buf: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const ch = s[i];
        if (ch == '\\' and i + 1 < s.len and s[i + 1] == '|') {
            try buf.append(a, '|');
            i += 2;
            continue;
        }
        if (ch == '`') {
            var k: usize = 0;
            while (i + k < s.len and s[i + k] == '`') k += 1;
            if (findClosingBackticks(s, i + k, k)) |close| {
                // Inside inline code, unescaped pipes do not split cells, while
                // GFM escaped pipes (`\|`) still render as a literal pipe.
                const inner = s[i .. close + k];
                var j: usize = 0;
                while (j < inner.len) {
                    if (inner[j] == '\\' and j + 1 < inner.len and inner[j + 1] == '|') {
                        try buf.append(a, '|');
                        j += 2;
                    } else {
                        try buf.append(a, inner[j]);
                        j += 1;
                    }
                }
                i = close + k;
                continue;
            }
            try buf.appendSlice(a, s[i .. i + k]);
            i += k;
            continue;
        }
        if (ch == '|') {
            try cells.append(a, trim(u8, try buf.toOwnedSlice(a), " \t"));
            buf = .empty;
            i += 1;
            continue;
        }
        try buf.append(a, ch);
        i += 1;
    }
    try cells.append(a, trim(u8, try buf.toOwnedSlice(a), " \t"));
    return cells.toOwnedSlice(a);
}

fn normalizeRow(a: std.mem.Allocator, raw: []const Text, cols: usize) ![]const Text {
    const out = try a.alloc(Text, cols);
    for (0..cols) |idx| {
        out[idx] = if (idx < raw.len) raw[idx] else "";
    }
    return out;
}

fn displayUnits(cell: Text) f32 {
    var units: f32 = 0;
    var i: usize = 0;
    while (i < cell.len) {
        const ch = cell[i];
        if (ch == '[' and i + 1 < cell.len) {
            if (parseLink(cell, i)) |lnk| {
                units += displayUnits(lnk.label);
                i = lnk.end;
                continue;
            }
        }
        if ((ch == '*' or ch == '_' or ch == '~' or ch == '`')) {
            i += 1;
            continue;
        }
        if (ch < 0x80) {
            units += 1;
            i += 1;
        } else {
            const step = std.unicode.utf8ByteSequenceLength(ch) catch 1;
            units += 1.9;
            i += @min(step, cell.len - i);
        }
    }
    return units;
}

fn isTableStart(a: std.mem.Allocator, lines: []const Line, idx: usize) !?[]const Alignment {
    if (idx + 1 >= lines.len) return null;
    if (!containsUnescapedPipe(lines[idx].raw)) return null;
    const aligns = (try parseTableAligns(a, lines[idx + 1].raw)) orelse return null;
    const head_cells = try splitTableRow(a, lines[idx].raw);
    if (head_cells.len == 0) return null;
    return aligns;
}

fn isBlockStart(a: std.mem.Allocator, lines: []const Line, idx: usize) !bool {
    const line = lines[idx].raw;
    if (isBlank(line)) return true;
    if (parseFenceOpen(line) != null) return true;
    if (parseHeading(line) != null) return true;
    if (isDivider(line)) return true;
    if (isQuoteLine(line)) return true;
    if (parseListLine(line) != null) return true;
    const trimmed = trim(u8, line, " \t");
    if (std.mem.eql(u8, trimmed, "$$") or (trimmed.len >= 4 and std.mem.startsWith(u8, trimmed, "$$") and std.mem.endsWith(u8, trimmed, "$$"))) return true;
    if ((try isTableStart(a, lines, idx)) != null) return true;
    return false;
}

fn joinLines(a: std.mem.Allocator, items: []const Text) !Text {
    if (items.len == 0) return "";
    if (items.len == 1) return items[0];
    var buf: std.ArrayList(u8) = .empty;
    for (items, 0..) |line, idx| {
        if (idx > 0) try buf.append(a, '\n');
        try buf.appendSlice(a, line);
    }
    return buf.toOwnedSlice(a);
}

pub fn parseBlocks(a: std.mem.Allocator, content: Text) ![]const Block {
    const lines = try splitLines(a, content);
    var blocks: std.ArrayList(Block) = .empty;
    var i: usize = 0;

    while (i < lines.len) {
        const line = lines[i].raw;
        if (isBlank(line)) {
            i += 1;
            continue;
        }

        if (parseFenceOpen(line)) |fence| {
            const offset = lines[i].offset;
            i += 1;
            var body_lines: std.ArrayList(Text) = .empty;
            while (i < lines.len) : (i += 1) {
                if (isFenceClose(lines[i].raw, fence.ch, fence.len)) {
                    i += 1;
                    break;
                }
                try body_lines.append(a, lines[i].raw);
            }
            try blocks.append(a, .{ .code = .{
                .offset = offset,
                .language = fence.language,
                .body = try joinLines(a, body_lines.items),
            } });
            continue;
        }

        const trimmed = trim(u8, line, " \t");
        if (trimmed.len >= 4 and std.mem.startsWith(u8, trimmed, "$$") and std.mem.endsWith(u8, trimmed, "$$")) {
            try blocks.append(a, .{ .math = trim(u8, trimmed[2 .. trimmed.len - 2], " \t") });
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, trimmed, "$$")) {
            i += 1;
            var math_lines: std.ArrayList(Text) = .empty;
            while (i < lines.len) : (i += 1) {
                if (std.mem.eql(u8, trim(u8, lines[i].raw, " \t"), "$$")) {
                    i += 1;
                    break;
                }
                try math_lines.append(a, lines[i].raw);
            }
            try blocks.append(a, .{ .math = trim(u8, try joinLines(a, math_lines.items), " \t\n") });
            continue;
        }

        if (parseHeading(line)) |heading| {
            try blocks.append(a, .{ .heading = heading });
            i += 1;
            continue;
        }

        if (isDivider(line)) {
            try blocks.append(a, .divider);
            i += 1;
            continue;
        }

        if (try isTableStart(a, lines, i)) |aligns| {
            const offset = lines[i].offset;
            const raw_headers = try splitTableRow(a, lines[i].raw);
            const cols = @min(max_columns, @max(aligns.len, raw_headers.len));
            const final_aligns = try a.alloc(Alignment, cols);
            for (0..cols) |col| {
                final_aligns[col] = if (col < aligns.len) aligns[col] else .left;
            }
            const headers = try normalizeRow(a, raw_headers, cols);
            i += 2;
            var rows: std.ArrayList([]const Text) = .empty;
            while (i < lines.len) {
                const row_line = lines[i].raw;
                if (isBlank(row_line) or !containsUnescapedPipe(row_line)) break;
                if (parseFenceOpen(row_line) != null or parseHeading(row_line) != null or isDivider(row_line) or isQuoteLine(row_line) or parseListLine(row_line) != null) break;
                if ((try isTableStart(a, lines, i)) != null) break;
                const raw_row = try splitTableRow(a, row_line);
                try rows.append(a, try normalizeRow(a, raw_row, cols));
                i += 1;
            }
            const col_weights = try a.alloc(f32, cols);
            const col_widths = try a.alloc(f32, cols);
            var desired_width: f32 = 0;
            for (0..cols) |col| {
                var max_u = displayUnits(headers[col]);
                for (rows.items) |row| max_u = @max(max_u, displayUnits(row[col]));
                col_weights[col] = std.math.clamp(max_u / 10.0, 0.7, 3.6);
                const px = std.math.clamp(max_u * 8.6 + 26.0, 88.0, 320.0);
                col_widths[col] = px;
                desired_width += px;
            }
            try blocks.append(a, .{ .table = .{
                .offset = offset,
                .cols = cols,
                .aligns = final_aligns,
                .headers = headers,
                .rows = try rows.toOwnedSlice(a),
                .col_weights = col_weights,
                .col_widths = col_widths,
                .desired_width = desired_width,
            } });
            continue;
        }

        if (isQuoteLine(line)) {
            var quote_lines: std.ArrayList(Text) = .empty;
            while (i < lines.len and isQuoteLine(lines[i].raw)) : (i += 1) {
                try quote_lines.append(a, stripQuoteMarker(lines[i].raw));
            }
            try blocks.append(a, .{ .quote = try joinLines(a, quote_lines.items) });
            continue;
        }

        if (parseListLine(line)) |_| {
            var items: std.ArrayList(ListItem) = .empty;
            while (i < lines.len) {
                const parsed = parseListLine(lines[i].raw) orelse break;
                i += 1;
                var item_lines: std.ArrayList(Text) = .empty;
                try item_lines.append(a, parsed.text);
                while (i < lines.len and !isBlank(lines[i].raw)) {
                    const next_lead = leadingSpaces(lines[i].raw);
                    if (next_lead.spaces <= parsed.raw_spaces) break;
                    if (try isBlockStart(a, lines, i)) break;
                    try item_lines.append(a, trimStart(u8, lines[i].raw, " \t"));
                    i += 1;
                }
                try items.append(a, .{
                    .indent = parsed.indent,
                    .kind = parsed.kind,
                    .text = try joinLines(a, item_lines.items),
                });
            }
            try blocks.append(a, .{ .list = try items.toOwnedSlice(a) });
            continue;
        }

        var para_lines: std.ArrayList(Text) = .empty;
        try para_lines.append(a, line);
        i += 1;
        while (i < lines.len) {
            if (try isBlockStart(a, lines, i)) break;
            try para_lines.append(a, lines[i].raw);
            i += 1;
        }
        try blocks.append(a, .{ .paragraph = try joinLines(a, para_lines.items) });
    }

    return blocks.toOwnedSlice(a);
}

fn findClosingBackticks(s: Text, from: usize, count: usize) ?usize {
    var i = from;
    while (i < s.len) {
        if (s[i] != '`') {
            i += 1;
            continue;
        }
        var run: usize = 0;
        while (i + run < s.len and s[i + run] == '`') run += 1;
        if (run == count) return i;
        i += run;
    }
    return null;
}

const ParsedLink = struct {
    label: Text,
    url: Text,
    end: usize,
    is_image: bool,
};

fn parseLink(s: Text, start: usize) ?ParsedLink {
    var pos = start;
    var is_image = false;
    if (s[pos] == '!') {
        if (pos + 1 >= s.len or s[pos + 1] != '[') return null;
        is_image = true;
        pos += 1;
    }
    if (s[pos] != '[') return null;
    const label_start = pos + 1;
    var i = label_start;
    var bracket_depth: usize = 0;
    var label_end: ?usize = null;
    while (i < s.len) {
        const ch = s[i];
        if (ch == '\n') return null;
        if (ch == '\\' and i + 1 < s.len) {
            i += 2;
            continue;
        }
        if (ch == '`') {
            var k: usize = 0;
            while (i + k < s.len and s[i + k] == '`') k += 1;
            if (findClosingBackticks(s, i + k, k)) |close| {
                i = close + k;
                continue;
            }
            i += k;
            continue;
        }
        if (ch == '[') {
            bracket_depth += 1;
        } else if (ch == ']') {
            if (bracket_depth == 0) {
                label_end = i;
                break;
            }
            bracket_depth -= 1;
        }
        i += 1;
    }
    const close_bracket = label_end orelse return null;
    if (close_bracket + 1 >= s.len or s[close_bracket + 1] != '(') return null;
    var j = close_bracket + 2;
    var paren_depth: usize = 0;
    var close_paren: ?usize = null;
    while (j < s.len) {
        const ch = s[j];
        if (ch == '\n') return null;
        if (ch == '\\' and j + 1 < s.len) {
            j += 2;
            continue;
        }
        if (ch == '(') {
            paren_depth += 1;
        } else if (ch == ')') {
            if (paren_depth == 0) {
                close_paren = j;
                break;
            }
            paren_depth -= 1;
        }
        j += 1;
    }
    const end_paren = close_paren orelse return null;
    var url = trim(u8, s[close_bracket + 2 .. end_paren], " \t");
    if (url.len >= 2 and url[0] == '<' and url[url.len - 1] == '>') url = url[1 .. url.len - 1];
    return .{
        .label = s[label_start..close_bracket],
        .url = url,
        .end = end_paren + 1,
        .is_image = is_image,
    };
}

fn trimBareUrl(raw: Text) Text {
    var url = raw;
    while (url.len > 0) {
        const last = url[url.len - 1];
        if (last == '.' or last == ',' or last == ';' or last == ':' or last == '!' or last == '?') {
            url = url[0 .. url.len - 1];
            continue;
        }
        if (last == ')' and std.mem.countScalar(u8, url, '(') < std.mem.countScalar(u8, url, ')')) {
            url = url[0 .. url.len - 1];
            continue;
        }
        if (last == ']' and std.mem.countScalar(u8, url, '[') < std.mem.countScalar(u8, url, ']')) {
            url = url[0 .. url.len - 1];
            continue;
        }
        if (last == '}' and std.mem.countScalar(u8, url, '{') < std.mem.countScalar(u8, url, '}')) {
            url = url[0 .. url.len - 1];
            continue;
        }
        break;
    }
    return url;
}

fn isEscapablePunct(ch: u8) bool {
    return std.mem.findScalar(u8, "\\`*_{}[]()#+-.!|>~", ch) != null;
}

fn addLink(a: std.mem.Allocator, links: *std.ArrayList(Text), url: Text) !void {
    if (links.items.len >= max_links) return;
    for (links.items) |existing| {
        if (std.mem.eql(u8, existing, url)) return;
    }
    try links.append(a, url);
}

const InlineParser = struct {
    a: std.mem.Allocator,
    opts: InlineOptions,
    out: std.ArrayList(u8) = .empty,
    spans: std.ArrayList(ui.Span) = .empty,
    links: std.ArrayList(Text) = .empty,
    bold: bool = false,
    italic: bool = false,
    strike: bool = false,
    in_link: bool = false,
    run: usize = 0,

    fn currentWeight(self: *const InlineParser) ?ui.Weight {
        if (self.bold) return .bold;
        return self.opts.base_weight;
    }

    fn pushSpan(self: *InlineParser, start: usize, span: ui.Span) !void {
        if (self.out.items.len <= start) return;
        var s = span;
        s.start = @intCast(start);
        s.end = @intCast(self.out.items.len);
        try self.spans.append(self.a, s);
    }

    fn flush(self: *InlineParser) !void {
        const has_style = self.bold or self.italic or self.strike or self.in_link;
        if (has_style and self.out.items.len > self.run) {
            const color: ?ui.Color = if (self.in_link)
                self.opts.link_color
            else if (self.strike)
                self.opts.strike_color orelse self.opts.base_color
            else
                self.opts.base_color;
            try self.pushSpan(self.run, .{
                .start = 0,
                .end = 0,
                .weight = self.currentWeight(),
                .italic = self.italic,
                .strike = self.strike,
                .underline = self.in_link,
                .color = color,
            });
        }
        self.run = self.out.items.len;
    }

    fn parse(self: *InlineParser, s: Text) !void {
        var i: usize = 0;
        while (i < s.len) {
            const ch = s[i];
            if (ch == '\n') {
                try self.flush();
                self.bold = false;
                self.italic = false;
                self.strike = false;
                try self.out.append(self.a, '\n');
                self.run = self.out.items.len;
                i += 1;
                continue;
            }
            if (ch == '\\' and i + 1 < s.len and isEscapablePunct(s[i + 1])) {
                try self.out.append(self.a, s[i + 1]);
                i += 2;
                continue;
            }
            if (ch == '`') {
                var k: usize = 0;
                while (i + k < s.len and s[i + k] == '`') k += 1;
                if (findClosingBackticks(s, i + k, k)) |close| {
                    var code = s[i + k .. close];
                    if (code.len >= 2 and code[0] == ' ' and code[code.len - 1] == ' ' and trim(u8, code, " ").len > 0) {
                        code = code[1 .. code.len - 1];
                    }
                    try self.flush();
                    const start = self.out.items.len;
                    try self.out.appendSlice(self.a, code);
                    try self.pushSpan(start, .{
                        .start = 0,
                        .end = 0,
                        .mono = true,
                        .background = if (self.in_link) null else self.opts.code_bg,
                        .color = if (self.in_link) self.opts.link_color else self.opts.code_color,
                        .underline = self.in_link,
                        .strike = self.strike,
                        .weight = self.currentWeight(),
                    });
                    self.run = self.out.items.len;
                    i = close + k;
                    continue;
                }
                try self.out.appendSlice(self.a, s[i .. i + k]);
                i += k;
                continue;
            }
            if (!self.in_link and (ch == '[' or (ch == '!' and i + 1 < s.len and s[i + 1] == '['))) {
                if (parseLink(s, i)) |lnk| {
                    if (browser.valid(lnk.url)) {
                        try self.flush();
                        try addLink(self.a, &self.links, lnk.url);
                        const prev_link = self.in_link;
                        self.in_link = true;
                        const label_text = if (lnk.label.len > 0) lnk.label else lnk.url;
                        try self.parse(label_text);
                        try self.flush();
                        self.in_link = prev_link;
                        self.run = self.out.items.len;
                        i = lnk.end;
                        continue;
                    }
                    if (lnk.label.len > 0 and lnk.url.len > 0 and std.mem.findAny(u8, lnk.url, " \t") == null) {
                        try self.parse(lnk.label);
                        i = lnk.end;
                        continue;
                    }
                }
            }
            if (!self.in_link and (std.mem.startsWith(u8, s[i..], "https://") or std.mem.startsWith(u8, s[i..], "http://"))) {
                const prev_ok = i == 0 or !std.ascii.isAlphanumeric(s[i - 1]);
                if (prev_ok) {
                    const end = std.mem.findAnyPos(u8, s, i, " \t\r\n<>\"") orelse s.len;
                    const url = trimBareUrl(s[i..end]);
                    if (browser.valid(url)) {
                        try self.flush();
                        try addLink(self.a, &self.links, url);
                        const start = self.out.items.len;
                        try self.out.appendSlice(self.a, url);
                        try self.pushSpan(start, .{
                            .start = 0,
                            .end = 0,
                            .color = self.opts.link_color,
                            .underline = true,
                            .strike = self.strike,
                            .weight = self.currentWeight(),
                        });
                        self.run = self.out.items.len;
                        i += url.len;
                        continue;
                    }
                }
            }
            if (ch == '~' and i + 1 < s.len and s[i + 1] == '~') {
                const line_end = std.mem.findScalarPos(u8, s, i + 2, '\n') orelse s.len;
                if (self.strike or hasClosingPair(s[i + 2 .. line_end], "~~")) {
                    try self.flush();
                    self.strike = !self.strike;
                    i += 2;
                    continue;
                }
            }
            if ((ch == '*' or ch == '_') and i + 1 < s.len and s[i + 1] == ch) {
                const marker = s[i .. i + 2];
                const line_end = std.mem.findScalarPos(u8, s, i + 2, '\n') orelse s.len;
                const before_ok = ch == '*' or i == 0 or !std.ascii.isAlphanumeric(s[i - 1]);
                const after_ok = ch == '*' or i + 2 >= s.len or !std.ascii.isAlphanumeric(s[i + 2]);
                const opens = !self.bold and before_ok and i + 2 < line_end and s[i + 2] != ' ' and hasClosingPair(s[i + 2 .. line_end], marker);
                if ((self.bold and after_ok) or opens) {
                    try self.flush();
                    self.bold = !self.bold;
                    i += 2;
                    continue;
                }
            } else if (ch == '*' or ch == '_') {
                const line_end = std.mem.findScalarPos(u8, s, i + 1, '\n') orelse s.len;
                const before_ok = ch == '*' or i == 0 or !std.ascii.isAlphanumeric(s[i - 1]);
                const after_ok = ch == '*' or i + 1 >= s.len or !std.ascii.isAlphanumeric(s[i + 1]);
                const opens = !self.italic and before_ok and i + 1 < line_end and s[i + 1] != ' ' and hasClosingSingle(s[i + 1 .. line_end], ch);
                if (opens or (self.italic and after_ok)) {
                    try self.flush();
                    self.italic = !self.italic;
                    i += 1;
                    continue;
                }
            }
            try self.out.append(self.a, ch);
            i += 1;
        }
    }
};

fn hasClosingPair(slice: Text, marker: Text) bool {
    var pos: usize = 0;
    while (std.mem.findPos(u8, slice, pos, marker)) |idx| {
        if (idx > 0 and slice[idx - 1] == '\\') {
            pos = idx + 1;
            continue;
        }
        if (idx > 0 and slice[idx - 1] != ' ') return true;
        pos = idx + marker.len;
    }
    return false;
}

fn hasClosingSingle(slice: Text, ch: u8) bool {
    var j: usize = 0;
    while (std.mem.findScalarPos(u8, slice, j, ch)) |k| : (j = k + 1) {
        if (k > 0 and slice[k - 1] == '\\') continue;
        if (k + 1 < slice.len and slice[k + 1] == ch) {
            j = k + 1;
            continue;
        }
        if (k > 0 and slice[k - 1] != ' ') return true;
    }
    return false;
}

pub fn parseInline(a: std.mem.Allocator, src: Text, opts: InlineOptions) !Rich {
    var p: InlineParser = .{ .a = a, .opts = opts };
    try p.parse(src);
    try p.flush();
    return .{
        .text = try p.out.toOwnedSlice(a),
        .spans = try p.spans.toOwnedSlice(a),
        .links = try p.links.toOwnedSlice(a),
    };
}

pub fn formatMath(a: std.mem.Allocator, input: Text) Text {
    var text = input;
    const patterns = [_]Text{
        "\\leftrightarrow", "\\Rightarrow", "\\rightarrow", "\\leftarrow",
        "\\approx",         "\\subset",     "\\lambda",     "\\times",
        "\\equiv",          "\\delta",      "\\gamma",      "\\theta",
        "\\sigma",          "\\Delta",      "\\Omega",      "\\infty",
        "\\alpha",          "\\cdot",       "\\beta",       "\\sqrt",
        "\\sum",            "\\leq",        "\\geq",        "\\neq",
        "\\div",            "\\pm",         "\\pi",         "\\in",
        "\\le",             "\\ge",         "^2",           "^3",
    };
    const replacements = [_]Text{
        "↔",
        "⇒",
        "→",
        "←",
        "≈",
        "⊂",
        "λ",
        "×",
        "≡",
        "δ",
        "γ",
        "θ",
        "σ",
        "Δ",
        "Ω",
        "∞",
        "α",
        "·",
        "β",
        "√",
        "∑",
        "≤",
        "≥",
        "≠",
        "÷",
        "±",
        "π",
        "∈",
        "≤",
        "≥",
        "²",
        "³",
    };
    for (patterns, replacements) |pattern, value| {
        if (std.mem.find(u8, text, pattern) != null) {
            text = std.mem.replaceOwned(u8, a, text, pattern, value) catch return text;
        }
    }
    return text;
}

const LangFamily = enum {
    plain,
    diff,
    c_like,
    js_like,
    zig,
    rust,
    hash_comment,
    sql,
};

fn classifyLanguage(raw: Text) LangFamily {
    const lang = trim(u8, raw, " \t");
    if (lang.len == 0) return .plain;
    if (eqAnyIgnoreCase(lang, &.{ "diff", "patch" })) return .diff;
    if (eqAnyIgnoreCase(lang, &.{"zig"})) return .zig;
    if (eqAnyIgnoreCase(lang, &.{ "rs", "rust" })) return .rust;
    if (eqAnyIgnoreCase(lang, &.{ "js", "javascript", "ts", "typescript", "jsx", "tsx", "mjs", "cjs", "css", "scss", "php" })) return .js_like;
    if (eqAnyIgnoreCase(lang, &.{ "c", "cpp", "cc", "cxx", "h", "hpp", "java", "go", "golang", "swift", "kotlin", "kt", "cs", "csharp", "dart", "json", "jsonc" })) return .c_like;
    if (eqAnyIgnoreCase(lang, &.{ "py", "python", "sh", "bash", "zsh", "shell", "fish", "yaml", "yml", "toml", "rb", "ruby", "perl", "r", "dockerfile", "makefile", "ini", "conf", "env", "nix" })) return .hash_comment;
    if (eqAnyIgnoreCase(lang, &.{ "sql", "sqlite", "postgres", "postgresql", "mysql" })) return .sql;
    return .plain;
}

fn eqAnyIgnoreCase(value: Text, candidates: []const Text) bool {
    for (candidates) |cand| {
        if (std.ascii.eqlIgnoreCase(value, cand)) return true;
    }
    return false;
}

fn emitSpan(a: std.mem.Allocator, spans: *std.ArrayList(ui.Span), start: usize, end: usize, color: ui.Color) !void {
    if (end <= start or spans.items.len >= max_highlight_spans) return;
    try spans.append(a, .{ .start = @intCast(start), .end = @intCast(end), .color = color });
}

fn scanQuoted(text: Text, start: usize, quote: u8) usize {
    var i = start + 1;
    while (i < text.len and text[i] != '\n') {
        const b = text[i];
        i += 1;
        if (b == quote) break;
        if (b == '\\' and i < text.len) i += 1;
    }
    return i;
}

fn scanCharLiteral(text: Text, start: usize) ?usize {
    if (start + 2 >= text.len or text[start] != '\'') return null;
    var i = start + 1;
    if (text[i] == '\\') {
        i += 1;
        if (i >= text.len or text[i] == '\n') return null;
        if (text[i] == 'x' and i + 3 < text.len) {
            i += 3;
        } else if (text[i] == 'u' and i + 1 < text.len and text[i + 1] == '{') {
            i = (std.mem.findScalarPos(u8, text, i + 2, '}') orelse return null) + 1;
            if (i - start > 14) return null;
        } else {
            i += 1;
        }
    } else if (text[i] == '\n' or text[i] == '\'') {
        return null;
    } else {
        const step = std.unicode.utf8ByteSequenceLength(text[i]) catch return null;
        if (i + step >= text.len) return null;
        i += step;
    }
    if (i < text.len and text[i] == '\'') return i + 1;
    return null;
}

fn isKeyword(word: Text, family: LangFamily) bool {
    const c_words = "const var let pub fn func return try catch if else while for in switch case break continue struct enum union class interface impl trait type typedef use mod import export from async await defer errdefer comptime null nil undefined true false void bool int char float double usize isize i8 i16 i32 i64 u8 u16 u32 u64 f32 f64 self Self this new throw mut static unsafe where match loop package go chan map range default";
    const py_words = "def class import from return if elif else while for in try except finally with as pass break continue yield lambda async await True False None and or not is global nonlocal raise assert del";
    const sql_words = "select from where join left right inner outer full on as group by order having limit offset insert into values update set delete create table alter drop index view primary key foreign references not null default distinct union all and or in exists like case when then else end asc desc count sum avg min max";
    if (family == .sql) {
        var iter = std.mem.tokenizeScalar(u8, sql_words, ' ');
        while (iter.next()) |kw| if (std.ascii.eqlIgnoreCase(word, kw)) return true;
        return false;
    }
    const table = if (family == .hash_comment) py_words else c_words;
    var iter = std.mem.tokenizeScalar(u8, table, ' ');
    while (iter.next()) |kw| if (std.mem.eql(u8, word, kw)) return true;
    return false;
}

pub fn highlightCode(a: std.mem.Allocator, language: Text, code: Text, colors: HighlightColors) ![]const ui.Span {
    const family = classifyLanguage(language);
    if (family == .plain or code.len == 0) return &.{};
    var spans: std.ArrayList(ui.Span) = .empty;

    if (family == .diff) {
        var pos: usize = 0;
        while (pos < code.len and spans.items.len < max_highlight_spans) {
            const end = std.mem.findScalarPos(u8, code, pos, '\n') orelse code.len;
            const line = code[pos..end];
            if (std.mem.startsWith(u8, line, "@@")) {
                try emitSpan(a, &spans, pos, end, colors.keyword);
            } else if (std.mem.startsWith(u8, line, "+++") or std.mem.startsWith(u8, line, "---")) {
                try emitSpan(a, &spans, pos, end, colors.comment);
            } else if (std.mem.startsWith(u8, line, "+")) {
                try emitSpan(a, &spans, pos, end, colors.addition);
            } else if (std.mem.startsWith(u8, line, "-")) {
                try emitSpan(a, &spans, pos, end, colors.deletion);
            }
            pos = if (end < code.len) end + 1 else code.len;
        }
        return spans.toOwnedSlice(a);
    }

    var i: usize = 0;
    while (i < code.len and spans.items.len < max_highlight_spans) {
        const from = i;
        const ch = code[i];

        if (family == .hash_comment and ch == '#') {
            i = std.mem.findScalarPos(u8, code, i + 1, '\n') orelse code.len;
            try emitSpan(a, &spans, from, i, colors.comment);
            continue;
        }
        if (family == .sql and ch == '-' and i + 1 < code.len and code[i + 1] == '-') {
            i = std.mem.findScalarPos(u8, code, i + 2, '\n') orelse code.len;
            try emitSpan(a, &spans, from, i, colors.comment);
            continue;
        }
        if ((family == .c_like or family == .js_like or family == .zig or family == .rust) and ch == '/' and i + 1 < code.len and code[i + 1] == '/') {
            i = std.mem.findScalarPos(u8, code, i + 2, '\n') orelse code.len;
            try emitSpan(a, &spans, from, i, colors.comment);
            continue;
        }
        if ((family == .c_like or family == .js_like or family == .rust or family == .sql) and ch == '/' and i + 1 < code.len and code[i + 1] == '*') {
            i = if (std.mem.findPos(u8, code, i + 2, "*/")) |close| close + 2 else code.len;
            try emitSpan(a, &spans, from, i, colors.comment);
            continue;
        }
        if (ch == '"' and family != .sql) {
            i = scanQuoted(code, i, '"');
            try emitSpan(a, &spans, from, i, colors.string);
            continue;
        }
        if (ch == '\'') {
            if (family == .hash_comment or family == .js_like or family == .sql) {
                i = scanQuoted(code, i, '\'');
                try emitSpan(a, &spans, from, i, colors.string);
                continue;
            }
            if (family == .c_like or family == .zig or family == .rust) {
                if (scanCharLiteral(code, i)) |end| {
                    try emitSpan(a, &spans, from, end, colors.string);
                    i = end;
                    continue;
                }
            }
            i += 1;
            continue;
        }
        if (family == .js_like and ch == '`') {
            i = scanQuoted(code, i, '`');
            try emitSpan(a, &spans, from, i, colors.string);
            continue;
        }
        if (family == .zig and ch == '@' and i + 1 < code.len and (std.ascii.isAlphabetic(code[i + 1]) or code[i + 1] == '_')) {
            i += 1;
            while (i < code.len and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_')) i += 1;
            try emitSpan(a, &spans, from, i, colors.keyword);
            continue;
        }
        if (std.ascii.isDigit(ch)) {
            i += 1;
            while (i < code.len and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_' or code[i] == '.')) i += 1;
            try emitSpan(a, &spans, from, i, colors.number);
            continue;
        }
        if (std.ascii.isAlphabetic(ch) or ch == '_') {
            i += 1;
            while (i < code.len and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_')) i += 1;
            if (isKeyword(code[from..i], family)) {
                try emitSpan(a, &spans, from, i, colors.keyword);
            }
            continue;
        }
        i += 1;
    }

    return spans.toOwnedSlice(a);
}

fn expectOrderedSpans(spans: []const ui.Span, max_len: usize) !void {
    var prev_end: u32 = 0;
    for (spans) |s| {
        try std.testing.expect(s.start < s.end);
        try std.testing.expect(s.end <= max_len);
        try std.testing.expect(s.start >= prev_end);
        prev_end = s.end;
    }
}

test "blocks split headings, quotes, dividers, lists, and tables without blank lines" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const doc =
        \\# Title
        \\Intro line
        \\| Col A | Col B |
        \\|:---:|---:|
        \\| 1 | 2 |
        \\> outer quote
        \\>> nested quote
        \\- [ ] todo item
        \\- [x] done item
        \\1. first step
        \\  continued line
        \\***
        \\___
    ;
    const blocks = try parseBlocks(arena.allocator(), doc);
    try std.testing.expectEqual(@as(usize, 7), blocks.len);
    try std.testing.expectEqual(@as(u8, 1), blocks[0].heading.level);
    try std.testing.expectEqualStrings("Title", blocks[0].heading.text);
    try std.testing.expectEqualStrings("Intro line", blocks[1].paragraph);
    try std.testing.expectEqual(@as(usize, 2), blocks[2].table.cols);
    try std.testing.expectEqual(Alignment.center, blocks[2].table.aligns[0]);
    try std.testing.expectEqual(Alignment.right, blocks[2].table.aligns[1]);
    try std.testing.expectEqualStrings("outer quote\n> nested quote", blocks[3].quote);
    try std.testing.expectEqual(@as(usize, 3), blocks[4].list.len);
    try std.testing.expectEqual(false, blocks[4].list[0].kind.task);
    try std.testing.expectEqual(true, blocks[4].list[1].kind.task);
    try std.testing.expectEqualStrings("1.", blocks[4].list[2].kind.ordered);
    try std.testing.expectEqualStrings("first step\ncontinued line", blocks[4].list[2].text);
    try std.testing.expect(blocks[5] == .divider);
    try std.testing.expect(blocks[6] == .divider);
}

test "variable-length fences keep nested backticks and track distinct offsets" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const doc =
        \\````markdown
        \\```zig
        \\const x = 1;
        \\```
        \\````
        \\~~~sh
        \\echo hi
        \\~~~
        \\```inline``` stays a paragraph
    ;
    const blocks = try parseBlocks(arena.allocator(), doc);
    try std.testing.expectEqual(@as(usize, 3), blocks.len);
    try std.testing.expectEqualStrings("markdown", blocks[0].code.language);
    try std.testing.expectEqualStrings("```zig\nconst x = 1;\n```", blocks[0].code.body);
    try std.testing.expectEqualStrings("sh", blocks[1].code.language);
    try std.testing.expectEqualStrings("echo hi", blocks[1].code.body);
    try std.testing.expect(blocks[0].code.offset != blocks[1].code.offset);
    try std.testing.expectEqualStrings("```inline``` stays a paragraph", blocks[2].paragraph);
}

test "inline parsing cleans markdown links, ignores URLs in code, and supports strike and multibacktick" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const link_color = ui.Color.hex(0x3b6ea5);
    const rich = try parseInline(
        a,
        "See [OpenAI](https://openai.com), skip `https://ignored.example`, code `` `nested` ``, ~~old~~, snake_case, \\*esc\\*.",
        .{ .code_bg = ui.Color.hex(0xf0f0f0), .link_color = link_color },
    );
    try std.testing.expectEqualStrings(
        "See OpenAI, skip https://ignored.example, code `nested`, old, snake_case, *esc*.",
        rich.text,
    );
    try std.testing.expectEqual(@as(usize, 1), rich.links.len);
    try std.testing.expectEqualStrings("https://openai.com", rich.links[0]);
    try expectOrderedSpans(rich.spans, rich.text.len);

    var saw_link = false;
    var saw_nested_code = false;
    var saw_strike = false;
    for (rich.spans) |s| {
        const piece = rich.text[s.start..s.end];
        if (std.mem.eql(u8, piece, "OpenAI") and s.underline) saw_link = true;
        if (std.mem.eql(u8, piece, "`nested`") and s.mono) saw_nested_code = true;
        if (std.mem.eql(u8, piece, "old") and s.strike) saw_strike = true;
    }
    try std.testing.expect(saw_link and saw_nested_code and saw_strike);

    // Keep compatibility with ui_playback selection expectations.
    const playback = try parseInline(a, "**Tanit** 示例", .{ .link_color = link_color });
    try std.testing.expectEqualStrings("Tanit 示例", playback.text);
    try std.testing.expectEqual(@as(usize, 1), playback.spans.len);
    try std.testing.expectEqual(ui.Weight.bold, playback.spans[0].weight.?);
}

test "tables support escaped pipes, inline code pipes, and uneven row tolerance" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const doc =
        \\| Key | Expr | Note |
        \\|---|:---:|---:|
        \\| a \| b | `x | y` | `a \| b` |
        \\| short |
        \\| one | two | three | four |
        \\| A | B |
        \\|---|---|
        \\| 1 | 2 |
    ;
    const blocks = try parseBlocks(arena.allocator(), doc);
    try std.testing.expectEqual(@as(usize, 2), blocks.len);
    const tbl = blocks[0].table;
    try std.testing.expectEqual(@as(usize, 3), tbl.cols);
    try std.testing.expectEqual(@as(usize, 3), tbl.rows.len);
    try std.testing.expectEqualStrings("a | b", tbl.rows[0][0]);
    try std.testing.expectEqualStrings("`x | y`", tbl.rows[0][1]);
    try std.testing.expectEqualStrings("`a | b`", tbl.rows[0][2]);
    try std.testing.expectEqualStrings("", tbl.rows[1][1]);
    try std.testing.expectEqualStrings("three", tbl.rows[2][2]);
    try std.testing.expectEqual(@as(usize, 2), blocks[1].table.cols);
    try std.testing.expectEqual(@as(usize, 1), blocks[1].table.rows.len);
}

test "syntax highlighting separates comment styles and protects rust lifetimes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const colors: HighlightColors = .{
        .comment = ui.Color.hex(0x888888),
        .string = ui.Color.hex(0x228833),
        .number = ui.Color.hex(0xcc8800),
        .keyword = ui.Color.hex(0x3366cc),
        .addition = ui.Color.hex(0x11aa44),
        .deletion = ui.Color.hex(0xcc3333),
    };

    const c_code = "#include <stdio.h>\n// comment\nint x = 1;";
    const c_spans = try highlightCode(a, "c", c_code, colors);
    try expectOrderedSpans(c_spans, c_code.len);
    for (c_spans) |s| {
        const piece = c_code[s.start..s.end];
        if (std.mem.startsWith(u8, piece, "#include")) return error.HashMisclassifiedAsComment;
    }

    const rs_code = "fn get<'a>(x: &'a str) -> &'static str { \"ok\" }";
    const rs_spans = try highlightCode(a, "rust", rs_code, colors);
    try expectOrderedSpans(rs_spans, rs_code.len);
    var saw_ok = false;
    for (rs_spans) |s| {
        const piece = rs_code[s.start..s.end];
        if (std.mem.eql(u8, piece, "\"ok\"")) saw_ok = true;
        try std.testing.expect(!std.mem.startsWith(u8, piece, "'a"));
    }
    try std.testing.expect(saw_ok);

    const py_code = "# py comment\ndef f(): return 'hi'";
    const py_spans = try highlightCode(a, "python", py_code, colors);
    try expectOrderedSpans(py_spans, py_code.len);
    try std.testing.expectEqualStrings("# py comment", py_code[py_spans[0].start..py_spans[0].end]);

    const diff_code = "@@ -1,2 +1,2 @@\n-old\n+new";
    const diff_spans = try highlightCode(a, "diff", diff_code, colors);
    try expectOrderedSpans(diff_spans, diff_code.len);
    try std.testing.expectEqual(@as(usize, 3), diff_spans.len);
}
