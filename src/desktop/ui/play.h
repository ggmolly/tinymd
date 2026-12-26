#pragma once

enum { SLOTS = 10, SPEEDS = 9 };

typedef struct {
    Uint8 slot; // the current save state
    bool resume_game; // each game goes on where it was left
    Uint8 ahead; // frames of run-ahead
    Uint16 rewind; // megabytes
    Text address, user, password; // folder of the online saves
} Play;

typedef enum { STATE_EMPTY, STATE_READY, STATE_FOREIGN } StateKind; // foreign: from another version of tinymd

typedef struct {
    StateKind kind;
    char date[17]; // 2026-12-31 23:59
    float w, h; // of its picture in state_pictures
} State;

// zig side
extern Uint16 play_speed; // in percent
extern const Uint16 play_speeds[SPEEDS];
void play_step(void);
void play_back(void);
int rewind_seconds(void); // how far back the game can go

extern State state_list[SLOTS]; // filled by state_scan
extern SDL_Texture *state_pictures; // 5 by 2 pictures of 320x240
extern bool state_can_unload; // the last load can be undone
extern Uint8 state_can_restore; // 1 the last overwrite can be undone, 2 the last deletion
void state_scan(void);
void state_save(void);
void state_load(void);
void state_delete(void);
void state_unload(void);
void state_restore(void);

extern char sync_status[256];
void sync_try(void); // the address, user or password changed
