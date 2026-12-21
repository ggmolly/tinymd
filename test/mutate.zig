// usage: mutate <zig> <mutants.txt> <test rom> <render rom> [jp|us|eu] [only]
// mutation testing of the test roms: each mutant breaks src/ with literal replaces, the roms
// must then fail the targets the mutant names; only runs the mutants whose line contains it
// mutants.txt lines: [6btn] file `find` `replace` [`find` `replace`...] TEST NAME; scene:SCENE NAME
// each find must match exactly once, \n in find/replace is a newline, 6btn plugs a six button pad
const std = @import("std");

const Mutant = struct {
    line: usize,
    file: []const u8,
    edits: []const [2][]const u8,
    tests: []const []const u8,
    // failed targets, render scenes as "scene:NAME"; lost ones never reported (rom or emulator hang)
    fails: []const []const u8 = &.{},
    lost: []const []const u8 = &.{},
    six: bool = false,
    outcome: enum { killed, hung, survived, partial, stale, ambiguous, broken } = .broken,
};

const Ctx = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    zig: []const u8,
    rom: []const u8,
    render: []const u8,
    ref: []const u8,
    region: []const u8,
    dir: []const u8,
    mutants: []Mutant,
    // targets the unmutated roms report, others (e.g. pal only scenes on ntsc) are not checked
    known: []const []const u8 = &.{},
    next: std.atomic.Value(usize) = .init(0),
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 5) return error.Usage;
    const io = init.io;
    const cwd = std.Io.Dir.cwd();
    const list = try cwd.readFileAlloc(io, args[2], arena, .limited(1 << 20));
    const only = if (args.len > 6) args[6] else "";

    var mutants: std.ArrayList(Mutant) = .empty;
    var lines = std.mem.splitScalar(u8, list, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        if (line.len == 0 or line[0] == '#' or std.mem.indexOf(u8, line, only) == null) continue;
        var f = std.mem.splitScalar(u8, line, '`');
        var head = std.mem.tokenizeScalar(u8, f.first(), ' ');
        var file = head.next() orelse return error.Syntax;
        const six = std.mem.eql(u8, file, "6btn");
        if (six) file = head.next() orelse return error.Syntax;
        var edits: std.ArrayList([2][]const u8) = .empty;
        while (true) {
            if (std.mem.count(u8, f.rest(), "`") < 3) return error.Syntax;
            const find = try unescape(arena, f.next().?);
            _ = f.next();
            try edits.append(arena, .{ find, try unescape(arena, f.next().?) });
            if (std.mem.count(u8, f.rest(), "`") < 3) break;
            _ = f.next();
        }
        var tests: std.ArrayList([]const u8) = .empty;
        var t = std.mem.splitScalar(u8, f.rest(), ';');
        while (t.next()) |name| if (std.mem.trim(u8, name, " ").len > 0) try tests.append(arena, std.mem.trim(u8, name, " "));
        try mutants.append(arena, .{ .line = n, .file = file, .edits = edits.items, .tests = tests.items, .six = six });
    }

    // a private work dir per process, so several runs (e.g. ntsc and pal) can share the zig cache
    var tag: [8]u8 = undefined;
    io.random(&tag);
    var ctx: Ctx = .{
        .io = io,
        .gpa = init.gpa,
        .zig = args[1],
        .rom = try cwd.realPathFileAlloc(io, args[3], arena),
        .render = try cwd.realPathFileAlloc(io, args[4], arena),
        .ref = try cwd.realPathFileAlloc(io, "test/rom/render.ref", arena),
        .region = if (args.len > 5) args[5] else "auto",
        .dir = try std.fmt.allocPrint(arena, ".zig-cache/mutate/{x}", .{std.mem.readInt(u64, &tag, .little)}),
        .mutants = mutants.items,
    };
    defer cwd.deleteTree(io, ctx.dir) catch {};

    // the unmutated core gives the target names and the failures to ignore
    var base: Mutant = .{ .line = 0, .file = "md.zig", .edits = &.{}, .tests = &.{} };
    try run(&ctx, &base, "base");
    if (base.outcome == .broken or base.lost.len > 0) return error.BaseBroken;
    ctx.known = base.tests;
    std.debug.print("base: {d} targets fail without a mutant\n", .{base.fails.len});

    // each worker holds an llvm build of ~300 MB, so the count stays bounded on big machines
    const workers = try arena.alloc(std.Thread, std.math.clamp((std.Thread.getCpuCount() catch 4) / 2, 1, 8));
    for (workers) |*w| w.* = try std.Thread.spawn(.{}, worker, .{&ctx});
    for (workers) |w| w.join();

    var survivors: usize = 0;
    var hangs: usize = 0;
    for (ctx.mutants) |m| {
        if (m.outcome == .hung) hangs += 1 else if (m.outcome != .killed) survivors += 1;
        std.debug.print("{s:<9} {d:>3} {s} `{s}`\n", .{ @tagName(m.outcome), m.line, m.file, std.mem.sliceTo(m.edits[m.edits.len - 1][0], '\n') });
        if (m.outcome == .killed) continue;
        for (m.tests) |name| if (!has(ctx.known, name)) {
            continue;
        } else if (has(m.lost, name)) {
            std.debug.print("          hung before: {s}\n", .{name});
        } else if (!has(m.fails, name)) std.debug.print("          still passes: {s}\n", .{name});
        if (m.outcome == .broken or m.outcome == .hung) continue;
        std.debug.print("          fails: ", .{});
        for (m.fails) |name| if (!has(base.fails, name)) std.debug.print("{s}; ", .{name});
        std.debug.print("\n", .{});
    }

    // a typo or a region only target (v30 scenes run on pal only)
    for (ctx.mutants) |m| for (m.tests) |name| if (!has(ctx.known, name)) std.debug.print("line {d}: no target {s} here\n", .{ m.line, name });
    if (only.len > 0) return;
    // kills per target: one that no mutant breaks is unprotected (or vacuous)
    var unkilled: usize = 0;
    for (base.tests) |name| {
        if (has(base.fails, name)) continue;
        var kills: usize = 0;
        var hung: usize = 0;
        var targeted: usize = 0;
        for (ctx.mutants) |m| {
            kills += @intFromBool(has(m.fails, name));
            hung += @intFromBool(has(m.lost, name));
            targeted += @intFromBool(has(m.tests, name));
        }
        unkilled += @intFromBool(kills == 0);
        const note = if (kills != 0) "" else if (hung != 0) "  KILLED BY HANG ONLY" else "  NEVER KILLED";
        std.debug.print("coverage {d:>3} kills {d:>2} hangs {d:>2} targeted  {s}{s}\n", .{ kills, hung, targeted, name, note });
    }
    std.debug.print("{d} mutants, {d} killed by hang, {d} not killed, {d}/{d} targets never killed\n", .{ ctx.mutants.len, hangs, survivors, unkilled, base.tests.len - base.fails.len });
}

fn unescape(gpa: std.mem.Allocator, s: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, gpa, s, "\\n", "\n");
}

fn has(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

fn worker(ctx: *Ctx) void {
    while (true) {
        const i = ctx.next.fetchAdd(1, .monotonic);
        if (i >= ctx.mutants.len) return;
        var buf: [16]u8 = undefined;
        run(ctx, &ctx.mutants[i], std.fmt.bufPrint(&buf, "{d}", .{i}) catch unreachable) catch |e| {
            std.debug.print("mutant line {d}: {t}\n", .{ ctx.mutants[i].line, e });
        };
    }
}

// copies src/ into its own dir, applies the mutant, builds headless against it and runs both roms
fn run(ctx: *Ctx, m: *Mutant, id: []const u8) !void {
    const gpa = ctx.gpa;
    const dir = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ ctx.dir, id });
    defer gpa.free(dir);
    const cwd = std.Io.Dir.cwd();
    try cwd.deleteTree(ctx.io, dir);
    defer cwd.deleteTree(ctx.io, dir) catch {};
    try cwd.createDirPath(ctx.io, dir);
    gpa.free((try exec(ctx, &.{ "cp", "-r", "src", dir })).out);

    const path = try std.fmt.allocPrint(gpa, "{s}/src/{s}", .{ dir, m.file });
    defer gpa.free(path);
    var src = try cwd.readFileAlloc(ctx.io, path, gpa, .limited(1 << 20));
    defer gpa.free(src);
    for (m.edits) |e| {
        const count = std.mem.count(u8, src, e[0]);
        if (count != 1) {
            m.outcome = if (count == 0) .stale else .ambiguous;
            return;
        }
        const out = try std.mem.replaceOwned(u8, gpa, src, e[0], e[1]);
        gpa.free(src);
        src = out;
    }
    if (m.edits.len > 0) try cwd.writeFile(ctx.io, .{ .sub_path = path, .data = src });

    const exe = try std.fmt.allocPrint(gpa, "{s}/h", .{dir});
    defer gpa.free(exe);
    const emit = try std.fmt.allocPrint(gpa, "-femit-bin={s}", .{exe});
    defer gpa.free(emit);
    const md = try std.fmt.allocPrint(gpa, "-Mmd={s}/src/md.zig", .{dir});
    defer gpa.free(md);
    const cache = try std.fmt.allocPrint(gpa, "{s}/../cache", .{ctx.dir});
    defer gpa.free(cache);
    const built = try exec(ctx, &.{ ctx.zig, "build-exe", "-OReleaseFast", "--cache-dir", cache, "--dep", "md", "-Mroot=test/headless.zig", md, emit });
    gpa.free(built.out);
    if (!built.ok) return;

    var tests: std.ArrayList([]const u8) = .empty;
    var fails: std.ArrayList([]const u8) = .empty;
    // test table lines: "  FAIL  NAME<pad to 40> got ..."
    const ppm = try std.fmt.allocPrint(gpa, "{s}/x.ppm", .{dir});
    defer gpa.free(ppm);
    const t = try exec(ctx, &.{ "env", if (m.six) "TINYMD_PAD=6" else "TINYMD_PAD=3", "timeout", "60", exe, ctx.rom, "1800", ppm, ctx.region });
    defer gpa.free(t.out);
    var it = std.mem.splitScalar(u8, t.out, '\n');
    while (it.next()) |line| {
        const end = std.mem.indexOf(u8, line, " got ") orelse continue;
        if (line.len < 8) continue;
        const name = try gpa.dupe(u8, std.mem.trim(u8, line[8..end], " "));
        try tests.append(gpa, name);
        if (std.mem.eql(u8, line[2..6], "FAIL")) try fails.append(gpa, name);
    }
    // scene lines: "<hash> <w>x<h> NAME  status  ref ...", unstable or missing scenes count as failed
    const r = try exec(ctx, &.{ "timeout", "60", exe, ctx.render, "scenes", ctx.ref, ctx.region });
    defer gpa.free(r.out);
    it = std.mem.splitScalar(u8, r.out, '\n');
    while (it.next()) |line| {
        const ref = std.mem.indexOf(u8, line, " ref ") orelse continue;
        const start = (std.mem.indexOfScalarPos(u8, line, 17, ' ') orelse continue) + 1;
        const end = std.mem.indexOfPos(u8, line, start, "  ") orelse continue;
        const name = try std.mem.concat(gpa, u8, &.{ "scene:", line[start..end] });
        try tests.append(gpa, name);
        if (!std.mem.eql(u8, std.mem.trim(u8, line[end..ref], " "), "pass")) try fails.append(gpa, name);
    }
    m.fails = fails.items;
    if (m.edits.len == 0) {
        m.tests = tests.items;
        m.outcome = if (t.ok and r.ok) .killed else .broken;
        return;
    }
    var lost: std.ArrayList([]const u8) = .empty;
    var want: usize = 0;
    var hit: usize = 0;
    for (m.tests) |name| if (has(ctx.known, name)) {
        want += 1;
        hit += @intFromBool(has(m.fails, name));
        if (!has(tests.items, name)) try lost.append(gpa, name);
    };
    m.lost = lost.items;
    m.outcome = if (hit == want) .killed else if (hit + m.lost.len == want) .hung else if (hit > 0) .partial else .survived;
}

// runs a command, returns stdout+stderr and whether it exited with 0
fn exec(ctx: *Ctx, argv: []const []const u8) !struct { out: []u8, ok: bool } {
    const r = try std.process.run(ctx.gpa, ctx.io, .{ .argv = argv });
    defer ctx.gpa.free(r.stderr);
    defer ctx.gpa.free(r.stdout);
    const ok = r.term.success();
    if (!ok and !std.mem.eql(u8, argv[0], "timeout") and !std.mem.eql(u8, argv[0], "env")) std.debug.print("{s} failed: {s}\n", .{ argv[0], r.stderr[0..@min(r.stderr.len, 2000)] });
    return .{ .out = try std.mem.concat(ctx.gpa, u8, &.{ r.stdout, r.stderr }), .ok = ok };
}
