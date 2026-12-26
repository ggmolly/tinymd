#pragma once

typedef struct {
    Uint8 ports[2]; // what is plugged in, in the order of Device in src/port.zig
    Uint8 keys[12]; // scancodes in the bit order of Buttons
} Controls;

// zig side
Uint16 controls_held(void);
