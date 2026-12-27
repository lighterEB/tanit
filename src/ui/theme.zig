const ui = @import("nanoui").ui;
const Color = ui.Color;

pub const Palette = struct {
    elevated: Color,
    outline: Color,
    focused: Color,
    bubble: Color,
    inset: Color,
    hint: Color,
    ring: Color,
};

pub fn apply(c: *ui.Context, dark: bool) Palette {
    const t = &c.theme;
    t.* = if (dark) .dark_theme else .light;
    t.background = if (dark) .hex(0x0e1014) else .hex(0xf2f3f5);
    t.surface = if (dark) .hex(0x15181e) else .white;
    t.border = if (dark) .hex(0x232731) else .hex(0xe3e5ea);
    t.text = if (dark) .hex(0xeceff4) else .hex(0x121418);
    t.muted = if (dark) .hex(0x959dae) else .hex(0x59606e);
    t.accent = if (dark) .hex(0xeaecef) else .hex(0x16181d);
    t.accent_hover = if (dark) .white else .hex(0x262a33);
    t.accent_text = if (dark) .hex(0x111318) else .hex(0xf8f9fb);
    t.success = if (dark) .hex(0x36b37e) else .hex(0x1e8759);
    t.danger = if (dark) .hex(0xe25b58) else .hex(0xc73e3a);
    t.danger_text = .white;
    const ring: Color = if (dark) .hex(0x7aa7d9) else .hex(0x3b6ea5);
    c.focus_ring = .{ .color = ring };
    return .{
        .elevated = if (dark) .hex(0x1b1f27) else .white,
        .outline = if (dark) .hex(0x2d323e) else .hex(0xd8dce3),
        .focused = if (dark) .hex(0x454d60) else .hex(0xb6bcc8),
        .bubble = if (dark) .hex(0x212630) else .hex(0xeef0f4),
        .inset = if (dark) .hex(0x111419) else .hex(0xf6f7f9),
        .hint = if (dark) .hex(0x636a79) else .hex(0x8c93a1),
        .ring = ring,
    };
}
