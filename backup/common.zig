const std = @import("std");
const Io = std.Io;
const process = std.process;

const Tm = extern struct {
    tm_sec: c_int,
    tm_min: c_int,
    tm_hour: c_int,
    tm_mday: c_int,
    tm_mon: c_int,
    tm_year: c_int,
    tm_wday: c_int,
    tm_yday: c_int,
    tm_isdst: c_int,
    tm_gmtoff: c_long,
    tm_zone: ?[*:0]u8,
};

extern "c" fn localtime_r(timep: *const c_long, result: *Tm) ?*Tm;
extern "c" fn strftime(s: [*]u8, maxsize: usize, format: [*:0]const u8, timeptr: *const Tm) usize;

pub const BackupContext = struct {
    allocator: std.mem.Allocator,
    io: Io,
    environ_map: *process.Environ.Map,
    home_dir: []const u8,
    repo_root: []const u8,
};

const default_path_prefix = "/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin";
const default_path_mid = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";

/// Ensure standard Nix, Homebrew, and macOS system binary directories are in PATH
/// so launchd background invocations find git, gpg, sqlite3, tar, unzip, etc.
pub fn ensurePath(allocator: std.mem.Allocator, environ_map: *process.Environ.Map, home_dir: []const u8) !void {
    const existing = environ_map.get("PATH") orelse "";
    const full_path = if (existing.len > 0)
        try std.fmt.allocPrint(allocator, "{s}:{s}/.nix-profile/bin:{s}:{s}", .{
            default_path_prefix,
            home_dir,
            default_path_mid,
            existing,
        })
    else
        try std.fmt.allocPrint(allocator, "{s}:{s}/.nix-profile/bin:{s}", .{
            default_path_prefix,
            home_dir,
            default_path_mid,
        });
    try environ_map.put("PATH", full_path);
}

pub fn stdoutPrint(io: Io, allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(allocator, fmt, args) catch return;
    defer allocator.free(msg);
    Io.File.stdout().writeStreamingAll(io, msg) catch {};
}

pub fn stderrPrint(io: Io, allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(allocator, fmt, args) catch return;
    defer allocator.free(msg);
    Io.File.stderr().writeStreamingAll(io, msg) catch {};
}

pub fn formatLocalTime(io: Io, allocator: std.mem.Allocator, comptime c_fmt: [:0]const u8) ![]u8 {
    const ts = Io.Clock.now(.real, io);
    var epoch_sec: c_long = @intCast(ts.toSeconds());
    var tm_val: Tm = undefined;
    if (localtime_r(&epoch_sec, &tm_val) == null) {
        return error.TimeFormatFailed;
    }
    var buf: [64]u8 = undefined;
    const len = strftime(&buf, buf.len, c_fmt.ptr, &tm_val);
    if (len == 0) return error.TimeFormatFailed;
    return allocator.dupe(u8, buf[0..len]);
}

pub fn nowDisplay(io: Io, allocator: std.mem.Allocator) ![]u8 {
    return formatLocalTime(io, allocator, "%Y-%m-%d %H:%M:%S");
}

pub fn nowStamp(io: Io, allocator: std.mem.Allocator) ![]u8 {
    return formatLocalTime(io, allocator, "%Y%m%d_%H%M%S");
}

pub fn formatHumanSize(allocator: std.mem.Allocator, bytes: u64) ![]u8 {
    const units = [_][]const u8{ "B", "K", "M", "G", "T" };
    if (bytes < 1024) {
        return std.fmt.allocPrint(allocator, "{d}B", .{bytes});
    }
    var val: f64 = @floatFromInt(bytes);
    var unit_idx: usize = 0;
    while (val >= 1024.0 and unit_idx + 1 < units.len) : (unit_idx += 1) {
        val /= 1024.0;
    }
    if (val >= 10.0) {
        return std.fmt.allocPrint(allocator, "{d:.0}{s}", .{ val, units[unit_idx] });
    }
    return std.fmt.allocPrint(allocator, "{d:.1}{s}", .{ val, units[unit_idx] });
}

pub fn pathExists(io: Io, abs_path: []const u8) bool {
    Io.Dir.accessAbsolute(io, abs_path, .{}) catch return false;
    return true;
}

pub fn isDirectory(io: Io, abs_path: []const u8) bool {
    const st = Io.Dir.cwd().statFile(io, abs_path, .{}) catch return false;
    return st.kind == .directory;
}

pub fn ensureDirPath(io: Io, abs_path: []const u8) !void {
    try Io.Dir.cwd().createDirPath(io, abs_path);
}

pub fn createTempDir(io: Io, allocator: std.mem.Allocator, prefix: []const u8) ![]u8 {
    const stamp = try nowStamp(io, allocator);
    defer allocator.free(stamp);
    const rand_bits: u32 = @truncate(@as(u96, @bitCast(Io.Clock.now(.real, io).nanoseconds)));
    const dir_path = try std.fmt.allocPrint(allocator, "/tmp/{s}-{s}-{x:0>8}", .{ prefix, stamp, rand_bits });
    try ensureDirPath(io, dir_path);
    return dir_path;
}

pub fn deleteTreeAbsolute(io: Io, abs_path: []const u8) void {
    Io.Dir.cwd().deleteTree(io, abs_path) catch {};
}

pub fn requireGoogleDrive(io: Io, allocator: std.mem.Allocator, home_dir: []const u8) ![]u8 {
    const drive_root = try std.fs.path.join(allocator, &.{ home_dir, "Google Drive", "My Drive" });
    if (!isDirectory(io, drive_root)) {
        stderrPrint(io, allocator, "Error: Google Drive not found at '{s}'.\n", .{drive_root});
        stderrPrint(io, allocator, "Please ensure Google Drive is running and logged in.\n", .{});
        allocator.free(drive_root);
        return error.GoogleDriveUnavailable;
    }
    return drive_root;
}

/// Move file across directories, falling back to atomic copy + delete across mount points.
pub fn moveFile(io: Io, src_path: []const u8, dst_path: []const u8) !void {
    Io.Dir.renameAbsolute(src_path, dst_path, io) catch |err| switch (err) {
        error.CrossDevice => {
            try Io.Dir.copyFileAbsolute(src_path, dst_path, io, .{ .replace = true });
            try Io.Dir.deleteFileAbsolute(io, src_path);
        },
        else => return err,
    };
}

/// Recursively copy a directory tree using absolute paths.
pub fn copyDirRecursive(io: Io, allocator: std.mem.Allocator, src_dir_path: []const u8, dst_dir_path: []const u8) !void {
    try ensureDirPath(io, dst_dir_path);
    var src_dir = try Io.Dir.openDirAbsolute(io, src_dir_path, .{ .iterate = true });
    defer src_dir.close(io);

    var it = src_dir.iterate();
    while (try it.next(io)) |entry| {
        const src_child = try std.fs.path.join(allocator, &.{ src_dir_path, entry.name });
        defer allocator.free(src_child);
        const dst_child = try std.fs.path.join(allocator, &.{ dst_dir_path, entry.name });
        defer allocator.free(dst_child);

        switch (entry.kind) {
            .directory => try copyDirRecursive(io, allocator, src_child, dst_child),
            .file => try Io.Dir.copyFileAbsolute(src_child, dst_child, io, .{ .replace = true }),
            .sym_link => {
                if (isDirectory(io, src_child)) {
                    try copyDirRecursive(io, allocator, src_child, dst_child);
                } else {
                    Io.Dir.copyFileAbsolute(src_child, dst_child, io, .{ .replace = true }) catch {};
                }
            },
            else => {},
        }
    }
}

pub const SpawnOutputMode = enum {
    inherit,
    quiet,
};

/// Spawn a subprocess and wait for exit code.
pub fn runCommand(
    io: Io,
    argv: []const []const u8,
    environ_map: *process.Environ.Map,
    mode: SpawnOutputMode,
) !u8 {
    var child = try process.spawn(io, .{
        .argv = argv,
        .stdout = if (mode == .inherit) .inherit else .ignore,
        .stderr = if (mode == .inherit) .inherit else .ignore,
        .environ_map = environ_map,
    });
    const term = try child.wait(io);
    return switch (term) {
        .exited => |code| code,
        else => 255,
    };
}

/// Spawn a subprocess and capture stdout; returns null if exit code != 0.
pub fn runCommandCapture(
    io: Io,
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    environ_map: *process.Environ.Map,
) ?[]u8 {
    var child = process.spawn(io, .{
        .argv = argv,
        .stdout = .pipe,
        .stderr = .ignore,
        .environ_map = environ_map,
    }) catch return null;

    var buf: [4096]u8 = undefined;
    var reader = child.stdout.?.reader(io, &buf);
    const out = reader.interface.allocRemaining(allocator, .limited(1024 * 1024)) catch {
        _ = child.wait(io) catch {};
        return null;
    };
    const term = child.wait(io) catch {
        allocator.free(out);
        return null;
    };
    switch (term) {
        .exited => |code| if (code == 0) return out,
        else => {},
    }
    allocator.free(out);
    return null;
}

pub const HttpResponse = struct {
    status: std.http.Status,
    body: []u8,
};

pub fn httpRequest(
    client: *std.http.Client,
    allocator: std.mem.Allocator,
    method: std.http.Method,
    url: []const u8,
    extra_headers: []const std.http.Header,
    payload: ?[]const u8,
) !HttpResponse {
    var aw: Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();

    const res = try client.fetch(.{
        .location = .{ .url = url },
        .method = method,
        .payload = payload,
        .extra_headers = extra_headers,
        .response_writer = &aw.writer,
    });
    const body = try aw.toOwnedSlice();
    return .{
        .status = res.status,
        .body = body,
    };
}

const ArchiveEntry = struct {
    name: []u8,
    mtime_ns: i96,
};

fn archiveEntryDesc(_: void, a: ArchiveEntry, b: ArchiveEntry) bool {
    return a.mtime_ns > b.mtime_ns;
}

pub fn isTimestampedArchiveName(name: []const u8, prefix: []const u8, latest_name: []const u8) bool {
    if (std.mem.eql(u8, name, latest_name)) return false;
    return std.mem.startsWith(u8, name, prefix) and std.mem.endsWith(u8, name, ".tar.gz");
}

/// Keep the newest `keep_count` timestamped archives matching `prefix-*.tar.gz` (excluding `latest_name`).
pub fn pruneOldArchives(
    io: Io,
    allocator: std.mem.Allocator,
    dir_path: []const u8,
    prefix: []const u8,
    latest_name: []const u8,
    keep_count: usize,
) void {
    var dir = Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);

    var entries: std.ArrayListUnmanaged(ArchiveEntry) = .empty;
    defer {
        for (entries.items) |item| allocator.free(item.name);
        entries.deinit(allocator);
    }

    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file) continue;
        if (!isTimestampedArchiveName(entry.name, prefix, latest_name)) continue;
        const st = dir.statFile(io, entry.name, .{}) catch continue;
        const name_dup = allocator.dupe(u8, entry.name) catch continue;
        entries.append(allocator, .{
            .name = name_dup,
            .mtime_ns = st.mtime.nanoseconds,
        }) catch {
            allocator.free(name_dup);
            continue;
        };
    }

    if (entries.items.len <= keep_count) return;
    std.mem.sort(ArchiveEntry, entries.items, {}, archiveEntryDesc);

    for (entries.items[keep_count..]) |old| {
        dir.deleteFile(io, old.name) catch {};
    }
}

/// Extract `<ApiKey>...</ApiKey>` value from an *arr config.xml string.
pub fn extractXmlApiKey(xml: []const u8) ?[]const u8 {
    const start_tag = "<ApiKey>";
    const end_tag = "</ApiKey>";
    const start_idx = std.mem.indexOf(u8, xml, start_tag) orelse return null;
    const value_start = start_idx + start_tag.len;
    const rel_end = std.mem.indexOf(u8, xml[value_start..], end_tag) orelse return null;
    const key = std.mem.trim(u8, xml[value_start .. value_start + rel_end], &.{ ' ', '\t', '\r', '\n' });
    if (key.len == 0) return null;
    return key;
}

pub fn resolveRepoRoot(io: Io, allocator: std.mem.Allocator, home_dir: []const u8) ![]u8 {
    var buf: [std.posix.PATH_MAX]u8 = undefined;
    if (process.currentPath(io, &buf)) |n| {
        const cwd = buf[0..n];
        const flake_path = try std.fs.path.join(allocator, &.{ cwd, "flake.nix" });
        defer allocator.free(flake_path);
        if (pathExists(io, flake_path)) {
            return allocator.dupe(u8, cwd);
        }
    } else |_| {}
    return std.fs.path.join(allocator, &.{ home_dir, ".config", "nix-darwin" });
}

test "formatHumanSize formats bytes, KB, MB, GB" {
    const alloc = std.testing.allocator;
    const b = try formatHumanSize(alloc, 512);
    defer alloc.free(b);
    try std.testing.expectEqualStrings("512B", b);

    const m = try formatHumanSize(alloc, 10 * 1024 * 1024);
    defer alloc.free(m);
    try std.testing.expectEqualStrings("10M", m);

    const g = try formatHumanSize(alloc, 1_395_864_371); // ~1.3G
    defer alloc.free(g);
    try std.testing.expectEqualStrings("1.3G", g);
}

test "extractXmlApiKey extracts key and ignores whitespace" {
    const xml =
        \\<Config>
        \\  <Port>7878</Port>
        \\  <ApiKey>abc123def456</ApiKey>
        \\</Config>
    ;
    try std.testing.expectEqualStrings("abc123def456", extractXmlApiKey(xml).?);
    try std.testing.expect(extractXmlApiKey("<Config><ApiKey></ApiKey></Config>") == null);
    try std.testing.expect(extractXmlApiKey("<Config></Config>") == null);
}

test "isTimestampedArchiveName filters latest symlink/copy" {
    try std.testing.expect(isTimestampedArchiveName(
        "github-backup-20261205_225556.tar.gz",
        "github-backup-",
        "github-backup-latest.tar.gz",
    ));
    try std.testing.expect(!isTimestampedArchiveName(
        "github-backup-latest.tar.gz",
        "github-backup-",
        "github-backup-latest.tar.gz",
    ));
    try std.testing.expect(!isTimestampedArchiveName(
        "latest_backup.json",
        "github-backup-",
        "github-backup-latest.tar.gz",
    ));
}
