const std = @import("std");
const builtin = @import("builtin");
const args = @import("args");
const process = std.process;
const fs = std.fs;
const posix = std.posix;
const Io = std.Io;

const REPO_URL = "https://github.com/chen-gz/mac-config";
const HTTPS_REPO_URL = "https://github.com/chen-gz/mac-config.git";
const SSH_REPO_URL = "git@github.com:chen-gz/mac-config.git";
const DEFAULT_TARGET_DIR = ".config/nix-darwin";

fn setGitRemote(io: Io, target_dir: []const u8, url: []const u8, environ_map: *process.Environ.Map) void {
    var child = process.spawn(io, .{
        .argv = &.{ "git", "-C", target_dir, "remote", "set-url", "origin", url },
        .stdout = .ignore,
        .stderr = .ignore,
        .environ_map = environ_map,
    }) catch return;
    _ = child.wait(io) catch {};
}

fn ensureGitSshRemote(io: Io, target_dir: []const u8, environ_map: *process.Environ.Map) void {
    setGitRemote(io, target_dir, SSH_REPO_URL, environ_map);
}

const Color = struct {
    const blue = "\x1b[0;34m";
    const green = "\x1b[0;32m";
    const red = "\x1b[0;31m";
    const reset = "\x1b[0m";
};

fn log(msg: []const u8) void {
    std.debug.print("{s}[BOOTSTRAP]{s} {s}\n", .{ Color.blue, Color.reset, msg });
}

fn success(msg: []const u8) void {
    std.debug.print("{s}[SUCCESS]{s} {s}\n", .{ Color.green, Color.reset, msg });
}

fn err(msg: []const u8) void {
    std.debug.print("{s}[ERROR]{s} {s}\n", .{ Color.red, Color.reset, msg });
}

fn run(io: Io, cmd_args: []const []const u8, cwd: ?[]const u8, environ_map: *process.Environ.Map) !void {
    if (environ_map.get("NIX_CONFIG") == null) {
        try environ_map.put("NIX_CONFIG", "experimental-features = nix-command flakes");
    }
    try environ_map.put("NIXPKGS_ALLOW_UNFREE", "1");

    var child = try process.spawn(io, .{
        .argv = cmd_args,
        .cwd = if (cwd) |c| .{ .path = c } else .inherit,
        .environ_map = environ_map,
    });
    
    const term = try child.wait(io);
    switch (term) {
        .exited => |code| if (code != 0) {
            std.debug.print("Command failed with exit code {}\n", .{code});
            return error.CommandFailed;
        },
        else => return error.CommandFailed,
    }
}

fn runStatus(io: Io, cmd_args: []const []const u8, cwd: ?[]const u8, environ_map: *process.Environ.Map) bool {
    if (environ_map.get("NIX_CONFIG") == null) {
        environ_map.put("NIX_CONFIG", "experimental-features = nix-command flakes") catch {};
    }
    environ_map.put("NIXPKGS_ALLOW_UNFREE", "1") catch {};

    var child = process.spawn(io, .{
        .argv = cmd_args,
        .cwd = if (cwd) |c| .{ .path = c } else .inherit,
        .stdout = .ignore,
        .stderr = .ignore,
        .environ_map = environ_map,
    }) catch return false;

    const term = child.wait(io) catch return false;
    return term == .exited and term.exited == 0;
}

fn hasTool(io: Io, name: []const u8) bool {
    var child = process.spawn(io, .{
        .argv = &.{ "which", name },
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return false;
    const term = child.wait(io) catch return false;
    return term == .exited and term.exited == 0;
}

fn pathExists(io: Io, allocator: std.mem.Allocator, base: []const u8, rel: []const u8) bool {
    const full = std.fs.path.join(allocator, &.{ base, rel }) catch return false;
    defer allocator.free(full);
    if (std.Io.Dir.accessAbsolute(io, full, .{})) |_| {
        return true;
    } else |_| {
        return false;
    }
}

fn getGithubToken(io: Io, allocator: std.mem.Allocator, target_dir: []const u8) ?[]const u8 {
    const candidates = [_][]const u8{
        "keys/github-token.gpg",
        "keys/github-token.asc",
        "keys/github_token.gpg",
        "keys/github_token.asc",
    };

    var token_path: ?[]const u8 = null;
    for (candidates) |rel_path| {
        const full_path = std.fs.path.join(allocator, &.{ target_dir, rel_path }) catch continue;
        defer allocator.free(full_path);
        if (std.Io.Dir.accessAbsolute(io, full_path, .{})) |_| {
            token_path = allocator.dupe(u8, full_path) catch return null;
            break;
        } else |_| {}
    }

    const path = token_path orelse return null;
    defer allocator.free(path);

    var child = process.spawn(io, .{
        .argv = &.{ "gpg", "--quiet", "-d", path },
        .stdout = .pipe,
        .stderr = .ignore,
    }) catch return null;

    var stream_buf: [1024]u8 = undefined;
    var reader = child.stdout.?.reader(io, &stream_buf);
    var buf: [1024]u8 = undefined;
    const n = reader.interface.readSliceShort(&buf) catch return null;
    _ = child.wait(io) catch return null;

    const trimmed = std.mem.trim(u8, buf[0..n], &.{ ' ', '\t', '\r', '\n' });
    if (trimmed.len == 0) return null;
    return allocator.dupe(u8, trimmed) catch null;
}

fn ensureGithubTokenEnv(io: Io, allocator: std.mem.Allocator, target_dir: []const u8, environ_map: *process.Environ.Map) void {
    if (getGithubToken(io, allocator, target_dir)) |token| {
        log("Decrypted GitHub API token successfully.");
        environ_map.put("GITHUB_TOKEN", token) catch {};
        environ_map.put("HOMEBREW_GITHUB_API_TOKEN", token) catch {};
        const nix_config = std.fmt.allocPrint(allocator, "experimental-features = nix-command flakes\naccess-tokens = github.com={s}", .{token}) catch return;
        environ_map.put("NIX_CONFIG", nix_config) catch {};
    }
}


fn getTargetDir(io: Io, allocator: std.mem.Allocator, environ_map: *process.Environ.Map) ![]const u8 {
    // 1. Check if we are running from a directory with flake.nix (ignore EPERM/ENOENT cwd errors)
    var buf: [posix.PATH_MAX]u8 = undefined;
    if (std.process.currentPath(io, &buf)) |n| {
        const cwd = buf[0..n];
        const flake_path = try std.fs.path.join(allocator, &.{ cwd, "flake.nix" });
        defer allocator.free(flake_path);

        if (std.Io.Dir.accessAbsolute(io, flake_path, .{})) |_| {
            return try allocator.dupe(u8, cwd);
        } else |_| {}
    } else |_| {}

    // 2. Fallback to default target dir in HOME
    const home = environ_map.get("HOME") orelse return error.HomeNotFound;
    return try std.fs.path.join(allocator, &.{ home, DEFAULT_TARGET_DIR });
}

fn installNix(io: Io, environ_map: *process.Environ.Map) !void {
    if (comptime builtin.os.tag == .macos) {
        // Check Xcode tools (macOS only)
        var child = process.spawn(io, .{
            .argv = &.{ "xcode-select", "-p" },
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch |e| return e;
        const term = try child.wait(io);
        switch (term) {
            .exited => |code| if (code != 0) {
                log("Installing Xcode Command Line Tools...");
                try run(io, &.{ "xcode-select", "--install" }, null, environ_map);
                std.debug.print("Please complete the installation and press Enter...\n", .{});
                var buf: [1]u8 = undefined;
                _ = posix.read(posix.STDIN_FILENO, &buf) catch 0;
            },
            else => {},
        }
    }

    // Check Nix
    {
        var child = process.spawn(io, .{
            .argv = &.{ "which", "nix" },
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch |e| return e;
        const term = try child.wait(io);
        switch (term) {
            .exited => |code| if (code != 0) {
                log("Nix not found. Installing...");
                try run(io, &.{ "curl", "-L", "https://install.determinate.systems/nix", "-o", "install-nix.sh" }, null, environ_map);
                defer {
                    _ = run(io, &.{ "rm", "-f", "install-nix.sh" }, null, environ_map) catch {};
                }
                try run(io, &.{ "sh", "install-nix.sh", "install" }, null, environ_map);
            },
            else => {},
        }
    }
}

fn ensureConfig(io: Io, target_dir: []const u8, environ_map: *process.Environ.Map) !void {
    var child = try process.spawn(io, .{
        .argv = &.{ "ls", "-d", target_dir },
        .stdout = .ignore,
        .stderr = .ignore,
    });
    const term = try child.wait(io);
    if (term == .exited and term.exited == 0) {
        log("Configuration directory already exists.");
    } else {
        log("Cloning configuration...");
        try run(io, &.{ "git", "clone", REPO_URL, target_dir }, null, environ_map);
    }
    ensureGitSshRemote(io, target_dir, environ_map);
}

fn ensureJujutsu(io: Io, target_dir: []const u8, environ_map: *process.Environ.Map) !void {
    // Check if jj is installed
    {
        var child = process.spawn(io, .{
            .argv = &.{ "which", "jj" },
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch |e| return e;
        const term = try child.wait(io);
        if (term != .exited or term.exited != 0) return;
    }

    // Check if it is already a jj repo
    {
        var jj_path_buf: [posix.PATH_MAX]u8 = undefined;
        const jj_path = try std.fmt.bufPrint(&jj_path_buf, "{s}/.jj", .{target_dir});
        
        var child = process.spawn(io, .{
            .argv = &.{ "ls", "-d", jj_path },
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch |e| return e;
        const term = try child.wait(io);
        if (term == .exited and term.exited == 0) return;
    }

    // Check if it is a git repo
    {
        var git_path_buf: [posix.PATH_MAX]u8 = undefined;
        const git_path = try std.fmt.bufPrint(&git_path_buf, "{s}/.git", .{target_dir});
        
        var child = process.spawn(io, .{
            .argv = &.{ "ls", "-d", git_path },
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch |e| return e;
        const term = try child.wait(io);
        if (term != .exited or term.exited != 0) return;
    }

    log("Initializing Jujutsu (jj) repository...");
    try run(io, &.{ "jj", "git", "init", "--git-repo", "." }, target_dir, environ_map);
}

fn pullFromRemote(io: Io, allocator: std.mem.Allocator, target_dir: []const u8, environ_map: *process.Environ.Map) !void {
    if (pathExists(io, allocator, target_dir, ".jj") and hasTool(io, "jj")) {
        log("Pulling latest configuration from GitHub via Jujutsu (jj)...");
        ensureGitSshRemote(io, target_dir, environ_map);
        if (!runStatus(io, &.{ "jj", "git", "fetch" }, target_dir, environ_map)) {
            log("SSH fetch failed, falling back to HTTPS...");
            setGitRemote(io, target_dir, HTTPS_REPO_URL, environ_map);
            defer ensureGitSshRemote(io, target_dir, environ_map);
            try run(io, &.{ "jj", "git", "fetch" }, target_dir, environ_map);
        }
        try run(io, &.{ "jj", "rebase", "-d", "main@origin" }, target_dir, environ_map);
    } else if (pathExists(io, allocator, target_dir, ".git") and hasTool(io, "git")) {
        log("Pulling latest configuration from GitHub via Git...");
        ensureGitSshRemote(io, target_dir, environ_map);
        if (!runStatus(io, &.{ "git", "-C", target_dir, "pull", "--rebase", "--autostash", "origin", "main" }, null, environ_map)) {
            log("SSH pull failed, falling back to HTTPS...");
            try run(io, &.{ "git", "-C", target_dir, "pull", "--rebase", "--autostash", HTTPS_REPO_URL, "main" }, null, environ_map);
        }
    }

    if (pathExists(io, allocator, target_dir, "build.zig") and hasTool(io, "zig")) {
        log("Ensuring bootstrap helper is up to date...");
        try run(io, &.{ "zig", "build" }, target_dir, environ_map);
    }
}

fn sudoCmd(io: Io) []const u8 {
    if (comptime builtin.os.tag == .linux) {
        if (std.Io.Dir.accessAbsolute(io, "/run/wrappers/bin/sudo", .{})) |_| {
            return "/run/wrappers/bin/sudo";
        } else |_| {}
    }
    return "sudo";
}

fn deploy(io: Io, allocator: std.mem.Allocator, target_dir: []const u8, flake_name: []const u8, extra_args: []const []const u8, environ_map: *process.Environ.Map) !void {
    log("Deploying configuration...");

    const flake_path = try std.fmt.allocPrint(allocator, "path:{s}#{s}", .{ target_dir, flake_name });
    defer allocator.free(flake_path);

    if (comptime builtin.os.tag == .linux) {
        if (std.mem.eql(u8, flake_name, "nixos")) {
            log("Building and switching NixOS system configuration...");
            var cmd_args: std.ArrayListUnmanaged([]const u8) = .empty;
            defer cmd_args.deinit(allocator);
            try cmd_args.appendSlice(allocator, &.{ sudoCmd(io), "nixos-rebuild", "switch", "--flake", flake_path });
            try cmd_args.appendSlice(allocator, extra_args);
            try run(io, cmd_args.items, null, environ_map);
            return;
        }

        log("Building and switching Home Manager configuration...");
        var cmd_args: std.ArrayListUnmanaged([]const u8) = .empty;
        defer cmd_args.deinit(allocator);
        try cmd_args.appendSlice(allocator, &.{ "nix", "run", "github:nix-community/home-manager", "--", "switch", "-b", "backup", "--impure", "--flake", flake_path });
        try cmd_args.appendSlice(allocator, extra_args);
        try run(io, cmd_args.items, null, environ_map);
        return;
    }

    // macOS: Ensure synthetic.conf
    {
        var child = try process.spawn(io, .{
            .argv = &.{ "ls", "/etc/synthetic.conf" },
            .stdout = .ignore,
            .stderr = .ignore,
        });
        const term = try child.wait(io);
        switch (term) {
            .exited => |code| if (code != 0) {
                log("Creating /etc/synthetic.conf...");
                try run(io, &.{ "sudo", "touch", "/etc/synthetic.conf" }, null, environ_map);
            },
            else => {},
        }
    }

    log("Building and switching configuration...");
    // We use a bash wrapper to ensure ulimit and environment variables are passed through sudo
    var args_list: std.ArrayListUnmanaged([]const u8) = .empty;
    
    const github_token = environ_map.get("GITHUB_TOKEN");
    const nix_config_arg = if (github_token) |t|
        try std.fmt.allocPrint(allocator, "NIX_CONFIG=experimental-features = nix-command flakes\naccess-tokens = github.com={s}", .{t})
    else
        try allocator.dupe(u8, "NIX_CONFIG=experimental-features = nix-command flakes");
    defer allocator.free(nix_config_arg);

    try args_list.appendSlice(allocator, &.{ "sudo", "-H", nix_config_arg, "NIXPKGS_ALLOW_UNFREE=1" });

    if (github_token) |t| {
        const gt_arg = try std.fmt.allocPrint(allocator, "GITHUB_TOKEN={s}", .{t});
        const hbt_arg = try std.fmt.allocPrint(allocator, "HOMEBREW_GITHUB_API_TOKEN={s}", .{t});
        try args_list.append(allocator, gt_arg);
        try args_list.append(allocator, hbt_arg);
    }

    try args_list.appendSlice(allocator, &.{ "bash", "-c" });

    const export_tokens = if (github_token) |t|
        try std.fmt.allocPrint(allocator, "export GITHUB_TOKEN='{s}'; export HOMEBREW_GITHUB_API_TOKEN='{s}'; ", .{ t, t })
    else
        try allocator.dupe(u8, "");
    defer allocator.free(export_tokens);
    
    const cmd = try std.fmt.allocPrint(allocator, "{s}ulimit -n 4096 2>/dev/null || true; [ -f /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh ] && . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh; nix run github:LnL7/nix-darwin -- switch --flake '{s}'", .{ export_tokens, flake_path });
    defer allocator.free(cmd);
    
    // Append extra args to the command string
    var full_cmd: std.ArrayListUnmanaged(u8) = .empty;
    defer full_cmd.deinit(allocator);
    try full_cmd.appendSlice(allocator, cmd);
    for (extra_args) |arg| {
        try full_cmd.append(allocator, ' ');
        try full_cmd.appendSlice(allocator, arg);
    }
    
    try args_list.append(allocator, try full_cmd.toOwnedSlice(allocator));

    try run(io, args_list.toOwnedSlice(allocator) catch unreachable, null, environ_map);
}

const GlobalOptions = struct {
    help: bool = false,

    pub const shorthands = .{
        .h = "help",
    };
};

const Verb = union(enum) {
    pull: struct {},
    update: struct {},
    @"update-nixos": struct {},
    check: struct {},
    format: struct {},
    clean: struct {},
    deploy: struct {},
    help: struct {},
    // Allow bootstrap directly via config names as subcommands
    @"gg-mac-mini": struct {},
    @"gg-mac-air": struct {},
    nixos: struct {},
    @"gg-linux": struct {},
};

fn printHelp() void {
    std.debug.print(
        \\Usage: bootstrap [command|config]
        \\
        \\Commands:
        \\  pull            Pull latest config from GitHub and rebuild bootstrap
        \\  update          Pull latest config from GitHub and update flake inputs
        \\  update-nixos    Pull latest config, update nixpkgs-nixos, and deploy NixOS system
        \\  check           Verify the flake configuration
        \\  format          Format all Nix files
        \\  clean           Garbage collect old generations
        \\  deploy <config> Deploy a specific configuration
        \\  help            Show this help
        \\
        \\Configs (as subcommands):
        \\  gg-mac-mini     Full bootstrap for guangzong-mac-mini
        \\  gg-mac-air      Full bootstrap for guangzong-mac-air
        \\  nixos           Full bootstrap for NixOS desktop
        \\  gg-linux        Standalone Home Manager for Linux
        \\
    , .{});
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const environ_map = init.environ_map;
    const io = init.io;

    // Increase file descriptor limit
    if (posix.setrlimit(.NOFILE, .{ .cur = 4096, .max = 4096 })) |_| {} else |_| {}

    const result = args.parseWithVerbForCurrentProcess(GlobalOptions, Verb, init, .print) catch return;
    defer result.deinit();

    if (result.options.help) {
        printHelp();
        return;
    }

    const target_dir = try getTargetDir(io, arena, environ_map);
    ensureGithubTokenEnv(io, arena, target_dir, environ_map);


    const verb = result.verb orelse {
        printHelp();
        return;
    };

    switch (verb) {
        .pull => {
            try ensureConfig(io, target_dir, environ_map);
            try ensureJujutsu(io, target_dir, environ_map);
            try pullFromRemote(io, arena, target_dir, environ_map);
        },
        .update => {
            try ensureConfig(io, target_dir, environ_map);
            try ensureJujutsu(io, target_dir, environ_map);
            try pullFromRemote(io, arena, target_dir, environ_map);
            try run(io, &.{ "nix", "flake", "update" }, target_dir, environ_map);
        },
        .@"update-nixos" => {
            try ensureConfig(io, target_dir, environ_map);
            try ensureJujutsu(io, target_dir, environ_map);
            try pullFromRemote(io, arena, target_dir, environ_map);
            try run(io, &.{ "nix", "flake", "update", "nixpkgs-nixos" }, target_dir, environ_map);
            try deploy(io, arena, target_dir, "nixos", result.positionals, environ_map);
        },
        .check => try run(io, &.{ "nix", "flake", "check" }, target_dir, environ_map),
        .format => try run(io, &.{ "nix", "fmt" }, target_dir, environ_map),
        .clean => {
            log("Cleaning user generations...");
            try run(io, &.{ "nix-collect-garbage", "-d" }, null, environ_map);
            log("Cleaning system generations (requires sudo)...");
            try run(io, &.{ sudoCmd(io), "nix-collect-garbage", "-d" }, null, environ_map);
        },
        .help => printHelp(),
        .deploy => {
            if (result.positionals.len < 1) {
                err("Config name required for deploy");
                return;
            }
            try ensureConfig(io, target_dir, environ_map);
            try ensureJujutsu(io, target_dir, environ_map);
            try deploy(io, arena, target_dir, result.positionals[0], result.positionals[1..], environ_map);
        },
        .@"gg-mac-mini" => {
            try installNix(io, environ_map);
            try ensureConfig(io, target_dir, environ_map);
            try ensureJujutsu(io, target_dir, environ_map);
            try deploy(io, arena, target_dir, "gg-mac-mini", result.positionals, environ_map);
            success("Setup complete! Please restart your shell.");
        },
        .@"gg-mac-air" => {
            try installNix(io, environ_map);
            try ensureConfig(io, target_dir, environ_map);
            try ensureJujutsu(io, target_dir, environ_map);
            try deploy(io, arena, target_dir, "gg-mac-air", result.positionals, environ_map);
            success("Setup complete! Please restart your shell.");
        },
        .nixos => {
            try ensureConfig(io, target_dir, environ_map);
            try ensureJujutsu(io, target_dir, environ_map);
            try deploy(io, arena, target_dir, "nixos", result.positionals, environ_map);
            success("Setup complete! Please restart your shell.");
        },
        .@"gg-linux" => {
            try installNix(io, environ_map);
            try ensureConfig(io, target_dir, environ_map);
            try ensureJujutsu(io, target_dir, environ_map);
            try deploy(io, arena, target_dir, "gg-linux", result.positionals, environ_map);
            success("Setup complete! Please restart your shell.");
        },

    }
}
