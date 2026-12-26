#pragma once

enum { MEM_RAM, MEM_ROM, MEM_SAVE, MEM_Z80, MEM_VRAM, MEM_CRAM, MEM_VSRAM, MEM_BUS, MEMS };
enum { BY_NONE, BY_M68K, BY_Z80, BY_DMA, BY_FILL, BY_COPY };
enum { AS_UNSIGNED, AS_SIGNED, AS_HEX, AS_BINARY };
enum { WATCHES = 64 };

typedef struct {
    bool origin; // remember who wrote each byte
} Memory;

typedef struct {
    Uint32 base, size;
    int space; // for breakpoints, -1 when they can't reach it
} Area;

typedef struct {
    Uint32 pc, src;
    int by;
} Origin;

typedef struct {
    Uint32 addr, last;
    int mem;
} Hit;

typedef struct {
    char name[32], where[64];
    Uint8 mem, size, format;
    bool frozen;
    Uint32 value; // written back each frame while frozen
} Watch;

// zig side
extern Watch watches[WATCHES];
extern int watch_count;
Area mem_area(int mem);
int mem_peek(int mem, Uint32 addr);
bool mem_load(int mem, Uint32 addr, Uint8 size, Uint32 *out);
bool mem_edit(int mem, Uint32 addr, Uint8 v, bool again);
bool mem_undo(int *mem, Uint32 *addr);
Uint32 mem_place(int space, Uint32 addr, int *mem);
Origin mem_origin(int mem, Uint32 addr);
bool mem_number(const char *text, Uint32 *out);
bool mem_address(int mem, const char *text, Uint32 *out);
void mem_print(char *out, size_t len, Uint32 v, Uint8 size, Uint8 format);
int mem_find(int mem, const char *what, bool text, Uint32 *out, int max);
void search_start(void);
void search_filter(Uint8 want, const Uint32 *value, Uint8 size, bool is_signed);
bool search_undoable(void);
void search_undo(void);
int search_count(void);
int search_list(int skip, Hit *out, int max, Uint8 size);
bool watch_add(int mem, Uint32 addr, Uint8 size);
void watch_remove(int i);
bool watch_place(const Watch *w, Uint32 *out);
bool watch_load(const Watch *w, Uint32 *out);
void watch_store(Watch *w, Uint32 v);
