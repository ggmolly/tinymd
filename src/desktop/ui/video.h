#pragma once

// pixels to put in a texture, good until the next image is drawn
typedef struct { const Uint32 *px; int w, h; } Image;

typedef struct {
    const Uint32 *colors; // rgba, 64 normal then 64 shadow then 64 highlight
    const Uint8 *levels; // brightness of the 8 steps of a component
    const Uint16 *cram, *vsram;
    const Uint8 *vram;
    Uint8 *regs, *hide; // layers left out of the picture: 1 plane a, 2 plane b, 4 window, 8 sprites
    bool wide, tall; // h40, tiles of 8x16
    int x, y, w, h; // the picture without its borders in shell.tex
} Video;

typedef struct {
    Uint16 status, hv, line;
    Uint8 slot, code, hint_in;
    bool vint, hint, xint, dma;
    Uint32 addr;
    int fifo;
    struct { Uint32 addr; Uint16 value; } word[4];
} Beam;

enum { LAYER_A, LAYER_B, LAYER_WINDOW };
typedef struct { int cols, rows, tile_h; } Plane;
typedef struct { Uint16 addr, word; } Cell;
typedef struct { int layer[3], sprites; } Uses;

typedef struct {
    Uint8 index, link, w, h; // size in cells
    Uint16 word; // priority, palette, flips and tile, as in a plane
    Sint16 x, y; // on the screen
} Sprite;
typedef struct { Uint16 sprites, pixels; } SpriteLine;
typedef struct {
    int n, lines, max_sprites, max_pixels;
    Sprite list[80];
    SpriteLine line[480];
} Sprites;

// same order as Event in src/debug.zig, EVENT_OFF is for the lines without display
enum {
    EVENT_REG, EVENT_VRAM, EVENT_CRAM, EVENT_VSRAM, EVENT_DMA, EVENT_FILL, EVENT_COPY, EVENT_DMA_END, EVENT_READ, EVENT_STATUS,
    EVENT_HV, EVENT_HINT, EVENT_VINT, EVENT_IACK, EVENT_YM, EVENT_PSG, EVENT_BUSREQ, EVENT_Z80_RESET, EVENT_OFF, EVENTS,
};
// same layouts as src/debug/events.zig, lines count from the start of the vertical blank
typedef struct { Uint8 kind, by; bool wide; Uint8 slot; Uint16 line, value; Uint32 addr, pc; } Record;
typedef struct { Record start; Uint32 src, len; Uint8 target; Uint32 time, best; } Dma;
typedef struct { Uint16 used, room, bytes; bool off; } LineLoad;
typedef struct {
    int lines, active, n, dmas;
    int beam; // of a paused game, -1 while it runs
    int left, right; // the picture inside a line, all in mclk
    const LineLoad *load;
} Events;

// zig side
Video video_state(void);
Beam video_beam(void);
void video_color(int i, Uint16 value);
Image tiles_draw(int cols, int palette, bool tall);
Uses tile_uses(int tile);
Plane plane_state(int layer);
Cell plane_cell(int layer, int col, int row);
Image plane_draw(int layer, bool priority);
const Sprites *sprites_read(void);
Image sprites_draw(void); // 10 columns of 32x64
// asks for the events of the next frames, and picks the frame the other functions read
Events events_read(void);
Image events_draw(const Uint32 *colors, Uint32 kinds, int w, int bars);
const Record *events_find(Uint32 kinds, int line, int at, int rows, int reach); // at most `rows` lines and `reach` mclk away
const Dma *events_dma(int i);
