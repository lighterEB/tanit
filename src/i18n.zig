//! Desktop language preference and static, paired translations. No UI dependency.
const std = @import("std");
const catalogs = .{ @import("i18n/strings.zig").strings, @import("i18n/composer.zig").strings, @import("i18n/workspace.zig").strings, @import("i18n/shell.zig").strings };
pub const Key = blk: {
    @setEvalBranchQuota(100000);
    var count = 0;
    for (catalogs) |catalog| count += std.meta.fieldNames(@TypeOf(catalog)).len;
    var names: [count][:0]const u8 = undefined;
    var i = 0;
    for (catalogs) |catalog| {
        for (std.meta.fieldNames(@TypeOf(catalog))) |field| {
            names[i] = field;
            i += 1;
        }
    }
    break :blk @Enum(u16, .exhaustive, &names, &std.simd.iota(u16, count));
};
pub const Locale = enum { en, zh_cn };

pub const Language = enum {
    auto,
    en,
    zh_cn,

    pub fn parse(value: []const u8) Language {
        if (std.mem.eql(u8, value, "en")) return .en;
        if (std.mem.eql(u8, value, "zh-CN")) return .zh_cn;
        return .auto;
    }

    pub fn name(self: Language) []const u8 {
        return switch (self) {
            .auto => "auto",
            .zh_cn => "zh-CN",
            .en => "en",
        };
    }

    pub fn resolve(self: Language, system: Locale) Locale {
        return switch (self) {
            .auto => system,
            .en => .en,
            .zh_cn => .zh_cn,
        };
    }
};

pub fn fromTag(tag: []const u8) Locale {
    const primary = tag[0 .. std.mem.findAny(u8, tag, "-_.@") orelse tag.len];
    return if (std.ascii.eqlIgnoreCase(primary, "zh")) .zh_cn else .en;
}

pub fn detect(env: *const std.process.Environ.Map) Locale {
    // Explicit process override for deterministic desktop playback and snapshots.
    if (env.get("TANIT_UI_LANGUAGE")) |value| switch (Language.parse(value)) {
        .auto => {},
        else => |lang| return lang.resolve(.en),
    };
    var buf: [128]u8 = undefined;
    if (@import("i18n/system.zig").preferred(&buf)) |tag| return fromTag(tag);
    for ([_][]const u8{ "LC_ALL", "LC_MESSAGES", "LANG" }) |key| {
        if (env.get(key)) |tag| if (tag.len != 0) return fromTag(tag);
    }
    return .en;
}

// All desktop drawing and modal dialogs run on the UI thread. Each workbench
// selects its own locale at frame entry; workers only return data and errors.
threadlocal var current: Locale = .zh_cn;
pub fn select(locale: Locale) void {
    current = locale;
}

const table = blk: {
    @setEvalBranchQuota(100000);
    const fields = std.meta.fieldNames(Key);
    var result: [fields.len]@import("i18n/strings.zig").Pair = undefined;
    var i = 0;
    for (catalogs) |catalog| {
        for (std.meta.fieldNames(@TypeOf(catalog))) |field| {
            result[i] = @field(catalog, field);
            if (result[i].en.len == 0 or result[i].zh_cn.len == 0) @compileError("Missing translation: " ++ field);
            i += 1;
        }
    }
    break :blk result;
};

pub fn text(locale: Locale, key: Key) []const u8 {
    const pair = &table[@backingInt(key)];
    return switch (locale) {
        .en => pair.en,
        .zh_cn => pair.zh_cn,
    };
}

pub fn tr(key: Key) []const u8 {
    return text(current, key);
}

pub fn fmt(c: anytype, comptime key: Key, args: anytype) []const u8 {
    return switch (current) {
        inline else => |lang| c.print(comptime text(lang, key), args),
    };
}

test "system language matching respects primary subtags and explicit overrides" {
    for ([_][]const u8{ "zh", "ZH_CN.UTF-8", "zh-Hans-SG", "zh-Hant-TW", "zh-HK" }) |tag|
        try std.testing.expectEqual(Locale.zh_cn, fromTag(tag));
    for ([_][]const u8{ "zhx", "en-US", "C", "fr_CA", "" }) |tag|
        try std.testing.expectEqual(Locale.en, fromTag(tag));
    try std.testing.expectEqual(Locale.en, Language.parse("en").resolve(.zh_cn));
    try std.testing.expectEqual(Locale.zh_cn, Language.parse("zh-CN").resolve(.en));
    try std.testing.expectEqual(Locale.zh_cn, Language.parse("unknown").resolve(.zh_cn));
}
