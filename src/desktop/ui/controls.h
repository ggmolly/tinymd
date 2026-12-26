#pragma once

enum { BUTTONS = 12, MACROS = 4, PLAYERS = 8 };
enum { PAD_AXIS = 0x80 };
// in the order of Device in src/port.zig
enum { DEV_NONE, DEV_PAD3, DEV_PAD6, DEV_TEAM, DEV_FOUR_WAY, DEV_MOUSE, DEV_MENACER, DEV_JUSTIFIER, DEV_ACTIVATOR, DEV_XE1AP, DEV_KEYBOARD, DEV_PIANO, DEV_XBAND, DEVICES };

typedef struct {
    bool keyboard;
    Uint8 gamepad; // 0 none, 1 the first one connected
    bool three; // a 3-button pad sits in the multitap
    Uint8 keys[BUTTONS + MACROS]; // scancodes in the bit order of Buttons, then the ones that start a macro
    Uint8 buttons[BUTTONS + MACROS]; // 0 none, 1 + SDL_GamepadButton, or PAD_AXIS + 2 * axis, one more for its negative side
    Uint16 turbo; // one bit per button
    Text macros[MACROS]; // steps like "4DR 3A": frames, then the buttons held
} Player;

typedef struct {
    Uint8 ports[2]; // DEV_*
    Uint8 turbo; // frames a turbo button stays down, then up
    Uint8 grab; // scancode that gives the mouse and the keyboard to the game, or takes them back
    bool show; // the pads are drawn over the game
    Player players[PLAYERS];
} Controls;

// a place for a player: slot is port * 4 + its socket in the port
typedef struct { Uint8 device, slot; } Seat;

// zig side
extern const Uint8 ring_keys[16];
Seat controls_seat(int player); // DEV_NONE after the last player
Uint16 controls_held(int player); // now, a macro key is one of the bits after the buttons
Uint16 controls_sent(int player); // in the last frame of the game
Uint16 controls_ring(int player);
SDL_Gamepad *controls_gamepad(int n);
void controls_bind(Uint8 *list, int i, Uint8 code);
void controls_reset(int player);
void controls_record(int player, int macro); // a negative player ends it
void controls_grab(bool on);
bool controls_grabbed(void);
bool controls_typing(void); // the keyboard belongs to the game
bool controls_aim(SDL_FPoint *at); // where the gun without a pointer aims in the window
