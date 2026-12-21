const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // desktop player
    const sdl_h = b.addWriteFiles().add("sdl.h", "#include <SDL3/SDL.h>\n");
    const sdl = b.addTranslateC(.{ .root_source_file = sdl_h, .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{ .name = "tinymd", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "md", .module = core(b, target, optimize) },
            .{ .name = "sdl", .module = sdl.createModule() },
        },
    }) });
    if (target.result.os.tag == .windows) {
        // official SDL3 mingw devel release: headers, import lib and the dll shipped next to the exe
        const dep = b.lazyDependency("sdl3_mingw", .{}) orelse return;
        const dir = if (target.result.cpu.arch == .x86) "i686-w64-mingw32" else "x86_64-w64-mingw32";
        sdl.addIncludePath(dep.path(b.fmt("{s}/include", .{dir})));
        exe.root_module.addObjectFile(dep.path(b.fmt("{s}/lib/libSDL3.dll.a", .{dir})));
        exe.subsystem = .windows;
        b.getInstallStep().dependOn(&b.addInstallBinFile(dep.path(b.fmt("{s}/bin/SDL3.dll", .{dir})), "SDL3.dll").step);
    } else {
        sdl.linkSystemLibrary("SDL3", .{});
        exe.root_module.linkSystemLibrary("SDL3", .{});
    }
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the desktop player").dependOn(&run.step);

    // web player
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm = b.addExecutable(.{ .name = "tinymd", .root_module = b.createModule(.{
        .root_source_file = b.path("src/web.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
        .imports = &.{.{ .name = "md", .module = core(b, wasm_target, .ReleaseSmall) }},
    }) });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    const web = b.step("web", "Build the web player into zig-out/web");
    // wasm-opt is optional: shrink the module when binaryen is installed
    if (b.findProgram(.{ .names = &.{"wasm-opt"} })) |wasm_opt| {
        const opt = b.addSystemCommand(&.{ wasm_opt, "-Oz", "--enable-bulk-memory", "--enable-sign-ext", "--enable-nontrapping-float-to-int", "--enable-mutable-globals", "-o" });
        const out = opt.addOutputFileArg("tinymd.wasm");
        opt.addArtifactArg(wasm);
        web.dependOn(&b.addInstallFile(out, "web/tinymd.wasm").step);
    } else web.dependOn(&b.addInstallArtifact(wasm, .{ .dest_dir = .{ .override = .{ .custom = "web" } } }).step);
    web.dependOn(&b.addInstallFile(b.path("web/index.html"), "web/index.html").step);

    // developer tools: cpu test suites, chip diff tests, headless runner, accuracy test rom
    tool(b, "test-m68k", "Run the SingleStepTests 68000 suite", "test/m68k.zig", core(b, target, .ReleaseFast));
    tool(b, "test-z80", "Run the SingleStepTests Z80 suite and zexall", "test/z80.zig", core(b, target, .ReleaseFast));
    tool(b, "headless", "Run a ROM without a window: headless <rom> [frames] [out.ppm]", "test/headless.zig", core(b, target, .ReleaseFast));

    // ym2612 diff test against the original Nuked-OPN2 c code
    const opn2 = b.addTranslateC(.{ .root_source_file = b.path("refs/emu/Nuked-OPN2/ym3438.h"), .target = target, .optimize = .ReleaseFast });
    const ym = b.addExecutable(.{ .name = "test-ym", .root_module = b.createModule(.{
        .root_source_file = b.path("test/ym2612.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
        .imports = &.{ .{ .name = "md", .module = core(b, target, .ReleaseFast) }, .{ .name = "c", .module = opn2.createModule() } },
    }) });
    ym.root_module.addCSourceFile(.{ .file = b.path("refs/emu/Nuked-OPN2/ym3438.c"), .flags = &.{"-O3"} });
    b.step("test-ym", "Diff the YM2612 against Nuked-OPN2, measure speed").dependOn(&b.addRunArtifact(ym).step);

    // accuracy test rom: assemble, link, then pad and checksum into zig-out/tinymd-test.bin
    const as = b.addSystemCommand(&.{ "m68k-unknown-linux-gnu-as", "-m68000", "--register-prefix-optional" });
    as.addPrefixedDirectoryArg("-I", b.path("test/rom"));
    as.addFileArg(b.path("test/rom/test.s"));
    as.addFileInput(b.path("test/rom/font.s"));
    const obj = as.addPrefixedOutputFileArg("-o", "test.o");
    const ld = b.addSystemCommand(&.{"m68k-unknown-linux-gnu-ld"});
    ld.addPrefixedFileArg("-T", b.path("test/rom/link.ld"));
    ld.addFileArg(obj);
    const elf = ld.addPrefixedOutputFileArg("-o", "test.elf");
    const objcopy = b.addSystemCommand(&.{ "m68k-unknown-linux-gnu-objcopy", "-O", "binary" });
    objcopy.addFileArg(elf);
    const raw = objcopy.addOutputFileArg("test.raw");
    const fix = b.addRunArtifact(b.addExecutable(.{ .name = "romfix", .root_module = b.createModule(.{
        .root_source_file = b.path("test/rom/fix.zig"),
        .target = b.graph.host,
    }) }));
    fix.addFileArg(raw);
    const rom = fix.addOutputFileArg("tinymd-test.bin");
    b.step("rom", "Build the accuracy test rom into zig-out/tinymd-test.bin").dependOn(&b.addInstallFile(rom, "tinymd-test.bin").step);
}

fn core(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize) *std.Build.Module {
    return b.createModule(.{ .root_source_file = b.path("src/md.zig"), .target = target, .optimize = optimize });
}

fn tool(b: *std.Build, name: []const u8, desc: []const u8, path: []const u8, md: *std.Build.Module) void {
    const exe = b.addExecutable(.{ .name = name, .root_module = b.createModule(.{
        .root_source_file = b.path(path),
        .target = md.resolved_target,
        .optimize = .ReleaseFast,
        .imports = &.{.{ .name = "md", .module = md }},
    }) });
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    run.step.dependOn(&b.addInstallArtifact(exe, .{}).step);
    b.step(name, desc).dependOn(&run.step);
}
