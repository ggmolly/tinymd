#pragma once

typedef struct {
    const Uint32 *colors; // rgba, 64 normal then 64 shadow then 64 highlight
    const Uint16 *cram;
    const Uint8 *vram;
} Video;

// zig side
Video video_state(void);
