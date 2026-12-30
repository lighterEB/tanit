const ui = @import("nanoui").ui;
const prefix = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" stroke=\"currentColor\" fill=\"none\" stroke-width=\"1.65\" stroke-linecap=\"round\" stroke-linejoin=\"round\">";

pub const Icon = enum {
    branch,
    plus,
    check,
    pub fn draw(icon: Icon, c: *ui.Context, size: f32, color: ui.Color) void {
        const bytes: []const u8 = switch (icon) {
            .branch => prefix ++ "<circle cx=\"6\" cy=\"6\" r=\"2.5\"/><circle cx=\"18\" cy=\"6\" r=\"2.5\"/><circle cx=\"6\" cy=\"18\" r=\"2.5\"/><path d=\"M6 8.5v7M18 8.5c0 4-4 5-12 5\"/></svg>",
            .plus => prefix ++ "<line x1=\"12\" y1=\"5\" x2=\"12\" y2=\"19\"/><line x1=\"5\" y1=\"12\" x2=\"19\" y2=\"12\"/></svg>",
            .check => prefix ++ "<polyline stroke-width=\"2.4\" points=\"20 6 9 17 4 12\"/></svg>",
        };
        _ = ui.svg(c, .{ .key = @tagName(icon), .bytes = bytes, .size = size, .color = color });
    }
};
