#pragma once

enum { SPACE_M68K, SPACE_Z80, SPACE_VRAM, SPACE_CRAM, SPACE_VSRAM, SPACE_VDP_REG };
enum { BREAK_EXEC = 1, BREAK_READ = 2, BREAK_WRITE = 4 };
enum { GO_INTO, GO_OVER, GO_OUT, GO_TO, GO_VINT, GO_HINT, GO_LINE };

// `cpu` is SPACE_M68K or SPACE_Z80 everywhere below

typedef struct {
    Uint32 addr, target;
    Uint8 len, mark; // mark: 0 no breakpoint, 1 on, 2 off
    bool jumps; // target is known
    char name[64], text[96]; // name of the address if it has one
} CodeLine;

// the same as Break in src/debug/breaks.zig
typedef struct {
    Uint32 lo, hi, hits;
    Uint8 space, kind;
    bool on, stops;
    char cond[64];
} Break;

typedef struct { Uint32 addr; char name[64], what[32]; } Call;
typedef struct { Uint32 addr; Uint32 repeats; char text[96], changes[128]; } TraceRow; // repeats: 0, or how many more times the lines above ran
typedef struct { Uint32 addr; char name[64]; double calls, own, total; } FuncRow; // cycles of one frame
enum { SORT_NAME, SORT_CALLS, SORT_OWN, SORT_TOTAL };

typedef struct { Uint32 addr; bool set; } Cursor;

// zig side
extern Cursor cpu_cursor[2]; // the line picked in each disassembly
extern int cpu_active; // the one the keys step

bool cpu_paused(void); // or in the middle of a short step
void cpu_go(int cpu, int how, Uint32 addr);
const char *cpu_state(int cpu); // why it waits, or empty
Uint32 cpu_reg(int cpu, int i); // in the order of the tables of cpu.cpp
void cpu_set_reg(int cpu, int i, Uint32 v);
Uint32 cpu_pc(int cpu);

void code_lines(int cpu, Uint32 addr, CodeLine *out, int n);
Uint32 code_back(int cpu, Uint32 addr, int n); // address n lines earlier
bool cpu_eval(const char *text, Uint32 *out);

bool break_add(int space, int kind, Uint32 lo, Uint32 hi);
void break_toggle(int cpu, Uint32 addr);
void break_remove(int i);
void break_changed(void);
Break *break_list(int *n);
int break_hit(void); // the one that stopped the console, or -1

int call_rows(int cpu);
void call_row(int cpu, int i, Call *out);
int trace_rows(int cpu);
void trace_row(int cpu, int i, TraceRow *out);
void trace_save(int cpu);
int func_rows(bool average, int sort, bool down);
void func_row(int i, FuncRow *out);
double func_frame(void); // cycles of a frame
void func_restart(void);
