const Pair = @import("strings.zig").Pair;

pub const strings = .{
    .ws_terminal = Pair{ .zh_cn = "后台任务", .en = "Background jobs" },
    .ws_browser = Pair{ .zh_cn = "浏览器", .en = "Browser" },
    .ws_browser_external = Pair{ .zh_cn = "在系统浏览器中打开", .en = "Open in default browser" },
    .ws_page_failed = Pair{ .zh_cn = "网页加载失败，请检查地址或使用系统浏览器。", .en = "Page failed to load. Check the address or use your default browser." },
    .ws_terminal_hint = Pair{ .zh_cn = "查看后台命令与输出", .en = "Inspect background commands and output" },
    .ws_browser_hint = Pair{ .zh_cn = "在工作区预览网页或使用系统浏览器", .en = "Preview a page here or open it externally" },
    .ws_browser_open = Pair{ .zh_cn = "打开", .en = "Open" },
    .ws_url = Pair{ .zh_cn = "输入 HTTP 或 HTTPS 网址", .en = "Enter an HTTP or HTTPS URL" },
    .ws_url_failed = Pair{ .zh_cn = "无法打开网页，请检查网址和默认浏览器。", .en = "Couldn't open the page. Check the URL and default browser." },
    .ws_changes = Pair{ .zh_cn = "本轮改动", .en = "Turn changes" },
    .ws_check = Pair{ .zh_cn = "写入核对", .en = "Check writes" },
    .ws_diffs = Pair{ .zh_cn = "工作区差异", .en = "Working tree diff" },
    .ws_git_message = Pair{ .zh_cn = "提交说明", .en = "Commit message" },
    .ws_git_placeholder = Pair{ .zh_cn = "概述本次变更…", .en = "Summarize these changes…" },
    .ws_git_copy = Pair{ .zh_cn = "复制提交说明", .en = "Copy commit message" },
    .git_review_hint = Pair{ .zh_cn = "在文件预览中暂存文件，切换到「已暂存」检查并提交。", .en = "Stage a file from its preview. Open Staged to review and commit." },
    .ws_needs_project = Pair{ .zh_cn = "请先选择项目目录", .en = "Choose a project folder first" },
    .ws_files_hint = Pair{ .zh_cn = "浏览与编辑项目中的目录与源码", .en = "Browse and edit project files" },
    .ws_terminal_note = Pair{ .zh_cn = "查看当前对话运行中的后台命令与输出。", .en = "Inspect background commands and output for this chat." },
};
