const ui = @import("nanoui").ui;
const Color = ui.Color;

pub const Palette = struct {
    reading_size: f32 = 15,
    elevated: Color,
    outline: Color,
    focused: Color,
    bubble: Color,
    selection: Color,
    inset: Color,
    hint: Color,
    ring: Color,
    divider: Color,
    hover: Color,
    subtle: Color,
    active: Color,
    warning: Color,
    warning_bg: Color,
    success_bg: Color,
    danger_bg: Color,
    thinking: Color,
    vision: Color,
    fast: Color,

    pub fn effort(p: Palette, level: @import("../config.zig").Reasoning) Color {
        return switch (level) {
            .low => p.hint,
            .medium => p.ring,
            .high => p.thinking,
            .xhigh => p.vision,
            .max => p.fast,
        };
    }
};

pub fn apply(c: *ui.Context, dark: bool) Palette {
    const t = &c.theme;
    t.* = if (dark) .dark_theme else .light;
    t.background = if (dark) .hex(0x0e1014) else .hex(0xf2f3f5);
    t.surface = if (dark) .hex(0x15181e) else .white;
    t.surface_hover = if (dark) .hex(0x1f242e) else .hex(0xeaecef);
    t.border = if (dark) .hex(0x232731) else .hex(0xe3e5ea);
    t.text = if (dark) .hex(0xeceff4) else .hex(0x121418);
    t.muted = if (dark) .hex(0x959dae) else .hex(0x59606e);
    t.accent = if (dark) .hex(0xeaecef) else .hex(0x16181d);
    t.accent_hover = if (dark) .white else .hex(0x262a33);
    t.accent_text = if (dark) .hex(0x111318) else .hex(0xf8f9fb);
    t.track = if (dark) .hex(0x2d3340) else .hex(0xd6dae2);
    t.knob = .white;
    t.success = if (dark) .hex(0x36b37e) else .hex(0x186e4b);
    t.danger = if (dark) .hex(0xff7772) else .hex(0xb73733);
    t.danger_text = t.accent_text;
    const warning: Color = if (dark) .hex(0xd99b38) else .hex(0xb5761b);
    const ring: Color = if (dark) .hex(0x7aa7d9) else .hex(0x3b6ea5);
    t.warning = warning;
    t.info = ring;
    t.shadow = if (dark) .{ .a = 0.36 } else .{ .r = 15.0 / 255.0, .g = 18.0 / 255.0, .b = 26.0 / 255.0, .a = 0.08 };
    c.focus_ring = .{ .color = ring };
    return .{
        .thinking = if (dark) .hex(0xc3a5ff) else .hex(0x6941a5),
        .vision = if (dark) .hex(0xffa2cb) else .hex(0x993460),
        .fast = if (dark) .hex(0xf2ba68) else .hex(0x894809),
        .elevated = if (dark) .hex(0x1b1f27) else .white,
        .outline = if (dark) .hex(0x2d323e) else .hex(0xd8dce3),
        .focused = if (dark) .hex(0x454d60) else .hex(0xb6bcc8),
        .bubble = if (dark) .hex(0x191c22) else .hex(0xf7f8fa),
        .selection = if (dark) .hex(0x2b3039) else .hex(0xe1e5eb),
        .inset = if (dark) .hex(0x111419) else .hex(0xf6f7f9),
        .hint = if (dark) .hex(0x8994a6) else .hex(0x5f6674),
        .ring = ring,
        .divider = if (dark) .hex(0x20242d) else .hex(0xe9ebef),
        .hover = if (dark) Color.hex(0xeceff4).alpha(0.07) else Color.hex(0x121418).alpha(0.055),
        .subtle = if (dark) .hex(0x14171d) else .hex(0xeaecef),
        .active = if (dark) .hex(0x1d2129) else .white,
        .warning = warning,
        .warning_bg = warning.alpha(if (dark) 0.14 else 0.10),
        .success_bg = t.success.alpha(if (dark) 0.13 else 0.09),
        .danger_bg = t.danger.alpha(if (dark) 0.13 else 0.09),
    };
}
