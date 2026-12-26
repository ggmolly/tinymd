#pragma once

enum { SPACE_M68K, SPACE_Z80, SPACE_VRAM, SPACE_CRAM, SPACE_VSRAM, SPACE_VDP_REG };
enum { BREAK_EXEC = 1, BREAK_READ = 2, BREAK_WRITE = 4 };

typedef struct {
    const Uint32 *d, *a;
    Uint32 pc;
    Uint16 sr;
} Regs;

// zig side
Regs cpu_regs(void);
bool break_add(int space, int kind, Uint32 lo, Uint32 hi);
