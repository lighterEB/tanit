//! One in-memory baseline for the current task. Restored slices borrow Chat.restored.
const std = @import("std");
const Changes = @import("../core/changes.zig");
const Session = @import("session.zig");
const Tracking = @This();

arena: std.heap.ArenaAllocator,
base: ?Changes.Baseline = null,

pub fn deinit(self: *Tracking) void {
    self.arena.deinit();
}

pub fn install(self: *Tracking, next: *Tracking, session: ?*Session) void {
    std.mem.swap(Tracking, self, next);
    if (session) |s| s.changes = self.base;
}
