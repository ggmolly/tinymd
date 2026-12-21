const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // desktop player
    const sdl_h = b.addWriteFiles().add("sdl.h", "#include <SDL3/SDL.h>\n");
    const sdl = b.addTranslateC(.{ .root_source_file = sdl_h, .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{
        .name = "tinymd",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            // zig code never runs on sdl threads; drop the tls/locking and unwind info (windows seh needs it)
            .single_threaded = true,
            .strip = if (optimize == .small) true else null,
            .unwind_tables = if (optimize == .small and target.result.os.tag != .windows) .none else null,
            .imports = &.{
                .{ .name = "md", .module = core(b, target, optimize) },
                .{ .name = "sdl", .module = sdl.createModule() },
            },
        }),
    });
    if (target.result.os.tag == .windows or target.result.os.tag == .macos) {
        // static sdl built from source: one self-contained exe, only the subsystems we use
        // cross-compiling to macos needs apple's sdk: -Dmacos_sdk=/path/to/MacOSX.sdk
        const sdk: ?std.Build.LazyPath = if (b.option([]const u8, "macos_sdk", "macOS SDK path, needed to cross-compile to macOS")) |p| .{ .cwd_relative = p } else null;
        const dep = b.lazyDependency("sdl", .{
            .target = target,
            .optimize = optimize,
            .strip = true,
            .lto = @as(?std.zig.LtoMode, if (target.result.os.tag == .windows) .full else null), // lto needs lld, so not on macos
            .build_config_h_overrides = sdl_trim,
            .system_include_path = if (sdk) |s| s.path(b, "usr/include") else null,
            .system_framework_path = if (sdk) |s| s.path(b, "System/Library/Frameworks") else null,
            .library_path = if (sdk) |s| s.path(b, "usr/lib") else null,
        }) orelse return;
        const lib = dep.artifact("SDL3");
        sdl.addIncludePath(lib.getEmittedIncludeTree());
        exe.root_module.linkLibrary(lib);
        if (sdk) |s| {
            exe.root_module.addSystemFrameworkPath(s.path(b, "System/Library/Frameworks"));
            exe.root_module.addLibraryPath(s.path(b, "usr/lib"));
        }
        if (target.result.os.tag == .windows) exe.subsystem = .windows;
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

    // ym2612 lockstep test against the gate level core of Nuked-MD
    const fm = b.addTranslateC(.{ .root_source_file = b.path("refs/emu/Nuked-MD/fm.h"), .target = target, .optimize = .ReleaseFast });
    const ym = b.addExecutable(.{ .name = "test-ym", .root_module = b.createModule(.{
        .root_source_file = b.path("test/ym2612.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
        .imports = &.{ .{ .name = "md", .module = core(b, target, .ReleaseFast) }, .{ .name = "c", .module = fm.createModule() } },
    }) });
    ym.root_module.addCSourceFile(.{ .file = b.path("refs/emu/Nuked-MD/fm.c"), .flags = &.{"-O3"} });
    const run_ym = b.addRunArtifact(ym);
    run_ym.addPassthruArgs();
    b.step("test-ym", "Run the YM2612 in lockstep with Nuked-MD: test-ym [fuzz [seed]]").dependOn(&run_ym.step);

    // accuracy test rom: assemble, link, then pad and checksum into zig-out/tinymd-test.bin
    const fix = b.addRunArtifact(b.addExecutable(.{ .name = "romfix", .root_module = b.createModule(.{
        .root_source_file = b.path("test/rom/fix.zig"),
        .target = b.graph.host,
    }) }));
    fix.addFileArg(m68kRom(b, "test", &.{ "font", "joy", "cpu", "vdp", "bus", "ym", "pad", "cart" }));
    const rom = fix.addOutputFileArg("tinymd-test.bin");
    // rendering test rom: scenes hashed by `headless <rom> scenes test/rom/render.ref`
    const render = b.addInstallFile(m68kRom(b, "render", &.{ "font", "joy" }), "tinymd-render.bin");
    const rom_step = b.step("rom", "Build the test roms into zig-out/tinymd-test.bin and tinymd-render.bin");
    rom_step.dependOn(&b.addInstallFile(rom, "tinymd-test.bin").step);
    rom_step.dependOn(&render.step);

    // mutation testing of the test roms: every mutant in test/mutants.txt must make its targets fail
    const mutate = b.addRunArtifact(b.addExecutable(.{ .name = "mutate", .root_module = b.createModule(.{ .root_source_file = b.path("test/mutate.zig"), .target = b.graph.host, .optimize = .ReleaseFast }) }));
    mutate.addArg(b.graph.zig_exe);
    mutate.addFileArg(b.path("test/mutants.txt"));
    mutate.addFileArg(rom);
    mutate.addFileArg(render.source);
    mutate.addPassthruArgs();
    mutate.setCwd(b.path("."));
    mutate.has_side_effects = true;
    b.step("mutate", "Mutation test the test roms: mutate [jp|us|eu] [only]").dependOn(&mutate.step);
}

// assembles test/rom/<name>.s (including test/rom/<inc>.s) into a raw 68000 binary
fn m68kRom(b: *std.Build, name: []const u8, inc: []const []const u8) std.Build.LazyPath {
    const as = b.addSystemCommand(&.{ "m68k-unknown-linux-gnu-as", "-m68000", "--register-prefix-optional" });
    as.addPrefixedDirectoryArg("-I", b.path("test/rom"));
    as.addFileArg(b.path(b.fmt("test/rom/{s}.s", .{name})));
    for (inc) |f| as.addFileInput(b.path(b.fmt("test/rom/{s}.s", .{f})));
    const obj = as.addPrefixedOutputFileArg("-o", b.fmt("{s}.o", .{name}));
    const ld = b.addSystemCommand(&.{"m68k-unknown-linux-gnu-ld"});
    ld.addPrefixedFileArg("-T", b.path("test/rom/link.ld"));
    ld.addFileArg(obj);
    const elf = ld.addPrefixedOutputFileArg("-o", b.fmt("{s}.elf", .{name}));
    const objcopy = b.addSystemCommand(&.{ "m68k-unknown-linux-gnu-objcopy", "-O", "binary" });
    objcopy.addFileArg(elf);
    return objcopy.addOutputFileArg(b.fmt("{s}.raw", .{name}));
}

// sdl parts tinymd never touches: d3d11/metal + software renderers stay, gl/vulkan/gpu stacks go
const sdl_trim: []const []const u8 = &.{
    "-DSDL_CAMERA_DISABLED=1",   "-DSDL_HAPTIC_DISABLED=1",   "-DSDL_POWER_DISABLED=1",     "-DSDL_DIALOG_DISABLED=1",
    "-DSDL_GPU_DISABLED=1",      "-USDL_VIDEO_RENDER_GPU",    "-USDL_VIDEO_RENDER_D3D",     "-USDL_VIDEO_RENDER_D3D12",
    "-USDL_VIDEO_RENDER_VULKAN", "-USDL_VIDEO_RENDER_OGL",    "-USDL_VIDEO_RENDER_OGL_ES2", "-USDL_VIDEO_VULKAN",
    "-USDL_VIDEO_OPENGL",        "-USDL_VIDEO_OPENGL_ES2",    "-USDL_VIDEO_OPENGL_WGL",     "-USDL_VIDEO_OPENGL_CGL",
    "-USDL_VIDEO_OPENGL_EGL",    "-USDL_GPU_D3D12",           "-USDL_GPU_VULKAN",           "-USDL_GPU_METAL",
    "-USDL_AUDIO_DRIVER_DISK",   "-USDL_AUDIO_DRIVER_DSOUND", "-USDL_VIDEO_DRIVER_DUMMY",   "-USDL_VIDEO_DRIVER_OFFSCREEN",
    "-USDL_JOYSTICK_VIRTUAL",
};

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
