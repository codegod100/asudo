const std = @import("std");
const common = @import("common");

const Mode = enum {
    request,
    approve,
};

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    // Parse mode
    var mode: Mode = .request;
    var cmd_start: usize = 1;

    if (args.len >= 2) {
        if (std.mem.eql(u8, args[1], "--approve") or std.mem.eql(u8, args[1], "-a")) {
            mode = .approve;
            cmd_start = 2;
        } else if (std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h")) {
            printUsage();
            return;
        }
    }

    switch (mode) {
        .approve => try runApprove(allocator),
        .request => try runRequest(args, cmd_start, allocator),
    }
}

fn printUsage() void {
    std.debug.print(
        \\Usage: asudo [OPTIONS] <command> [args...]
        \\
        \\Queue sudo requests for human approval.
        \\
        \\Options:
        \\  --approve, -a    Review and approve/deny pending requests
        \\  --help, -h       Show this help message
        \\
        \\Examples:
        \\  asudo apt install nginx    Queue a sudo request
        \\  asudo --approve            Review pending requests
        \\
    , .{});
}

fn runRequest(args: []const []const u8, cmd_start: usize, allocator: std.mem.Allocator) !void {
    if (args.len <= cmd_start) {
        std.debug.print("Error: No command specified.\n\n", .{});
        printUsage();
        std.process.exit(1);
    }

    // Ensure directories exist
    try common.ensureDirs();

    // Generate request ID
    const uuid = common.generateUuid();

    // Get current working directory
    var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
    const cwd = std.fs.cwd().realpath(".", &cwd_buf) catch "/";

    // Get PID using linux syscall
    const pid = std.os.linux.getpid();

    // Build request
    const request = common.Request{
        .id = uuid,
        .command = args[cmd_start],
        .args = args[cmd_start + 1 ..],
        .cwd = cwd,
        .timestamp = std.time.timestamp(),
        .pid = @intCast(pid),
    };

    // Write request to queue
    try common.writeRequest(request, allocator);

    // Print info
    std.debug.print("🔐 asudo request queued: {s}\n", .{uuid});
    std.debug.print("   Command: {s}", .{args[cmd_start]});
    for (args[cmd_start + 1 ..]) |arg| {
        std.debug.print(" {s}", .{arg});
    }
    std.debug.print("\n   Waiting for approval...\n", .{});

    // Poll for response
    while (true) {
        if (try common.checkResponse(&uuid, allocator)) |status| {
            switch (status) {
                .approved => {
                    std.debug.print("✅ Request approved!\n\n", .{});

                    // Read and display captured output
                    const exit_code = try displayOutput(&uuid, allocator);

                    // Clean up
                    try common.deleteRequest(&uuid, allocator);
                    try common.deleteResponse(&uuid, allocator);
                    try deleteOutput(&uuid, allocator);

                    std.process.exit(exit_code);
                },
                .denied => {
                    std.debug.print("❌ Request denied.\n", .{});
                    // Clean up
                    try common.deleteRequest(&uuid, allocator);
                    try common.deleteResponse(&uuid, allocator);
                    std.process.exit(1);
                },
                .pending => {},
            }
        }
        std.Thread.sleep(500 * std.time.ns_per_ms); // Poll every 500ms
    }
}

fn displayOutput(uuid: []const u8, allocator: std.mem.Allocator) !u8 {
    // Read stdout
    const stdout_path = try std.fmt.allocPrint(allocator, "{s}/{s}.stdout", .{ common.OUTPUT_DIR, uuid });
    defer allocator.free(stdout_path);

    if (std.fs.openFileAbsolute(stdout_path, .{})) |file| {
        defer file.close();
        var buf: [4096]u8 = undefined;
        while (true) {
            const n = try file.read(&buf);
            if (n == 0) break;
            _ = std.posix.write(std.posix.STDOUT_FILENO, buf[0..n]) catch break;
        }
    } else |_| {}

    // Read stderr
    const stderr_path = try std.fmt.allocPrint(allocator, "{s}/{s}.stderr", .{ common.OUTPUT_DIR, uuid });
    defer allocator.free(stderr_path);

    if (std.fs.openFileAbsolute(stderr_path, .{})) |file| {
        defer file.close();
        var buf: [4096]u8 = undefined;
        while (true) {
            const n = try file.read(&buf);
            if (n == 0) break;
            _ = std.posix.write(std.posix.STDERR_FILENO, buf[0..n]) catch break;
        }
    } else |_| {}

    // Read exit code
    const code_path = try std.fmt.allocPrint(allocator, "{s}/{s}.exit", .{ common.OUTPUT_DIR, uuid });
    defer allocator.free(code_path);

    if (std.fs.openFileAbsolute(code_path, .{})) |file| {
        defer file.close();
        var buf: [16]u8 = undefined;
        const n = try file.read(&buf);
        if (n > 0) {
            // Trim newline if present
            var content = buf[0..n];
            if (content.len > 0 and content[content.len - 1] == '\n') {
                content = content[0 .. content.len - 1];
            }
            return std.fmt.parseInt(u8, content, 10) catch 1;
        }
    } else |_| {}

    return 0;
}

fn deleteOutput(uuid: []const u8, allocator: std.mem.Allocator) !void {
    const stdout_path = try std.fmt.allocPrint(allocator, "{s}/{s}.stdout", .{ common.OUTPUT_DIR, uuid });
    defer allocator.free(stdout_path);
    std.fs.deleteFileAbsolute(stdout_path) catch {};

    const stderr_path = try std.fmt.allocPrint(allocator, "{s}/{s}.stderr", .{ common.OUTPUT_DIR, uuid });
    defer allocator.free(stderr_path);
    std.fs.deleteFileAbsolute(stderr_path) catch {};

    const exit_path = try std.fmt.allocPrint(allocator, "{s}/{s}.exit", .{ common.OUTPUT_DIR, uuid });
    defer allocator.free(exit_path);
    std.fs.deleteFileAbsolute(exit_path) catch {};
}

const RequestEntry = struct {
    id: [36]u8,
    request: common.Request,
};

fn runApprove(allocator: std.mem.Allocator) !void {
    // Ensure directories exist
    try common.ensureDirs();

    // Use arena for request data - all allocations freed at once
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    // List pending requests
    var requests: std.ArrayList(RequestEntry) = .{};
    defer requests.deinit(arena_alloc);

    var dir = std.fs.openDirAbsolute(common.REQUESTS_DIR, .{ .iterate = true }) catch |err| {
        if (err == error.FileNotFound) {
            std.debug.print("📭 No pending requests.\n", .{});
            return;
        }
        return err;
    };
    defer dir.close();

    var iter = dir.iterate();
    while (try iter.next()) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".req")) {
            const id = entry.name[0 .. entry.name.len - 4]; // Remove .req
            if (id.len == 36) {
                const request = common.readRequest(id, arena_alloc) catch continue;
                try requests.append(arena_alloc, .{
                    .id = request.id,
                    .request = request,
                });
            }
        }
    }

    if (requests.items.len == 0) {
        std.debug.print("📭 No pending requests.\n", .{});
        return;
    }

    std.debug.print("\n🔐 Pending asudo requests:\n", .{});
    std.debug.print("============================================================\n", .{});

    for (requests.items, 0..) |entry, i| {
        const req = entry.request;
        std.debug.print("\n[{d}] ID: {s}\n", .{ i + 1, entry.id });
        std.debug.print("    Command: {s}", .{req.command});
        for (req.args) |arg| {
            std.debug.print(" {s}", .{arg});
        }
        std.debug.print("\n    CWD: {s}\n", .{req.cwd});
        std.debug.print("    PID: {d}\n", .{req.pid});

        // Format timestamp
        const ts = req.timestamp;
        std.debug.print("    Time: {d} (unix)\n", .{ts});
    }

    std.debug.print("\n============================================================\n", .{});
    std.debug.print("\nEnter number to approve, 'd<number>' to deny, or 'q' to quit: ", .{});

    // Read input from stdin
    var input_buf: [64]u8 = undefined;
    const bytes_read = std.posix.read(std.posix.STDIN_FILENO, &input_buf) catch return;
    if (bytes_read == 0) return;

    // Remove trailing newline
    var input = input_buf[0..bytes_read];
    if (input.len > 0 and input[input.len - 1] == '\n') {
        input = input[0 .. input.len - 1];
    }

    if (input.len == 0 or std.mem.eql(u8, input, "q")) {
        return;
    }

    var deny = false;
    var num_str = input;
    if (input[0] == 'd') {
        deny = true;
        num_str = input[1..];
    }

    const num = std.fmt.parseInt(usize, num_str, 10) catch {
        std.debug.print("Invalid input.\n", .{});
        return;
    };

    if (num < 1 or num > requests.items.len) {
        std.debug.print("Invalid request number.\n", .{});
        return;
    }

    const selected = requests.items[num - 1];

    if (deny) {
        try common.writeResponse(&selected.id, .denied, null, arena_alloc);
        std.debug.print("❌ Request {s} denied.\n", .{selected.id});

        // Clean up after a short delay (in case agent is still alive)
        std.Thread.sleep(2 * std.time.ns_per_s);
        try common.deleteRequest(&selected.id, arena_alloc);
        try common.deleteResponse(&selected.id, arena_alloc);
    } else {
        // Execute the command with sudo, capturing output
        std.debug.print("🚀 Executing: sudo {s}", .{selected.request.command});
        for (selected.request.args) |arg| {
            std.debug.print(" {s}", .{arg});
        }
        std.debug.print("\n\n", .{});

        // Create output files
        const stdout_path = try std.fmt.allocPrint(arena_alloc, "{s}/{s}.stdout", .{ common.OUTPUT_DIR, selected.id });
        const stderr_path = try std.fmt.allocPrint(arena_alloc, "{s}/{s}.stderr", .{ common.OUTPUT_DIR, selected.id });
        const exit_path = try std.fmt.allocPrint(arena_alloc, "{s}/{s}.exit", .{ common.OUTPUT_DIR, selected.id });

        // Open output files for writing
        const stdout_file = try std.fs.createFileAbsolute(stdout_path, .{});
        defer stdout_file.close();
        const stderr_file = try std.fs.createFileAbsolute(stderr_path, .{});
        defer stderr_file.close();

        // Build shell command that tees output to both terminal and files
        // Using sh -c with tee to capture output while still showing in terminal
        const shell_cmd = try std.fmt.allocPrint(arena_alloc, "sudo {s}{s} 2>&1 | tee {s}", .{
            selected.request.command,
            blk: {
                var args_str: std.ArrayList(u8) = .{};
                for (selected.request.args) |arg| {
                    try args_str.append(arena_alloc, ' ');
                    // Quote the argument to handle spaces
                    try args_str.append(arena_alloc, '\'');
                    for (arg) |c| {
                        if (c == '\'') {
                            try args_str.appendSlice(arena_alloc, "'\\''");
                        } else {
                            try args_str.append(arena_alloc, c);
                        }
                    }
                    try args_str.append(arena_alloc, '\'');
                }
                break :blk args_str.items;
            },
            stdout_path,
        });

        var child = std.process.Child.init(&.{ "sh", "-c", shell_cmd }, arena_alloc);
        child.cwd = selected.request.cwd;

        const term = try child.spawnAndWait();

        const exit_code: u8 = switch (term) {
            .Exited => |code| code,
            else => 1,
        };

        // Write exit code
        {
            const f = try std.fs.createFileAbsolute(exit_path, .{});
            defer f.close();
            var buf: [16]u8 = undefined;
            const written = std.fmt.bufPrint(&buf, "{d}\n", .{exit_code}) catch "0\n";
            _ = try f.writeAll(written);
        }

        try common.writeResponse(&selected.id, .approved, exit_code, arena_alloc);

        if (exit_code == 0) {
            std.debug.print("\n✅ Command completed successfully.\n", .{});
        } else {
            std.debug.print("\n⚠️  Command exited with code {d}.\n", .{exit_code});
        }

        // Clean up after a short delay (in case agent is still alive to read output)
        // The agent will also try to clean up, but this ensures cleanup happens
        // even if the agent is gone
        std.Thread.sleep(2 * std.time.ns_per_s);

        // Clean up all files for this request
        try common.deleteRequest(&selected.id, arena_alloc);
        try common.deleteResponse(&selected.id, arena_alloc);
        std.fs.deleteFileAbsolute(stdout_path) catch {};
        std.fs.deleteFileAbsolute(stderr_path) catch {};
        std.fs.deleteFileAbsolute(exit_path) catch {};
    }
}
