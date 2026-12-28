const std = @import("std");
const Io = std.Io;
const workspace = @import("workspace.zig");
const Batch = @This();

pub const limit = 4;
paths: [limit][]const u8 = undefined,
count: usize = 0,

pub fn add(self: *Batch, path: []const u8) !void {
    if (self.count == limit) return error.InvalidArguments;
    try workspace.validate(path);
    for (self.paths[0..self.count]) |other| if (std.mem.eql(u8, other, path)) return error.InvalidArguments;
    self.paths[self.count] = path;
    self.count += 1;
}

const Item = struct {
    bytes: ?[]const u8 = null,
    failure: ?anyerror = null,

    fn load(item: *Item, io: Io, root: []const u8, path: []const u8) void {
        item.bytes = workspace.read(io, std.heap.page_allocator, root, path) catch |err| {
            item.failure = err;
            return;
        };
    }
};

pub const File = struct { path: []const u8, text: []const u8 };

// Never allocate concurrently from the caller's arena. Join even on spawn failure.
pub fn read(self: *const Batch, io: Io, arena: std.mem.Allocator, root: []const u8) ![]const File {
    const paths = self.paths[0..self.count];
    var items: [limit]Item = @splat(.{});
    defer for (items) |item| {
        if (item.bytes) |bytes| std.heap.page_allocator.free(bytes);
    };
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (paths, 0..) |path, i| try group.concurrent(io, Item.load, .{ &items[i], io, root, path });
    try group.await(io);
    for (items[0..self.count]) |item| if (item.failure) |err| return err;
    const files = try arena.alloc(File, self.count);
    for (files, paths, 0..) |*file, path, i| file.* = .{ .path = path, .text = try arena.dupe(u8, items[i].bytes.?) };
    return files;
}
