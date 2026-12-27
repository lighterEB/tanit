const nanoui = @import("nanoui");
const ui = nanoui.ui;

pub const panic = nanoui.panic;
pub const std_options = nanoui.std_options;
pub const std_options_debug_threaded_io = nanoui.std_options_debug_threaded_io;

const State = struct {
    input: ui.TextBuffer = .{},

    fn view(s: *State, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull().itemsCenter().justifyCenter().gap(20);
        defer root.end();
        ui.text(c, "Tanit", .{ .size = 36, .weight = .bold });
        _ = ui.textField(c, &s.input, .{ .placeholder = "输入文本", .size = 16 });
    }
};

pub fn main(init: nanoui.Init) u8 {
    run(init) catch |err| {
        nanoui.panic.call(@errorName(err), null);
    };
    return 0;
}

fn run(init: nanoui.Init) !void {
    var state: State = .{};
    const app = try nanoui.App.create(init, .{ .name = "Tanit" });
    defer app.destroy();
    defer state.input.deinit();
    _ = try app.newWindow(.{
        .title = "Tanit",
        .width = 960,
        .height = 640,
        .content = .{ .view = .init(&state, State.view) },
    });
    try app.run();
}
