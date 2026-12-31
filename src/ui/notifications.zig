const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const kit = nanoui.kit;
const i18n = @import("../i18n.zig");
const controls = @import("controls.zig");
const Palette = @import("theme.zig").Palette;
const Notifications = @This();

pub const Position = enum { top_left, top_center, top_right, bottom_left, bottom_center, bottom_right };

pub const Options = struct {
    kind: kit.Status = .info,
    position: Position = .top_center,
    /// Seconds from first display. Zero keeps the message until dismissed.
    duration: f32 = 3,
};

const Entry = struct {
    id: u64,
    text: []u8,
    options: Options,
    since: ?f64 = null,
    dismissed: bool = false,
    condition: enum { event, active, previous } = .event,
};

// Nested views report to the window currently being built. The scope ends
// before we leave Workbench.view, including on early returns.
pub const Scope = struct {
    queue: *Notifications,
    allocator: std.mem.Allocator,
};
threadlocal var current: ?Scope = null;

pub fn bind(self: *Notifications, a: std.mem.Allocator) ?Scope {
    const previous = current;
    current = .{ .queue = self, .allocator = a };
    return previous;
}

pub fn restore(previous: ?Scope) void {
    current = previous;
}

pub fn emit(text: []const u8, kind: kit.Status) void {
    const scope = current orelse return;
    scope.queue.show(scope.allocator, text, .{ .kind = kind }) catch |err| std.log.warn("Unable to display notification: {t}", .{err});
}

// A condition may be reported every redraw. Only notify on its leading edge.
pub fn report(text: []const u8, options: Options) void {
    const scope = current orelse return;
    scope.queue.enqueue(scope.allocator, text, options, true) catch |err| std.log.warn("Unable to display notification: {t}", .{err});
}

entries: std.ArrayList(Entry) = .empty,
next_id: u64 = 1,

pub fn deinit(self: *Notifications, a: std.mem.Allocator) void {
    for (self.entries.items) |entry| a.free(entry.text);
    self.entries.deinit(a);
}

pub fn show(self: *Notifications, a: std.mem.Allocator, text: []const u8, options: Options) !void {
    try self.enqueue(a, text, options, false);
}

fn enqueue(self: *Notifications, a: std.mem.Allocator, text: []const u8, options: Options, recurring: bool) !void {
    if (text.len == 0) return;
    const condition: @FieldType(Entry, "condition") = if (recurring) .active else .event;
    for (self.entries.items) |*entry| {
        if (entry.options.position == options.position and entry.options.kind == options.kind and std.mem.eql(u8, entry.text, text)) {
            const repeated = recurring and entry.condition != .event;
            entry.condition = condition;
            if (repeated) return;
            entry.options = options;
            entry.since = null;
            entry.dismissed = false;
            return;
        }
    }
    const owned = try a.dupe(u8, text);
    errdefer a.free(owned);
    try self.entries.append(a, .{ .id = self.next_id, .text = owned, .options = options, .condition = condition });
    self.next_id += 1;
}

pub fn draw(self: *Notifications, a: std.mem.Allocator, c: *ui.Context, p: Palette) void {
    var positions: std.EnumSet(Position) = .{};
    var i: usize = 0;
    while (i < self.entries.items.len) {
        const entry = &self.entries.items[i];
        const expired = if (entry.since) |start| entry.options.duration > 0 and c.time - start >= entry.options.duration else false;
        const resolved = entry.condition == .previous;
        if (entry.condition == .active) {
            entry.condition = .previous;
        } else if (entry.dismissed or expired or (resolved and entry.options.duration == 0)) {
            a.free(self.entries.orderedRemove(i).text);
            continue;
        } else entry.condition = .event;
        if (expired) entry.dismissed = true;
        if (!entry.dismissed) positions.insert(entry.options.position);
        i += 1;
    }

    var it = positions.iterator();
    while (it.next()) |position| {
        ui.key(c, @tagName(position));
        const stack = ui.div(c).fixed().layer(50).column().sizeFull().px(16).pt(52).pb(16).gap(8);
        defer stack.end();
        _ = switch (position) {
            .top_left, .bottom_left => stack.itemsStart(),
            .top_center, .bottom_center => stack.itemsCenter(),
            .top_right, .bottom_right => stack.itemsEnd(),
        };
        switch (position) {
            .bottom_left, .bottom_center, .bottom_right => _ = stack.justifyEnd(),
            else => {},
        }
        for (self.entries.items) |*entry| {
            if (entry.dismissed or entry.options.position != position) continue;
            if (entry.since == null) {
                entry.since = c.time;
                ui.access.announce(c, entry.text);
            }
            if (entry.options.duration > 0) c.frameIn(@floatCast(entry.options.duration - (c.time - entry.since.?)));
            ui.keyInt(c, entry.id);
            const width = @max(96, @min(460, c.size.w - 32));
            const card = ui.div(c).row().itemsCenter().maxW(width).gap(8).pl(12).pr(5).py(4).rounded(11).glass(.{
                .style = .frost,
                .blur = 6,
                .tint = p.elevated.alpha(if (c.theme.dark) 0.64 else 0.74),
            }).border(p.outline.alpha(0.65)).shadowSm().occlude();
            defer card.end();
            const kind = entry.options.kind;
            if (kind != .neutral) ui.icon(c, kit.statusIcon(kind), .{ .size = 15, .color = kit.statusColor(kit.tokens(c), kind) });
            const body = ui.div(c).column().maxW(width - 80);
            ui.text(c, entry.text, .{ .size = 13, .wrap = true, .color = c.theme.text });
            body.end();
            if (controls.iconButton(c, p, "xmark", i18n.tr(.dismiss_notification), false)) entry.dismissed = true;
        }
    }
}
