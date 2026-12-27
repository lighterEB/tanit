const std = @import("std");
const windows = @import("builtin").os.tag == .windows;
const Io = std.Io;
const Child = std.process.Child;
const Allocator = std.mem.Allocator;
const limit = 64 * 1024;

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

// Start Windows children suspended: do not let the shell launch descendants
// until it belongs to the job. POSIX spawn creates a separate process group.
const Group = if (windows) struct {
    const w = std.os.windows;
    handle: w.HANDLE,
    extern "kernel32" fn CreateJobObjectW(?*anyopaque, ?[*:0]const u16) callconv(.winapi) ?w.HANDLE;
    extern "kernel32" fn AssignProcessToJobObject(w.HANDLE, w.HANDLE) callconv(.winapi) i32;
    extern "kernel32" fn TerminateJobObject(w.HANDLE, u32) callconv(.winapi) i32;

    fn init(child: *Child) !Group {
        const job = CreateJobObjectW(null, null) orelse return error.JobUnavailable;
        errdefer w.CloseHandle(job);
        if (AssignProcessToJobObject(job, child.id.?) == 0) return error.JobUnavailable;
        if (w.ntdll.NtResumeThread(child.thread_handle, null) != .SUCCESS) return error.JobUnavailable;
        return .{ .handle = job };
    }

    fn stop(g: Group) void {
        if (TerminateJobObject(g.handle, 1) == 0) std.log.err("Could not terminate command job", .{});
    }

    fn close(g: Group) void {
        w.CloseHandle(g.handle);
    }
} else struct {
    pid: std.posix.pid_t,
    verify_exit: bool = false,

    fn init(child: *Child) !Group {
        return .{ .pid = child.id.? };
    }

    fn stop(g: *Group) void {
        std.posix.kill(-g.pid, .KILL) catch |err| switch (err) {
            error.ProcessNotFound => {},
            // Darwin may return EPERM while a group leader is exiting. Verify
            // after reaping it, not while the exit status is still pending.
            error.PermissionDenied => g.verify_exit = true,
            else => std.log.err("Could not terminate command group: {t}", .{err}),
        };
    }

    fn close(g: Group) void {
        if (!g.verify_exit) return;
        if (std.posix.errno(std.posix.system.kill(-g.pid, @fromBackingInt(0))) != .SRCH)
            std.log.err("Could not confirm command group termination", .{});
    }
};

fn collect(io: Io, arena: Allocator, child: *Child, done: *Io.Event) anyerror!Output {
    defer done.set(io);
    var buffer: Io.File.MultiReader.Buffer(2) = undefined;
    var streams: Io.File.MultiReader = undefined;
    streams.init(arena, io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer streams.deinit();
    while (streams.fill(1024, .none)) |_| {
        if (streams.reader(0).bufferedLen() > limit or streams.reader(1).bufferedLen() > limit) return error.OutputLimit;
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => return err,
    }
    try streams.checkAnyError();
    const stdout = try streams.toOwnedSlice(0);
    const stderr = try streams.toOwnedSlice(1);
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    return .{ .term = try child.wait(io), .stdout = stdout, .stderr = stderr };
}

pub fn run(io: Io, arena: Allocator, env: Environment, root: []const u8, command: []const u8, timeout: Io.Timeout) !Output {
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
        .argv = if (windows) &.{ shell, "/d", "/s", "/c", command } else &.{ shell, "-c", command },
        .cwd = .{ .path = root },
        .environ_map = &vars,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
        .pgid = if (windows) null else 0,
        .start_suspended = windows,
        .create_no_window = true,
    });
    var group = Group.init(&child) catch |err| {
        child.kill(io);
        return err;
    };
    defer group.close();
    defer child.kill(io);
    var done: Io.Event = .unset;
    var task = io.concurrent(collect, .{ io, arena, &child, &done }) catch |err| {
        group.stop();
        return err;
    };
    // The supervisor controls the deadline even after both pipes have closed.
    done.waitTimeout(io, timeout) catch |err| {
        group.stop();
        _ = task.cancel(io) catch {};
        return err;
    };
    const output = task.await(io) catch |err| {
        group.stop();
        return err;
    };
    if (windows) group.stop();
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
    try std.testing.expectError(error.OutputLimit, run(io, a, .{}, root, "head -c 70000 /dev/zero", timeout));
    const short: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(200) } };
    try std.testing.expectError(error.Timeout, run(io, a, .{}, root, "exec >/dev/null 2>&1; sleep 4", short));
}
