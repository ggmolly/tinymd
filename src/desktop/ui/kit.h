// what the c++ files of the interface share
#pragma once
#include "ui.h"
#include "imgui.h"
#include "imgui_internal.h"

extern SDL_Renderer *ren;
extern ImFont *mono;

inline const ImVec4 plastic(.13f, .14f, .17f, 1), key(.23f, .25f, .30f, 1), lit(.31f, .34f, .41f, 1), dim(.60f, .63f, .70f, 1);
inline const ImVec4 orchid(.79f, .35f, .87f, 1);

// a size relative to the text
inline float em(float n) { return n * ImGui::GetFontSize(); }
// the settings changed: they are applied and saved after the frame
void changed();
// a name in the left column, the next item goes in the right one
void label(const char *name);
// a labelled switch between two words
void choice(const char *name, bool *v, const char *off, const char *on);
// keeps the next item on the line while its width fits
void flow(float width, float gap = ImGui::GetStyle().ItemSpacing.x);
// text in the code font
void mono_text(const char *fmt, ...) IM_FMTARGS(1);
// a texture drawn with hard pixel edges
void pixels(SDL_Texture *tex, ImVec2 size, ImVec2 uv = ImVec2(1, 1), ImVec2 from = ImVec2());

void open_panel(int panel);
// opens the disassembly or the memory editor on an address
void show_code(int space, Uint32 addr);
void show_memory(int space, Uint32 addr);

// true when the controls keep the event for themselves
bool controls_event(const SDL_Event *e);
// true while the controls dialog waits for a key or the game has the keyboard
bool controls_waiting();
void controls_stop();
// draws the pads over the picture, and gives the mouse to a game that uses it
void controls_overlay();

// bodies of the dialogs
void controls(), play_settings(), sound_settings(), states();
// bodies of the debug panels
void cpu_68000(), cpu_z80(), cpu_breaks(), cpu_calls(), cpu_trace(), cpu_profiler();
void memory_editor(), memory_search(), memory_watch();
void video_tiles(), video_palettes(), video_planes(), video_sprites(), video_registers(), video_lines();
void sound_fm(), sound_psg(), sound_scope();
void log_messages(), log_symbols();
