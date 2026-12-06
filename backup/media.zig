const std = @import("std");
const Io = std.Io;
const common = @import("common.zig");

const ArrService = struct {
    step_num: usize,
    display_name: []const u8,
    dir_name: []const u8,
    rel_data_dir: []const u8,
    api_url: []const u8,
};

const arr_services = [_]ArrService{
    .{
        .step_num = 1,
        .display_name = "Radarr",
        .dir_name = "radarr",
        .rel_data_dir = "Library/Application Support/Radarr",
        .api_url = "http://127.0.0.1:7878/api/v3/command",
    },
    .{
        .step_num = 2,
        .display_name = "Sonarr",
        .dir_name = "sonarr",
        .rel_data_dir = ".config/Sonarr",
        .api_url = "http://127.0.0.1:8989/api/v3/command",
    },
    .{
        .step_num = 3,
        .display_name = "Prowlarr",
        .dir_name = "prowlarr",
        .rel_data_dir = "Library/Application Support/Prowlarr",
        .api_url = "http://127.0.0.1:9696/api/v1/command",
    },
};

const MediaReport = struct {
    timestamp: []const u8,
    status: []const u8,
    components: struct {
        radarr: []const u8,
        sonarr: []const u8,
        prowlarr: []const u8,
        sabnzbd: []const u8,
        jellyfin: []const u8,
    },
};

const ZipCandidate = struct {
    path: ?[]u8 = null,
    mtime_ns: i96 = std.math.minInt(i96),
};

fn scanZipDir(
    io: Io,
    allocator: std.mem.Allocator,
    dir_path: []const u8,
    best: *ZipCandidate,
    depth: usize,
) void {
    if (depth > 8) return;
    var dir = Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);

    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        const child_path = std.fs.path.join(allocator, &.{ dir_path, entry.name }) catch continue;
        var keep_child = false;
        defer if (!keep_child) allocator.free(child_path);

        switch (entry.kind) {
            .directory => scanZipDir(io, allocator, child_path, best, depth + 1),
            .sym_link => {
                if (common.isDirectory(io, child_path)) {
                    scanZipDir(io, allocator, child_path, best, depth + 1);
                } else if (std.mem.endsWith(u8, entry.name, ".zip")) {
                    const st = dir.statFile(io, entry.name, .{}) catch continue;
                    if (st.mtime.nanoseconds > best.mtime_ns) {
                        if (best.path) |old| allocator.free(old);
                        best.path = child_path;
                        best.mtime_ns = st.mtime.nanoseconds;
                        keep_child = true;
                    }
                }
            },
            .file => {
                if (std.mem.endsWith(u8, entry.name, ".zip")) {
                    const st = dir.statFile(io, entry.name, .{}) catch continue;
                    if (st.mtime.nanoseconds > best.mtime_ns) {
                        if (best.path) |old| allocator.free(old);
                        best.path = child_path;
                        best.mtime_ns = st.mtime.nanoseconds;
                        keep_child = true;
                    }
                }
            },
            else => {},
        }
    }
}

fn findLatestZip(io: Io, allocator: std.mem.Allocator, search_path: []const u8) ?[]u8 {
    if (!common.isDirectory(io, search_path)) return null;
    var best: ZipCandidate = .{};
    scanZipDir(io, allocator, search_path, &best, 0);
    return best.path;
}

fn triggerArrBackup(
    ctx: *const common.BackupContext,
    client: *std.http.Client,
    svc: ArrService,
) void {
    const alloc = ctx.allocator;
    const io = ctx.io;

    const config_path = std.fs.path.join(alloc, &.{ ctx.home_dir, svc.rel_data_dir, "config.xml" }) catch return;
    defer alloc.free(config_path);

    const xml = Io.Dir.cwd().readFileAlloc(io, config_path, alloc, .limited(1024 * 1024)) catch return;
    defer alloc.free(xml);

    const api_key = common.extractXmlApiKey(xml) orelse return;
    const headers = [_]std.http.Header{
        .{ .name = "X-Api-Key", .value = api_key },
        .{ .name = "Content-Type", .value = "application/json" },
    };

    const res = common.httpRequest(client, alloc, .POST, svc.api_url, &headers, "{\"name\": \"Backup\"}") catch return;
    alloc.free(res.body);

    Io.sleep(io, Io.Duration.fromSeconds(3), .awake) catch {};
}

pub fn run(ctx: *const common.BackupContext) !u8 {
    const alloc = ctx.allocator;
    const io = ctx.io;

    const drive_root = common.requireGoogleDrive(io, alloc, ctx.home_dir) catch return 1;
    defer alloc.free(drive_root);

    const gdrive_dest = try std.fs.path.join(alloc, &.{ drive_root, "MediaStack-Backups" });
    defer alloc.free(gdrive_dest);
    try common.ensureDirPath(io, gdrive_dest);

    const staging_dir = try common.createTempDir(io, alloc, "mediastack-backup");
    defer {
        common.deleteTreeAbsolute(io, staging_dir);
        alloc.free(staging_dir);
    }

    const subdirs = [_][]const u8{ "radarr", "sonarr", "prowlarr", "sabnzbd", "jellyfin" };
    for (subdirs) |sub| {
        const sub_path = try std.fs.path.join(alloc, &.{ staging_dir, sub });
        defer alloc.free(sub_path);
        try common.ensureDirPath(io, sub_path);
    }

    const start_time = try common.nowDisplay(io, alloc);
    defer alloc.free(start_time);

    common.stdoutPrint(io, alloc,
        \\==================================================================
        \\          Media Stack Unified Archive Backup Starting
        \\          Time: {s}
        \\==================================================================
        \\
    , .{start_time});

    var has_warnings = false;
    var arr_included = [_]bool{ false, false, false };

    var client: std.http.Client = .{ .allocator = alloc, .io = io };
    defer client.deinit();

    for (arr_services, 0..) |svc, idx| {
        common.stdoutPrint(io, alloc, "===> [{d}/5] Triggering {s} Backup via API...\n", .{ svc.step_num, svc.display_name });
        triggerArrBackup(ctx, &client, svc);

        const local_dir = try std.fs.path.join(alloc, &.{ ctx.home_dir, svc.rel_data_dir });
        defer alloc.free(local_dir);

        var latest_zip = findLatestZip(io, alloc, local_dir);
        if (latest_zip == null) {
            const fallback_dir = try std.fs.path.join(alloc, &.{ gdrive_dest, svc.dir_name });
            defer alloc.free(fallback_dir);
            latest_zip = findLatestZip(io, alloc, fallback_dir);
        }

        if (latest_zip) |zip_path| {
            defer alloc.free(zip_path);
            const base = std.fs.path.basename(zip_path);
            const dest_path = try std.fs.path.join(alloc, &.{ staging_dir, svc.dir_name, base });
            defer alloc.free(dest_path);

            Io.Dir.copyFileAbsolute(zip_path, dest_path, io, .{ .replace = true }) catch |err| {
                common.stderrPrint(io, alloc, "     Warning: Failed to copy {s} backup ({s}).\n", .{ svc.display_name, @errorName(err) });
                has_warnings = true;
                continue;
            };
            arr_included[idx] = true;
            common.stdoutPrint(io, alloc, "     {s} backup included: {s}\n", .{ svc.display_name, base });
        } else {
            common.stderrPrint(io, alloc, "     Warning: No {s} backup zip found.\n", .{svc.display_name});
            has_warnings = true;
        }
    }

    // 4. SABnzbd
    common.stdoutPrint(io, alloc, "===> [4/5] Backing up SABnzbd Configuration...\n", .{});
    const sab_src = try std.fs.path.join(alloc, &.{ ctx.home_dir, "Library", "Application Support", "SABnzbd", "sabnzbd.ini" });
    defer alloc.free(sab_src);
    const sab_dst = try std.fs.path.join(alloc, &.{ staging_dir, "sabnzbd", "sabnzbd.ini" });
    defer alloc.free(sab_dst);
    var sab_included = false;
    if (common.pathExists(io, sab_src)) {
        Io.Dir.copyFileAbsolute(sab_src, sab_dst, io, .{ .replace = true }) catch |err| {
            common.stderrPrint(io, alloc, "     Warning: Failed to copy SABnzbd configuration ({s}).\n", .{@errorName(err)});
            has_warnings = true;
        };
        if (common.pathExists(io, sab_dst)) {
            sab_included = true;
            common.stdoutPrint(io, alloc, "     SABnzbd sabnzbd.ini included.\n", .{});
        }
    } else {
        common.stderrPrint(io, alloc, "     Warning: SABnzbd configuration not found.\n", .{});
        has_warnings = true;
    }

    // 5. Jellyfin
    common.stdoutPrint(io, alloc, "===> [5/5] Performing Jellyfin Online SQLite Hot Backup...\n", .{});
    const jellyfin_db_src = try std.fs.path.join(alloc, &.{ ctx.home_dir, "Library", "Application Support", "jellyfin", "data", "jellyfin.db" });
    defer alloc.free(jellyfin_db_src);
    const jellyfin_db_dst = try std.fs.path.join(alloc, &.{ staging_dir, "jellyfin", "jellyfin.db" });
    defer alloc.free(jellyfin_db_dst);
    var jellyfin_included = false;
    if (common.pathExists(io, jellyfin_db_src)) {
        const sql_cmd = try std.fmt.allocPrint(alloc, ".backup '{s}'", .{jellyfin_db_dst});
        defer alloc.free(sql_cmd);
        const sql_code = common.runCommand(
            io,
            &.{ "sqlite3", jellyfin_db_src, sql_cmd },
            ctx.environ_map,
            .quiet,
        ) catch 1;
        if (sql_code == 0 and common.pathExists(io, jellyfin_db_dst)) {
            jellyfin_included = true;
            common.stdoutPrint(io, alloc, "     Jellyfin database hot backup included.\n", .{});
        } else {
            common.stderrPrint(io, alloc, "     Warning: Failed to hot backup Jellyfin database.\n", .{});
            has_warnings = true;
        }

        const jellyfin_cfg_src = try std.fs.path.join(alloc, &.{ ctx.home_dir, "Library", "Application Support", "jellyfin", "config" });
        defer alloc.free(jellyfin_cfg_src);
        if (common.isDirectory(io, jellyfin_cfg_src)) {
            const jellyfin_cfg_dst = try std.fs.path.join(alloc, &.{ staging_dir, "jellyfin", "config" });
            defer alloc.free(jellyfin_cfg_dst);
            common.copyDirRecursive(io, alloc, jellyfin_cfg_src, jellyfin_cfg_dst) catch {};
        }
    } else {
        common.stderrPrint(io, alloc, "     Warning: Jellyfin database not found at '{s}'.\n", .{jellyfin_db_src});
        has_warnings = true;
    }

    // 6. Generate metadata report
    const end_time = try common.nowDisplay(io, alloc);
    defer alloc.free(end_time);
    const status_str = if (has_warnings) "completed_with_warnings" else "success";

    const report = MediaReport{
        .timestamp = end_time,
        .status = status_str,
        .components = .{
            .radarr = if (arr_included[0]) "included" else "missing",
            .sonarr = if (arr_included[1]) "included" else "missing",
            .prowlarr = if (arr_included[2]) "included" else "missing",
            .sabnzbd = if (sab_included) "included" else "missing",
            .jellyfin = if (jellyfin_included) "included" else "missing",
        },
    };
    const report_json = try std.json.Stringify.valueAlloc(alloc, report, .{ .whitespace = .indent_2 });
    defer alloc.free(report_json);

    const staging_report = try std.fs.path.join(alloc, &.{ staging_dir, "latest_backup.json" });
    defer alloc.free(staging_report);
    {
        const f = try Io.Dir.createFileAbsolute(io, staging_report, .{});
        defer f.close(io);
        try f.writeStreamingAll(io, report_json);
        try f.writeStreamingAll(io, "\n");
    }

    // 7. Package & sync to Google Drive
    common.stdoutPrint(io, alloc, "\n===> Compressing and Syncing Archive to Google Drive...\n", .{});
    const stamp = try common.nowStamp(io, alloc);
    defer alloc.free(stamp);
    const archive_name = try std.fmt.allocPrint(alloc, "mediastack-backup-{s}.tar.gz", .{stamp});
    defer alloc.free(archive_name);
    const temp_archive = try std.fmt.allocPrint(alloc, "/tmp/{s}", .{archive_name});
    defer alloc.free(temp_archive);

    common.stdoutPrint(io, alloc, "     Creating compressed archive: {s}...\n", .{archive_name});
    const tar_code = try common.runCommand(
        io,
        &.{ "tar", "-czf", temp_archive, "-C", staging_dir, "radarr", "sonarr", "prowlarr", "sabnzbd", "jellyfin", "latest_backup.json" },
        ctx.environ_map,
        .inherit,
    );
    if (tar_code != 0) {
        common.stderrPrint(io, alloc, "Error: tar archive creation failed with exit code {d}.\n", .{tar_code});
        return 1;
    }

    common.stdoutPrint(io, alloc, "     Moving archive to Google Drive: {s}...\n", .{gdrive_dest});
    const dest_archive = try std.fs.path.join(alloc, &.{ gdrive_dest, archive_name });
    defer alloc.free(dest_archive);
    try common.moveFile(io, temp_archive, dest_archive);

    const latest_archive = try std.fs.path.join(alloc, &.{ gdrive_dest, "mediastack-backup-latest.tar.gz" });
    defer alloc.free(latest_archive);
    try Io.Dir.copyFileAbsolute(dest_archive, latest_archive, io, .{ .replace = true });

    const gdrive_report = try std.fs.path.join(alloc, &.{ gdrive_dest, "latest_backup.json" });
    defer alloc.free(gdrive_report);
    try Io.Dir.copyFileAbsolute(staging_report, gdrive_report, io, .{ .replace = true });

    common.pruneOldArchives(io, alloc, gdrive_dest, "mediastack-backup-", "mediastack-backup-latest.tar.gz", 30);

    const st = try Io.Dir.cwd().statFile(io, dest_archive, .{});
    const size_str = try common.formatHumanSize(alloc, st.size);
    defer alloc.free(size_str);

    common.stdoutPrint(io, alloc,
        \\==================================================================
        \\          Media Stack Backup Complete
        \\          Finished   : {s}
        \\          Archive    : {s} ({s})
        \\          Latest     : {s}
        \\          Status     : {s}
        \\==================================================================
        \\
    , .{ end_time, dest_archive, size_str, latest_archive, status_str });

    return 0;
}
