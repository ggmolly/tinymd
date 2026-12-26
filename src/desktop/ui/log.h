#pragma once

enum { LOG_KINDS = 12 }; // text, then the order of Alert in src/debug.zig

typedef struct {
    Uint16 hidden; // kinds left out of the list, one bit each
    Uint16 port;
    bool pause, unset, reload, gdb;
} Log;

typedef struct {
    const char *text, *name; // name of the function, null when it is unknown
    Uint32 frame, count, pc, offset;
    bool z80;
} LogLine;

typedef struct {
    const char *name;
    Uint32 addr;
} Symbol;

// zig side
Uint32 log_count(void); // the lines that are not hidden, call it before log_line
LogLine log_line(Uint32 i); // its strings last until the next call
Uint32 log_total(void); // grows with each message, 0 after a clear
void log_clear(void);
void log_copy(void);
void log_unset(void); // the unset ram option changed
const char *symbols_file(void);
void symbols_load(const char *path);
Uint32 symbols_find(const char *text); // how many names hold this text
Symbol symbols_at(Uint32 i);
bool gdb_connected(void);
