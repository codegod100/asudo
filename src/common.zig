const std = @import("std");

pub const ASUDO_DIR = "/tmp/asudo";
pub const REQUESTS_DIR = ASUDO_DIR ++ "/requests";
pub const RESPONSES_DIR = ASUDO_DIR ++ "/responses";
pub const OUTPUT_DIR = ASUDO_DIR ++ "/output";

pub const RequestStatus = enum {
    pending,
    approved,
    denied,
};

pub const Request = struct {
    id: [36]u8, // UUID
    command: []const u8,
    args: []const []const u8,
    cwd: []const u8,
    timestamp: i64,
    pid: i32,
};

pub const Response = struct {
    id: [36]u8,
    status: RequestStatus,
    exit_code: ?u8,
    stdout: ?[]const u8,
    stderr: ?[]const u8,
};

/// Generate a UUID v4
pub fn generateUuid() [36]u8 {
    var uuid: [36]u8 = undefined;
    var random_bytes: [16]u8 = undefined;
    std.crypto.random.bytes(&random_bytes);

    // Set version (4) and variant bits
    random_bytes[6] = (random_bytes[6] & 0x0f) | 0x40;
    random_bytes[8] = (random_bytes[8] & 0x3f) | 0x80;

    const hex = "0123456789abcdef";
    var idx: usize = 0;
    for (0..16) |i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            uuid[idx] = '-';
            idx += 1;
        }
        uuid[idx] = hex[random_bytes[i] >> 4];
        uuid[idx + 1] = hex[random_bytes[i] & 0x0f];
        idx += 2;
    }

    return uuid;
}

/// Ensure asudo directories exist
pub fn ensureDirs() !void {
    const dirs = [_][]const u8{ ASUDO_DIR, REQUESTS_DIR, RESPONSES_DIR, OUTPUT_DIR };
    for (dirs) |dir| {
        std.fs.makeDirAbsolute(dir) catch |err| {
            if (err != error.PathAlreadyExists) return err;
        };
    }
}

/// Write a request to disk as a simple text format
pub fn writeRequest(request: Request, allocator: std.mem.Allocator) !void {
    const path = try std.fmt.allocPrint(allocator, "{s}/{s}.req", .{ REQUESTS_DIR, request.id });
    defer allocator.free(path);

    const file = try std.fs.createFileAbsolute(path, .{});
    defer file.close();

    // Write using direct file write
    var buf: [8192]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    const writer = stream.writer();

    try writer.print("id={s}\n", .{request.id});
    try writer.print("command={s}\n", .{request.command});
    try writer.print("cwd={s}\n", .{request.cwd});
    try writer.print("timestamp={d}\n", .{request.timestamp});
    try writer.print("pid={d}\n", .{request.pid});
    try writer.print("argc={d}\n", .{request.args.len});
    for (request.args) |arg| {
        try writer.print("arg={s}\n", .{arg});
    }

    _ = try file.writeAll(stream.getWritten());
}

/// Read a request from disk
pub fn readRequest(id: []const u8, allocator: std.mem.Allocator) !Request {
    const path = try std.fmt.allocPrint(allocator, "{s}/{s}.req", .{ REQUESTS_DIR, id });
    defer allocator.free(path);

    const file = try std.fs.openFileAbsolute(path, .{});
    defer file.close();

    var request: Request = undefined;
    var args_list: std.ArrayList([]const u8) = .{};

    // Read file content
    var content_buf: [8192]u8 = undefined;
    const bytes_read = try file.readAll(&content_buf);
    const content = content_buf[0..bytes_read];

    // Parse line by line
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "id=")) {
            @memcpy(&request.id, line[3..][0..36]);
        } else if (std.mem.startsWith(u8, line, "command=")) {
            request.command = try allocator.dupe(u8, line[8..]);
        } else if (std.mem.startsWith(u8, line, "cwd=")) {
            request.cwd = try allocator.dupe(u8, line[4..]);
        } else if (std.mem.startsWith(u8, line, "timestamp=")) {
            request.timestamp = try std.fmt.parseInt(i64, line[10..], 10);
        } else if (std.mem.startsWith(u8, line, "pid=")) {
            request.pid = try std.fmt.parseInt(i32, line[4..], 10);
        } else if (std.mem.startsWith(u8, line, "arg=")) {
            try args_list.append(allocator, try allocator.dupe(u8, line[4..]));
        }
    }

    request.args = try args_list.toOwnedSlice(allocator);
    return request;
}

/// Write response to disk
pub fn writeResponse(id: []const u8, status: RequestStatus, exit_code: ?u8, allocator: std.mem.Allocator) !void {
    const path = try std.fmt.allocPrint(allocator, "{s}/{s}.resp", .{ RESPONSES_DIR, id });
    defer allocator.free(path);

    const file = try std.fs.createFileAbsolute(path, .{});
    defer file.close();

    var buf: [256]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    const writer = stream.writer();

    try writer.print("status={s}\n", .{@tagName(status)});
    if (exit_code) |code| {
        try writer.print("exit_code={d}\n", .{code});
    }

    _ = try file.writeAll(stream.getWritten());
}

/// Check if response exists for a request
pub fn checkResponse(id: []const u8, allocator: std.mem.Allocator) !?RequestStatus {
    const path = try std.fmt.allocPrint(allocator, "{s}/{s}.resp", .{ RESPONSES_DIR, id });
    defer allocator.free(path);

    const file = std.fs.openFileAbsolute(path, .{}) catch |err| {
        if (err == error.FileNotFound) return null;
        return err;
    };
    defer file.close();

    var content_buf: [256]u8 = undefined;
    const bytes_read = try file.readAll(&content_buf);
    const content = content_buf[0..bytes_read];

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "status=")) {
            const status_str = line[7..];
            if (std.mem.eql(u8, status_str, "approved")) return .approved;
            if (std.mem.eql(u8, status_str, "denied")) return .denied;
            return .pending;
        }
    }

    return null;
}

/// Delete request file
pub fn deleteRequest(id: []const u8, allocator: std.mem.Allocator) !void {
    const path = try std.fmt.allocPrint(allocator, "{s}/{s}.req", .{ REQUESTS_DIR, id });
    defer allocator.free(path);
    std.fs.deleteFileAbsolute(path) catch {};
}

/// Delete response file
pub fn deleteResponse(id: []const u8, allocator: std.mem.Allocator) !void {
    const path = try std.fmt.allocPrint(allocator, "{s}/{s}.resp", .{ RESPONSES_DIR, id });
    defer allocator.free(path);
    std.fs.deleteFileAbsolute(path) catch {};
}
