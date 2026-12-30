//! One private web view per active workspace. The window owns the native page.
const std = @import("std");
const nano = @import("nanoui");
const mac = @import("builtin").os.tag == .macos;
const Dock = @This();

page: ?*nano.Page = null,
owner: ?usize = null,
slot: ?u64 = null,
failed: bool = false,
window: ?*nano.Window = null,

pub fn valid(url: []const u8) bool {
    if (url.len > 4095 or !(std.mem.startsWith(u8, url, "https://") or std.mem.startsWith(u8, url, "http://"))) return false;
    for (url) |ch| if (ch <= 32 or ch == 127 or ch == '\\') return false;
    const uri = std.Uri.parse(url) catch return false;
    return uri.host != null and uri.user == null and uri.password == null;
}

fn decide(_: ?*anyopaque, request: nano.PageNavigationRequest) nano.PageNavigationDecision {
    return if (!request.is_new_window and valid(request.url)) .allow else .cancel;
}

fn loadError(ctx: ?*anyopaque, _: []const u8, _: []const u8) void {
    const self: *Dock = @ptrCast(@alignCast(ctx.?));
    self.failed = true;
    if (self.window) |window| window.redraw();
}

pub fn open(self: *Dock, host: ?*nano.Window, id: usize, url: []const u8) !void {
    if (!valid(url)) return error.InvalidUrl;
    const window = host orelse return error.NoWindow;
    if (self.owner != id) self.close(window);
    self.failed = false;
    if (self.page == null) {
        const parent: ?*anyopaque = if (mac) (window.surface orelse return error.NoWindow).nsview else null;
        self.window = window;
        self.page = try window.dockPage(.{
            .parent = parent,
            .private = true,
            .inspectable = false,
            .defer_initial_load = true,
            .navigation_policy = .{ .decide = decide },
            .on_load_error = loadError,
            .on_load_error_ctx = self,
        });
        self.owner = id;
        self.place(null);
    }
    self.page.?.load(url);
}

pub fn place(self: *Dock, rect: ?nano.ui.Rect) void {
    const page = self.page orelse return;
    const hidden = if (rect) |r| r.w <= 0 or r.h <= 0 else true;
    if (rect) |r| if (!hidden) page.setFrame(r.x, r.y, r.w, r.h);
    if (mac) {
        nano.objc.msg(void, page.webview, "setHidden:", .{hidden});
    } else page.setHidden(hidden);
}

pub fn close(self: *Dock, window: *nano.Window) void {
    const page = self.page orelse return;
    self.* = .{};
    // WebView2 unregisters itself during destroy. WKWebView is registered
    // until window teardown unless explicitly removed here.
    if (mac) {
        const index = std.mem.findScalar(*nano.Page, window.docked.items, page) orelse return;
        _ = window.docked.swapRemove(index);
    }
    page.destroy();
}
