const std = @import("std");
const windows = @import("builtin").os.tag == .windows;
const Io = std.Io;
const Child = std.process.Child;
const Allocator = std.mem.Allocator;
const Capture = @import("command/capture.zig");
pub const Manager = @import("command/manager.zig");

pub const Environment = struct {
    path: []const u8 = "/usr/bin:/bin:/usr/sbin:/sbin",
    home: ?[]const u8 = null,
    temp: ?[]const u8 = null,
    system_root: ?[]const u8 = null,

    pub fn fromMap(vars: *const std.process.Environ.Map) Environment {
        return .{
            .path = vars.get("PATH") orelse "",
            .home = vars.get(if (windows) "USERPROFILE" else "HOME"),
            .temp = vars.get(if (windows) "TEMP" else "TMPDIR"),
            .system_root = vars.get("SystemRoot"),
        };
    }
};

pub const Output = struct {
    term: Child.Term,
    stdout: []const u8,
    stderr: []const u8,
};

pub const Program = struct { name: []const u8, arguments: []const []const u8 };

// Start Windows children suspended: do not let the shell launch descendants
// until it belongs to the job. POSIX spawn creates a separate process group.
pub const Group = if (windows) struct {
    const w = std.os.windows;
    handle: w.HANDLE,
    extern "kernel32" fn CreateJobObjectW(?*anyopaque, ?[*:0]const u16) callconv(.winapi) ?w.HANDLE;
    extern "kernel32" fn AssignProcessToJobObject(w.HANDLE, w.HANDLE) callconv(.winapi) i32;
    extern "kernel32" fn TerminateJobObject(w.HANDLE, u32) callconv(.winapi) i32;

    pub fn init(child: *Child) !Group {
        const job = CreateJobObjectW(null, null) orelse return error.JobUnavailable;
        errdefer w.CloseHandle(job);
        if (AssignProcessToJobObject(job, child.id.?) == 0) return error.JobUnavailable;
        if (w.ntdll.NtResumeThread(child.thread_handle, null) != .SUCCESS) return error.JobUnavailable;
        return .{ .handle = job };
    }

    pub fn stop(g: Group) bool {
        return TerminateJobObject(g.handle, 1) != 0;
    }

    pub fn close(g: Group) bool {
        w.CloseHandle(g.handle);
        return true;
    }
} else struct {
    pid: std.posix.pid_t,
    verify_exit: bool = false,

    pub fn init(child: *Child) !Group {
        return .{ .pid = child.id.? };
    }

    pub fn stop(g: *Group) bool {
        std.posix.kill(-g.pid, .KILL) catch |err| switch (err) {
            error.ProcessNotFound => {},
            // Darwin may return EPERM while a group leader is exiting. Verify
            // after reaping it, not while the exit status is still pending.
            error.PermissionDenied => g.verify_exit = true,
            else => return false,
        };
        return true;
    }

    pub fn close(g: Group) bool {
        return !g.verify_exit or std.posix.errno(std.posix.system.kill(-g.pid, @fromBackingInt(0))) == .SRCH;
    }
};

pub const Transcript = struct {
    pipes: [2]Capture = .{ .{}, .{} },
    mutex: Io.Mutex = .init,

    fn append(self: *Transcript, io: Io, i: usize, bytes: []const u8) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.pipes[i].append(bytes);
    }
};

pub fn drain(io: Io, child: *Child, transcript: *Transcript) !void {
    // MultiReader can grow its buffers before handing back a full read.
    // Re-arm fixed buffers instead: only the caller's deadline and cancellation
    // limit execution, not the number of bytes written by the command.
    var storage: [2]Io.Operation.Storage = undefined;
    var batch = Io.Batch.init(&storage);
    defer batch.cancel(io);
    var buffers: [2][8192]u8 = undefined;
    var vectors = [2][1][]u8{ .{&buffers[0]}, .{&buffers[1]} };
    const files = [_]Io.File{ child.stdout.?, child.stderr.? };
    for (files, 0..) |file, i| {
        batch.addAt(@intCast(i), .{ .file_read_streaming = .{ .file = file, .data = &vectors[i] } });
    }
    var remaining: usize = files.len;
    while (remaining != 0) {
        try batch.awaitConcurrent(io, .none);
        while (batch.next()) |op| {
            const n = op.result.file_read_streaming catch |err| switch (err) {
                error.EndOfStream => {
                    remaining -= 1;
                    continue;
                },
                else => return err,
            };
            const i = op.index;
            transcript.append(io, i, buffers[i][0..n]);
            batch.addAt(i, .{ .file_read_streaming = .{ .file = files[i], .data = &vectors[i] } });
        }
    }
}

fn collect(io: Io, arena: Allocator, child: *Child, done: *Io.Event) anyerror!Output {
    defer done.set(io);
    var transcript: Transcript = .{};
    try drain(io, child, &transcript);
    const stdout = try transcript.pipes[0].finish(arena);
    const stderr = try transcript.pipes[1].finish(arena);
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    return .{ .term = try child.wait(io), .stdout = stdout, .stderr = stderr };
}

pub const Process = struct { child: Child, group: Group };

pub fn spawn(io: Io, arena: Allocator, env: Environment, root: []const u8, command: []const u8) !Process {
    return spawnWithProgram(io, arena, env, root, command, null);
}

fn spawnWithProgram(io: Io, arena: Allocator, env: Environment, root: []const u8, command: []const u8, program: ?Program) !Process {
    if (!std.fs.path.isAbsolute(root)) return error.InvalidProject;
    var vars = std.process.Environ.Map.init(arena);
    defer vars.deinit();
    try vars.put("PATH", env.path);
    if (env.home) |value| try vars.put(if (windows) "USERPROFILE" else "HOME", value);
    if (env.temp) |value| try vars.put(if (windows) "TEMP" else "TMPDIR", value);
    try vars.put("LANG", "en_US.UTF-8");
    const shell = if (windows) blk: {
        const system = env.system_root orelse return error.MissingSystemRoot;
        try vars.put("SystemRoot", system);
        break :blk try std.fs.path.join(arena, &.{ system, "System32", "cmd.exe" });
    } else "/bin/sh";
    try io.checkCancel();
    var child = try std.process.spawn(io, .{
        .argv = if (program) |p| blk: {
            const argv = try arena.alloc([]const u8, p.arguments.len + 1);
            argv[0] = p.name;
            @memcpy(argv[1..], p.arguments);
            break :blk argv;
        } else if (windows) &.{ shell, "/d", "/s", "/c", command } else &.{ shell, "-c", command },
        .cwd = .{ .path = root },
        .environ_map = &vars,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
        .pgid = if (windows) null else 0,
        .start_suspended = windows,
        .create_no_window = true,
    });
    const group = Group.init(&child) catch |err| {
        child.kill(io);
        return err;
    };
    return .{ .child = child, .group = group };
}

pub fn run(io: Io, arena: Allocator, env: Environment, root: []const u8, command: []const u8, timeout: Io.Timeout) !Output {
    return runWithProgram(io, arena, env, root, command, null, timeout);
}

pub fn runWithProgram(io: Io, arena: Allocator, env: Environment, root: []const u8, command: []const u8, program: ?Program, timeout: Io.Timeout) !Output {
    const process = try spawnWithProgram(io, arena, env, root, command, program);
    var child = process.child;
    var group = process.group;
    defer if (!group.close()) std.log.err("Could not confirm command group termination", .{});
    defer child.kill(io);
    var done: Io.Event = .unset;
    var task = io.concurrent(collect, .{ io, arena, &child, &done }) catch |err| {
        if (!group.stop()) std.log.err("Could not terminate command group", .{});
        return if (err == error.Canceled) err else error.CommandUnconfirmed;
    };
    // The supervisor controls the deadline even after both pipes have closed.
    done.waitTimeout(io, timeout) catch |err| {
        if (!group.stop()) std.log.err("Could not terminate command group", .{});
        _ = task.cancel(io) catch {};
        return err;
    };
    const output = task.await(io) catch |err| {
        if (!group.stop()) std.log.err("Could not terminate command group", .{});
        return if (err == error.Canceled or err == error.Timeout) err else error.CommandUnconfirmed;
    };
    if (windows and !group.stop()) return error.CommandUnconfirmed;
    return output;
}

test "shell reports stderr and exit status, bounds output and stops a silent process after pipe closure" {
    if (windows) return error.SkipZigTest;
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(3) } };
    const output = try run(io, a, .{}, root, "printf '输出'; printf '错误' >&2; exit 7", timeout);
    try std.testing.expectEqualStrings("输出", output.stdout);
    try std.testing.expectEqualStrings("错误", output.stderr);
    try std.testing.expectEqual(7, output.term.exited);
    const verbose = try run(io, a, .{}, root,
        \\printf '开始\n'; printf '警告\n' >&2
        \\awk 'BEGIN { for(i=0;i<25000;i++) print "compile file", i }'
        \\awk 'BEGIN { for(i=0;i<25000;i++) print "warning", i }' >&2
        \\printf '完成'; printf '结束' >&2
    , timeout);
    try std.testing.expect(verbose.term.success());
    try std.testing.expect(std.mem.startsWith(u8, verbose.stdout, "开始\n"));
    try std.testing.expect(std.mem.endsWith(u8, verbose.stdout, "完成"));
    try std.testing.expect(std.mem.startsWith(u8, verbose.stderr, "警告\n"));
    try std.testing.expect(std.mem.endsWith(u8, verbose.stderr, "结束"));
    for ([_][]const u8{ verbose.stdout, verbose.stderr }) |text| {
        try std.testing.expect(text.len <= 6144);
        try std.testing.expect(std.mem.find(u8, text, "已省略") != null);
    }
    const short: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(200) } };
    try std.testing.expectError(error.Timeout, run(io, a, .{}, root, "yes compiling | cat", short));
    try std.testing.expectError(error.Timeout, run(io, a, .{}, root, "exec >/dev/null 2>&1; sleep 4", short));
}

test "windows cmd.exe reports stderr, exit status and stops timed-out job groups" {
    if (!windows) return error.SkipZigTest;
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const win_env: Environment = .{
        .path = "C:\\Windows\\System32;C:\\Windows",
        .system_root = "C:\\Windows",
    };
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(3) } };
    const output = try run(io, a, win_env, root, "echo out& echo err>&2& exit /b 7", timeout);
    try std.testing.expect(std.mem.find(u8, output.stdout, "out") != null);
    try std.testing.expect(std.mem.find(u8, output.stderr, "err") != null);
    try std.testing.expectEqual(7, output.term.exited);
    const short: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(300) } };
    try std.testing.expectError(error.Timeout, run(io, a, win_env, root, "ping -n 15 127.0.0.1 >nul", short));
}

test {
    _ = Manager;
}
