const std = @import("std");

// SSE events can span HTTP chunks, UTF-8 code points and multiple data lines.
pub const Events = struct {
    line: std.Io.Writer.Allocating,
    data: std.ArrayList(u8) = .empty,
    const limit = 1024 * 1024;

    pub fn init(allocator: std.mem.Allocator) Events {
        return .{ .line = .init(allocator) };
    }

    pub fn deinit(self: *Events) void {
        self.data.deinit(self.line.allocator);
        self.line.deinit();
    }

    // The returned slice is valid until the next call. EOF is not a completion marker.
    pub fn next(self: *Events, reader: *std.Io.Reader) ![]const u8 {
        self.data.clearRetainingCapacity();
        while (true) {
            self.line.clearRetainingCapacity();
            _ = try reader.streamDelimiterLimit(&self.line.writer, '\n', .limited(limit));
            if (try reader.takeByte() != '\n') return error.InvalidStream;
            const line = std.mem.trimEnd(u8, self.line.written(), "\r");
            if (line.len == 0) {
                if (self.data.items.len > 0) return self.data.items[0 .. self.data.items.len - 1];
                continue;
            }
            if (!std.mem.startsWith(u8, line, "data:")) continue;
            const value = if (std.mem.startsWith(u8, line, "data: ")) line[6..] else line[5..];
            if (self.data.items.len + value.len + 1 > limit) return error.StreamTooLong;
            try self.data.appendSlice(self.line.allocator, value);
            try self.data.append(self.line.allocator, '\n');
        }
    }
};
