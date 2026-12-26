#pragma once

typedef struct {
    Uint8 slot;
} Play;

// zig side
void state_save(void);
void state_load(void);
