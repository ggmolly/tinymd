// shared by the zig player and the c++ interface, each part has its own header
#pragma once
#include <SDL3/SDL.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct { char s[512]; } Text; // a string of the settings file

#include "controls.h"
#include "cpu.h"
#include "log.h"
#include "memory.h"
#include "play.h"
#include "sound.h"
#include "video.h"

enum { RECENT = 10 };

// saved in settings.txt, one line per field
typedef struct {
    Uint8 region, volume;
    bool borders, fit, fullscreen;
    Uint32 panels; // open debug panels, one bit each
    Controls controls;
    Memory memory;
    Log log;
    Play play;
    Sound sound;
    Text recent[RECENT];
} Settings;

typedef struct {
    bool rom, paused;
    SDL_Texture *tex;
    float w, h, lines; // picture size in texels, and its height on screen
    SDL_FRect picture; // where it is in the window
    bool aimed; // the pointer is on the game and not on something above it
    char notice[128]; // short message over the picture
    Uint64 notice_end; // in SDL_GetTicks time
} Shell;

enum {
    PANEL_68000, PANEL_Z80, PANEL_BREAKS, PANEL_CALLS, PANEL_TRACE, PANEL_PROFILER,
    PANEL_MEMORY, PANEL_SEARCH, PANEL_WATCH,
    PANEL_TILES, PANEL_PALETTES, PANEL_PLANES, PANEL_SPRITES, PANEL_VDP, PANEL_LINES,
    PANEL_FM, PANEL_PSG, PANEL_SCOPE,
    PANEL_LOG, PANEL_SYMBOLS,
    PANELS,
};

// zig side
extern Settings cfg;
extern Shell shell;
extern Uint32 open_event; // user event carrying the path chosen in the open dialog
void app_changed(void);
void app_load(const char *path);
void app_reset(void);
void app_quit(void);

// c++ side
void ui_init(SDL_Window *win, SDL_Renderer *ren, const char *layout);
bool ui_event(const SDL_Event *e);
void ui_frame(void);
bool ui_dialog(void);
bool ui_wants_keys(void);
void ui_states(void); // opens the save states
void ui_menu(void);
void ui_open(void);

#ifdef __cplusplus
}
#endif
