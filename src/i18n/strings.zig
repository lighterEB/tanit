//! Desktop copy, grouped by the surface that first uses each key.
pub const Pair = struct { zh_cn: []const u8, en: []const u8 };

pub const strings = .{
    .approve_clock = Pair{ .zh_cn = "允许查看本机日期和时间？", .en = "Allow access to the local date and time?" },
    .clock_details = Pair{ .zh_cn = "日期和时间将发送至 {s}。", .en = "The date and time will be sent to {s}." },
    .allow_once = Pair{ .zh_cn = "允许一次", .en = "Allow once" },
    .tools_off = Pair{ .zh_cn = "当前模型未启用工具调用，请在供应商与模型中配置。", .en = "Tool calls are off for this model. Configure them in Providers & models." },
};
