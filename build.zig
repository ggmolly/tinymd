const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // desktop player
    const sdl = b.addTranslateC(.{ .root_source_file = b.path("src/desktop/ui/ui.h"), .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{
        .name = "tinymd",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/desktop/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            // zig code never runs on sdl threads; drop the tls/locking and unwind info (windows seh needs it)
            .single_threaded = true,
            .strip = if (optimize == .small) true else null,
            .unwind_tables = if (optimize == .small and target.result.os.tag != .windows) .none else null,
            .imports = &.{
                .{ .name = "md", .module = core(b, target, optimize, true) },
                .{ .name = "c", .module = sdl.createModule() },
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
        for (sdl_macros) |m| lib.root_module.addCMacro(m, "1");
        exe.discard_local_symbols = optimize == .small;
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
    exe.link_gc_sections = true;
    const imgui = b.dependency("imgui", .{});
    exe.root_module.addIncludePath(imgui.path("."));
    exe.root_module.addCSourceFiles(.{ .root = b.path("src/desktop/ui"), .files = ui_files, .flags = ui_flags });
    exe.root_module.addCSourceFiles(.{ .root = imgui.path("."), .files = imgui_files, .flags = ui_flags });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the desktop player").dependOn(&run.step);

    // mcp server for agents, only built on request: the core with its debugger hooks, no window and no sound
    const mcp = b.addExecutable(.{ .name = "tinymd-mcp", .root_module = b.createModule(.{
        .root_source_file = b.path("src/mcp/main.zig"),
        .target = target,
        .optimize = optimize,
        .single_threaded = true,
        .strip = if (optimize == .small) true else null,
        .unwind_tables = if (optimize == .small and target.result.os.tag != .windows) .none else null,
        .imports = &.{.{ .name = "md", .module = core(b, target, optimize, true) }},
    }) });
    b.step("mcp", "Build the MCP server into zig-out/bin/tinymd-mcp").dependOn(&b.addInstallArtifact(mcp, .{}).step);

    // web player
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm = b.addExecutable(.{ .name = "tinymd", .root_module = b.createModule(.{
        .root_source_file = b.path("src/web.zig"),
        .target = wasm_target,
        .optimize = .ReleaseSmall,
        .imports = &.{.{ .name = "md", .module = core(b, wasm_target, .ReleaseSmall, false) }},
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
    tool(b, "test-m68k", "Run the SingleStepTests 68000 suite", "test/m68k.zig", core(b, target, .ReleaseFast, false));
    tool(b, "test-z80", "Run the SingleStepTests Z80 suite and zexall", "test/z80.zig", core(b, target, .ReleaseFast, false));
    tool(b, "headless", "Run a ROM without a window: headless <rom> [frames] [out.ppm]", "test/headless.zig", core(b, target, .ReleaseFast, false));

    // unit tests written next to the code, the core has its debugger hooks on
    const unit = b.step("test", "Run the unit tests of the core, the desktop player and the MCP server");
    unit.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = core(b, target, optimize, true) })).step);
    unit.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = exe.root_module })).step);
    unit.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mcp.root_module })).step);

    // ym2612 lockstep test against the gate level core of Nuked-MD
    const fm = b.addTranslateC(.{ .root_source_file = b.path("refs/emu/Nuked-MD/fm.h"), .target = target, .optimize = .ReleaseFast });
    const ym = b.addExecutable(.{ .name = "test-ym", .root_module = b.createModule(.{
        .root_source_file = b.path("test/ym2612.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
        .imports = &.{ .{ .name = "md", .module = core(b, target, .ReleaseFast, false) }, .{ .name = "c", .module = fm.createModule() } },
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
    const render = m68kRom(b, "render", &.{ "font", "joy" });
    const rom_step = b.step("rom", "Build the test roms into zig-out/tinymd-test.bin and tinymd-render.bin");
    rom_step.dependOn(&b.addInstallFile(rom, "tinymd-test.bin").step);
    rom_step.dependOn(&b.addInstallFile(render, "tinymd-render.bin").step);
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

const ui_files: []const []const u8 = &.{ "ui.cpp", "controls.cpp", "cpu.cpp", "log.cpp", "memory.cpp", "play.cpp", "sound.cpp", "video.cpp" };
const imgui_files: []const []const u8 = &.{ "imgui.cpp", "imgui_draw.cpp", "imgui_tables.cpp", "imgui_widgets.cpp", "backends/imgui_impl_sdl3.cpp", "backends/imgui_impl_sdlrenderer3.cpp" };
// built for size, without the parts of imgui the interface never uses
const ui_flags: []const []const u8 = &.{
    "-Oz",                               "-Wno-c23-extensions",            "-fno-exceptions",                         "-fno-rtti",
    "-fno-threadsafe-statics",           "-ffunction-sections",            "-fdata-sections",                         "-fvisibility=hidden",
    "-DIMGUI_DEFINE_MATH_OPERATORS",     "-DIMGUI_DISABLE_DEMO_WINDOWS",   "-DIMGUI_DISABLE_DEBUG_TOOLS",             "-DIMGUI_DISABLE_DEFAULT_FONT",
    "-DIMGUI_DISABLE_OBSOLETE_FUNCTIONS", "-DIMGUI_DISABLE_FILE_FUNCTIONS", "-DIMGUI_DISABLE_DEFAULT_SHELL_FUNCTIONS",
};

// sdl parts tinymd never touches: d3d11/metal + software renderers stay, gl/vulkan/gpu stacks go
const sdl_trim: []const []const u8 = &.{
    "-DSDL_CAMERA_DISABLED=1",   "-DSDL_HAPTIC_DISABLED=1",   "-DSDL_POWER_DISABLED=1",
    "-DSDL_GPU_DISABLED=1",      "-USDL_VIDEO_RENDER_GPU",    "-USDL_VIDEO_RENDER_D3D",     "-USDL_VIDEO_RENDER_D3D12",
    "-USDL_VIDEO_RENDER_VULKAN", "-USDL_VIDEO_RENDER_OGL",    "-USDL_VIDEO_RENDER_OGL_ES2", "-USDL_VIDEO_VULKAN",
    "-USDL_VIDEO_OPENGL",        "-USDL_VIDEO_OPENGL_ES2",    "-USDL_VIDEO_OPENGL_WGL",     "-USDL_VIDEO_OPENGL_CGL",
    "-USDL_VIDEO_OPENGL_EGL",    "-USDL_GPU_D3D12",           "-USDL_GPU_VULKAN",           "-USDL_GPU_METAL",
    "-USDL_AUDIO_DRIVER_DISK",   "-USDL_AUDIO_DRIVER_DSOUND", "-USDL_VIDEO_DRIVER_DUMMY",   "-USDL_VIDEO_DRIVER_OFFSCREEN",
    "-USDL_JOYSTICK_VIRTUAL",
};

// __RESHARPER__ is sdl's only outside switch for its dynamic api, whose table keeps every sdl function linked
// lean drops yuv, rle and palette blits; the rest keeps the software renderer and its fast blits
const sdl_macros: []const []const u8 = &.{ "__RESHARPER__", "SDL_LEAN_AND_MEAN", "SDL_VIDEO_RENDER_SW", "SDL_HAVE_BLIT_A", "SDL_HAVE_BLIT_N", "SDL_HAVE_BLIT_AUTO" };

// debug adds the hooks of src/debug.zig, for the desktop player and the mcp server
fn core(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize, debug: bool) *std.Build.Module {
    const options = b.addOptions();
    options.addOption(bool, "debug", debug);
    const md = b.createModule(.{ .root_source_file = b.path("src/md.zig"), .target = target, .optimize = optimize });
    md.addOptions("options", options);
    return md;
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
