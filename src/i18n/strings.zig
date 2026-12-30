//! Desktop copy, grouped by the surface that first uses each key.
pub const Pair = struct { zh_cn: []const u8, en: []const u8 };

pub const strings = .{
    .approve_clock = Pair{ .zh_cn = "允许查看本机日期和时间？", .en = "Allow access to the local date and time?" },
    .clock_details = Pair{ .zh_cn = "日期和时间将发送至 {s}。", .en = "The date and time will be sent to {s}." },
    .allow_once = Pair{ .zh_cn = "允许一次", .en = "Allow once" },
    .tools_off = Pair{ .zh_cn = "当前模型未启用工具调用，请在供应商与模型中配置。", .en = "Tool calls are off for this model. Configure them in Providers & models." },
    .cancel = Pair{ .zh_cn = "取消", .en = "Cancel" },
    .current_chat = Pair{ .zh_cn = "当前会话", .en = "Current chat" },
    .jobs_info = Pair{ .zh_cn = "允许模型请求启动后台命令。审批方式由当前对话的权限决定。", .en = "Let the model request background commands under this chat’s approval policy." },
    .tools_info = Pair{ .zh_cn = "允许模型使用工具。", .en = "Allow the model to use tools." },
    .access_picker = Pair{ .zh_cn = "更改权限", .en = "Change permissions" },
    .access_auto = Pair{ .zh_cn = "自动审批", .en = "Auto-approve" },
    .access_full = Pair{ .zh_cn = "完全访问", .en = "Full access" },
    .access_ask_detail = Pair{ .zh_cn = "操作前先征得你的同意。", .en = "Ask before each action." },
    .access_auto_detail = Pair{ .zh_cn = "查看时间、读取和搜索文件时不再询问。", .en = "Check the time, read files and search without asking." },
    .access_full_detail = Pair{ .zh_cn = "允许所有可用操作，无需询问。", .en = "Allow all available actions without asking." },
    .access_warning = Pair{ .zh_cn = "允许此对话直接修改文件、运行命令和使用外部服务？命令可访问项目外的文件，数据可能发送给外部服务。", .en = "Allow file changes, commands and external services without asking? Commands can access files outside the project and data may be shared with external services." },
    .access_confirm = Pair{ .zh_cn = "启用完全访问", .en = "Enable full access" },
    .file_policy = Pair{ .zh_cn = "点击加号旁的权限名称即可更改。重启后恢复为“每次询问”。", .en = "Change permissions next to the plus button. Restarts reset this to Ask each time." },
    .approve_each = Pair{ .zh_cn = "每次询问", .en = "Ask each time" },
    .command_policy = Pair{ .zh_cn = "命令以当前系统用户权限运行，可访问项目外的文件。", .en = "Commands run with your user permissions and can access files outside the project." },
    .workflow = Pair{ .zh_cn = "工作流", .en = "Workflow" },
    .to_bottom = Pair{ .zh_cn = "回到底部", .en = "Scroll to bottom" },
};
