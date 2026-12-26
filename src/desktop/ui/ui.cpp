// window layout, menu bar and dialogs
#include "kit.h"
#include "backends/imgui_impl_sdl3.h"
#include "backends/imgui_impl_sdlrenderer3.h"

enum Dialog { closed, d_settings, d_controls, d_states };

SDL_Renderer *ren;
ImFont *mono;
static SDL_Window *window;
static Dialog dialog;
static bool dirty;
static const char *layout_path;

static const unsigned char sans_ttf[] = {
#embed "font/sans.ttf"
}, mono_ttf[] = {
#embed "font/mono.ttf"
};

static void theme() {
    ImGuiStyle &st = ImGui::GetStyle();
    st.FontSizeBase = 16;
    st.ScaleAllSizes(1.2f);
    st.WindowPadding = ImVec2(14, 12);
    st.ItemSpacing = ImVec2(8, 8);
    st.WindowBorderSize = st.PopupBorderSize = st.TabRounding = 0;
    st.TabBarOverlineSize = 2;
    st.WindowTitleAlign = ImVec2(.5f, .5f);
    st.WindowMenuButtonPosition = ImGuiDir_None;
    st.DockingSeparatorSize = 3;
    st.SeparatorTextPadding.x = 0;
    st.SeparatorTextBorderSize = 1;
    // windows and x11 count in real pixels, small on a dense screen
    st.FontScaleDpi = ImMax(SDL_GetWindowDisplayScale(window), 1.f);
    st.ScaleAllSizes(st.FontScaleDpi);
    static const ImGuiCol base[] = { ImGuiCol_WindowBg, ImGuiCol_PopupBg, ImGuiCol_TitleBg, ImGuiCol_TitleBgActive, ImGuiCol_TitleBgCollapsed, ImGuiCol_MenuBarBg, ImGuiCol_Tab, ImGuiCol_TabDimmed };
    static const ImGuiCol raised[] = { ImGuiCol_Button, ImGuiCol_FrameBg, ImGuiCol_CheckboxSelectedBg, ImGuiCol_TabSelected, ImGuiCol_TabDimmedSelected, ImGuiCol_Separator, ImGuiCol_ResizeGrip, ImGuiCol_TableHeaderBg };
    static const ImGuiCol hover[] = { ImGuiCol_ButtonHovered, ImGuiCol_FrameBgHovered, ImGuiCol_FrameBgActive, ImGuiCol_Header, ImGuiCol_HeaderHovered, ImGuiCol_HeaderActive, ImGuiCol_TabHovered, ImGuiCol_TabDimmedSelectedOverline };
    static const ImGuiCol accent[] = { ImGuiCol_ButtonActive, ImGuiCol_CheckMark, ImGuiCol_SliderGrab, ImGuiCol_SliderGrabActive, ImGuiCol_NavCursor, ImGuiCol_SeparatorHovered,
        ImGuiCol_SeparatorActive, ImGuiCol_ResizeGripActive, ImGuiCol_TabSelectedOverline, ImGuiCol_DragDropTarget, ImGuiCol_PlotLines, ImGuiCol_PlotHistogram };
    ImVec4 *col = st.Colors, soft = orchid;
    for (ImGuiCol i : base) col[i] = plastic;
    for (ImGuiCol i : raised) col[i] = key;
    for (ImGuiCol i : hover) col[i] = lit;
    for (ImGuiCol i : accent) col[i] = orchid;
    soft.w = .4f;
    col[ImGuiCol_TextSelectedBg] = col[ImGuiCol_DockingPreview] = col[ImGuiCol_ResizeGripHovered] = soft;
    col[ImGuiCol_ModalWindowDimBg] = ImVec4(.08f, .08f, .10f, .6f);
}

static ImFont *font(const unsigned char *ttf, int size) {
    ImFontConfig config;
    config.FontDataOwnedByAtlas = false;
    return ImGui::GetIO().Fonts->AddFontFromMemoryTTF((void *)ttf, size, 0, &config);
}

void ui_init(SDL_Window *win, SDL_Renderer *r, const char *path) {
    window = win;
    ren = r;
    layout_path = path;
    ImGui::CreateContext();
    ImGuiIO &io = ImGui::GetIO();
    io.IniFilename = io.LogFilename = nullptr;
    io.IniSavingRate = 1;
    font(sans_ttf, sizeof sans_ttf);
    mono = font(mono_ttf, sizeof mono_ttf);
    size_t size;
    if (void *ini = SDL_LoadFile(path, &size)) {
        ImGui::LoadIniSettingsFromMemory((const char *)ini, size);
        SDL_free(ini);
    }
    theme();
    ImGui_ImplSDL3_InitForSDLRenderer(win, r);
    ImGui_ImplSDLRenderer3_Init(r);
}

// true when the interface keeps the event for itself
bool ui_event(const SDL_Event *e) {
    if (controls_event(e)) return true;
    // the hidden pointer of a grabbed mouse must not press the interface, a release still ends a press
    if (SDL_GetWindowRelativeMouseMode(window) && (e->type == SDL_EVENT_MOUSE_MOTION || e->type == SDL_EVENT_MOUSE_BUTTON_DOWN || e->type == SDL_EVENT_MOUSE_WHEEL)) return true;
    ImGui_ImplSDL3_ProcessEvent(e);
    return false;
}

// a menu or a list is open, on top of the dialog if there is one
static bool dropdown() { return GImGui->OpenPopupStack.Size > (dialog != closed); }

bool ui_wants_keys() {
    // the enter that ends a text box must not press start too
    static bool typing;
    typing = ImGui::GetIO().WantTextInput || (typing && ImGui::IsKeyDown(ImGuiKey_Enter));
    return controls_waiting() || dropdown() || typing;
}

bool ui_dialog() { return dialog != closed; }
void ui_states() { dialog = d_states; }

// imgui closes its own dropdowns, so only the dialog is left to close or open
void ui_menu() {
    // esc first leaves the text box it cancels
    const bool editing = GImGui->ActiveId && GImGui->ActiveId == GImGui->InputTextState.ID;
    if (!dropdown() && !editing) dialog = dialog == closed ? d_settings : closed;
}

// sdl may call this from another thread, so the path travels as an event
static void SDLCALL chosen(void *, const char *const *files, int) {
    if (!files || !*files) return;
    SDL_Event e = {};
    e.type = open_event;
    e.user.data1 = SDL_strdup(*files);
    SDL_PushEvent(&e);
}

void ui_open() {
    static const SDL_DialogFileFilter filters[] = { { "Games", "bin;md;gen;smd;68k;sgd;zip;7z;gz" }, { "All files", "*" } };
    SDL_ShowOpenFileDialog(chosen, nullptr, window, filters, 2, *cfg.recent[0].s ? cfg.recent[0].s : nullptr, false);
}

void changed() { dirty = true; }

void flow(float width, float gap) {
    if (ImGui::GetItemRectMax().x + gap + width <= ImGui::GetCurrentWindow()->WorkRect.Max.x) ImGui::SameLine(0, gap);
}

void mono_text(const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    ImGui::PushFont(mono, 0);
    ImGui::TextV(fmt, args);
    ImGui::PopFont();
    va_end(args);
}

void label(const char *name) {
    ImGui::AlignTextToFramePadding();
    ImGui::TextUnformatted(name);
    ImGui::SameLine(em(5.6f));
}

void choice(const char *name, bool *v, const char *off, const char *on) {
    label(name);
    ImGui::PushID(name);
    const float second = ImGui::GetCursorPosX() + ImGui::GetContentRegionAvail().x / 2;
    if (ImGui::RadioButton(off, !*v)) { *v = false; changed(); }
    ImGui::SameLine(second);
    if (ImGui::RadioButton(on, *v)) { *v = true; changed(); }
    ImGui::PopID();
}

void pixels(SDL_Texture *tex, ImVec2 size, ImVec2 uv, ImVec2 from) {
    ImDrawList *dl = ImGui::GetWindowDrawList();
    dl->AddCallback(ImGui::GetPlatformIO().DrawCallback_SetSamplerNearest, nullptr);
    ImGui::Image((ImTextureID)(intptr_t)tex, size, from, uv);
    dl->AddCallback(ImGui::GetPlatformIO().DrawCallback_SetSamplerLinear, nullptr);
}

static void general() {
    ImGui::SeparatorText("Console");
    label("Region");
    ImGui::SetNextItemWidth(-FLT_MIN);
    int region = cfg.region;
    if (ImGui::Combo("##region", &region, "Auto\0Japan\0USA\0Europe\0")) { cfg.region = region; changed(); }
    ImGui::SeparatorText("Picture");
    choice("Scaling", &cfg.fit, "Integer", "Fit 4:3");
    if (ImGui::Checkbox("Borders", &cfg.borders)) changed();
    if (ImGui::Checkbox("Fullscreen", &cfg.fullscreen)) changed();
}

static void settings() {
    static const struct { const char *name; void (*body)(); } tabs[] = { { "General", general }, { "Sound", sound_settings }, { "Play", play_settings } };
    if (!ImGui::BeginTabBar("tabs")) return;
    for (const auto &t : tabs) if (ImGui::BeginTabItem(t.name)) {
        t.body();
        ImGui::EndTabItem();
    }
    ImGui::EndTabBar();
}

enum Place { side, side_low, low };
static const struct { const char *name; void (*body)(); Place place; const char *group; } panels[PANELS] = {
    { "68000", cpu_68000, side, "Processors" }, { "Z80", cpu_z80, side }, { "Breakpoints", cpu_breaks, side_low }, { "Calls", cpu_calls, side_low }, { "Trace", cpu_trace, low }, { "Profiler", cpu_profiler, low },
    { "Memory", memory_editor, low, "Memory" }, { "Search", memory_search, side_low }, { "Watches", memory_watch, side_low },
    { "VRAM", video_tiles, low, "Video" }, { "Palettes", video_palettes, side_low }, { "Planes", video_planes, low }, { "Sprites", video_sprites, side_low }, { "VDP", video_registers, side }, { "Lines", video_lines, low },
    { "FM", sound_fm, side, "Sound" }, { "PSG", sound_psg, side_low }, { "Oscilloscope", sound_scope, low },
    { "Messages", log_messages, low, "Homebrew" }, { "Symbols", log_symbols, side },
};

static void toggle(int i) {
    cfg.panels ^= 1u << i;
    changed();
}

// a panel opened for the first time has no window yet, so it takes the focus when drawn
static int focus = -1;

void open_panel(int i) {
    if (!(cfg.panels >> i & 1)) toggle(i);
    focus = i;
}

static void recent() {
    if (!ImGui::BeginMenu("Open recent", *cfg.recent[0].s)) return;
    for (const Text &t : cfg.recent) if (*t.s) {
        const char *name = t.s;
        for (const char *p = t.s; *p; p++) if (*p == '/' || *p == '\\') name = p + 1;
        ImGui::PushID(&t);
        if (ImGui::MenuItem(name)) app_load(t.s);
        ImGui::PopID();
    }
    ImGui::EndMenu();
}

// the keys that change the speed are shown next to what they lead to
static void speeds() {
    if (!ImGui::BeginMenu("Speed")) return;
    int now = 0;
    while (play_speeds[now] != play_speed) now++;
    for (int i = 0; i < SPEEDS; i++) {
        char name[8];
        SDL_snprintf(name, sizeof name, "%d%%", play_speeds[i]);
        if (ImGui::MenuItem(name, i == now - 1 ? "-" : i == now + 1 ? "=" : nullptr, i == now)) play_speed = play_speeds[i];
    }
    ImGui::EndMenu();
}

static void menubar() {
    if (!ImGui::BeginMainMenuBar()) return;
    if (ImGui::BeginMenu("Game")) {
        if (ImGui::MenuItem("Open", "Ctrl+O")) ui_open();
        recent();
        ImGui::Separator();
        ImGui::BeginDisabled(!shell.rom);
        ImGui::MenuItem("Pause", "P", &shell.paused);
        if (ImGui::MenuItem("Previous frame", ",")) play_back();
        if (ImGui::MenuItem("Next frame", ".")) play_step();
        speeds();
        ImGui::Separator();
        if (ImGui::MenuItem("Save state", "F5")) state_save();
        if (ImGui::MenuItem("Load state", "F8")) state_load();
        if (ImGui::MenuItem(state_can_restore == 2 ? "Undo delete" : "Undo save", "Shift+F5", false, state_can_restore)) state_restore();
        if (ImGui::MenuItem("Undo load", "Shift+F8", false, state_can_unload)) state_unload();
        if (ImGui::MenuItem("Save states")) ui_states();
        ImGui::Separator();
        if (ImGui::MenuItem("Reset")) app_reset();
        ImGui::EndDisabled();
        ImGui::Separator();
        if (ImGui::MenuItem("Quit")) app_quit();
        ImGui::EndMenu();
    }
    if (ImGui::MenuItem("Settings")) dialog = d_settings;
    if (ImGui::MenuItem("Controls")) dialog = d_controls;
    if (ImGui::BeginMenu("Debug")) {
        for (int i = 0; i < PANELS; i++) {
            if (panels[i].group) ImGui::SeparatorText(panels[i].group);
            if (ImGui::MenuItem(panels[i].name, nullptr, cfg.panels >> i & 1)) toggle(i);
        }
        ImGui::EndMenu();
    }
    const bool paused = cpu_paused() && shell.rom;
    if (paused || play_speed != 100) {
        ImGui::SameLine(ImGui::GetWindowWidth() - em(4.8f));
        ImGui::TextColored(orchid, paused ? "Paused" : "%d%%", play_speed);
    }
    ImGui::EndMainMenuBar();
}

// the central node takes what the debug panels leave, so only the game shrinks with the window
static void dock() {
    const ImGuiID root = ImGui::GetID("dock");
    if (!ImGui::DockBuilderGetNode(root)) {
        const ImVec2 size = ImGui::GetMainViewport()->WorkSize;
        ImGuiID mid = root, node[3];
        ImGui::DockBuilderAddNode(root, ImGuiDockNodeFlags_DockSpace);
        ImGui::DockBuilderSetNodeSize(root, size);
        // narrow enough to leave the default window a 2x picture
        ImGui::DockBuilderSplitNode(mid, ImGuiDir_Right, em(19.6f) / size.x, &node[side], &mid);
        ImGui::DockBuilderSplitNode(mid, ImGuiDir_Down, em(23) / size.y, &node[low], &mid);
        ImGui::DockBuilderSplitNode(node[side], ImGuiDir_Down, .5f, &node[side_low], &node[side]);
        ImGui::DockBuilderDockWindow("Game", mid);
        for (const auto &p : panels) ImGui::DockBuilderDockWindow(p.name, node[p.place]);
        ImGui::DockBuilderFinish(root);
    }
    ImGui::DockSpaceOverViewport(root);
}

static void game() {
    ImGuiWindowClass bare;
    bare.DockNodeFlagsOverrideSet = ImGuiDockNodeFlags_NoTabBar | ImGuiDockNodeFlags_NoDockingOverMe | ImGuiDockNodeFlags_NoUndocking;
    ImGui::SetNextWindowClass(&bare);
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2());
    ImGui::PushStyleColor(ImGuiCol_WindowBg, IM_COL32_BLACK);
    ImGui::Begin("Game", nullptr, ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoNav | ImGuiWindowFlags_NoScrollWithMouse | ImGuiWindowFlags_NoFocusOnAppearing);
    ImGui::PopStyleColor();
    ImGui::PopStyleVar();
    const ImVec2 p = ImGui::GetCursorScreenPos(), room = ImGui::GetContentRegionAvail();
    ImDrawList *dl = ImGui::GetWindowDrawList();
    if (shell.rom) {
        ImVec2 size(ImMin(room.x, room.y * 4 / 3), ImMin(room.y, room.x * 3 / 4));
        // a room smaller than the picture can't hold a whole scale
        const float k = ImFloor(ImMin(room.x / shell.w, room.y / shell.lines));
        if (!cfg.fit && k >= 1) size = ImVec2(shell.w * k, shell.lines * k);
        const ImVec2 at = ImFloor(p + (room - size) * .5f);
        ImGui::SetCursorScreenPos(at);
        pixels(shell.tex, size, ImVec2(shell.w / 512, shell.h / 1024));
        shell.picture = { at.x, at.y, size.x, size.y };
        controls_overlay();
    } else {
        const char *text = "Drop a game here";
        ImGui::PushFont(nullptr, 24);
        dl->AddText(ImFloor(p + (room - ImGui::CalcTextSize(text)) * .5f), IM_COL32_WHITE, text);
        ImGui::PopFont();
    }
    if (SDL_GetTicks() < shell.notice_end) {
        const ImVec2 at = p + ImVec2(em(.8f), room.y - em(2.2f)), pad(em(.5f), em(.25f));
        dl->AddRectFilled(at - pad, at + ImGui::CalcTextSize(shell.notice) + pad, ImGui::GetColorU32(plastic));
        dl->AddText(at, IM_COL32_WHITE, shell.notice);
    }
    ImGui::End();
}

static void show_dialog() {
    static const struct { const char *name; float width; void (*body)(); } list[] = { {}, { "Settings", 24, settings }, { "Controls", 36, controls }, { "Save states", 40, states } };
    static Dialog shown;
    if (shown != dialog) {
        // imgui already closed it when the cross was clicked
        if (shown != closed && GImGui->OpenPopupStack.Size) ImGui::ClosePopupToLevel(0, true);
        if (dialog != closed) ImGui::OpenPopup(list[dialog].name);
        controls_stop();
        shown = dialog;
    }
    if (dialog == closed) return;
    const ImGuiViewport *v = ImGui::GetMainViewport();
    const ImVec2 room = v->Size - ImVec2(em(1), em(1));
    ImGui::SetNextWindowPos(v->GetCenter(), ImGuiCond_Always, ImVec2(.5f, .5f));
    ImGui::SetNextWindowSizeConstraints(ImVec2(), room);
    ImGui::SetNextWindowSize(ImVec2(ImMin(em(list[dialog].width), room.x), 0));
    bool open = true;
    if (ImGui::BeginPopupModal(list[dialog].name, &open, ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoResize | ImGuiWindowFlags_NoSavedSettings)) {
        list[dialog].body();
        // a click outside closes it too
        if (ImGui::IsMouseClicked(ImGuiMouseButton_Left) && !GImGui->HoveredWindow) open = false;
        ImGui::EndPopup();
    }
    if (!open) dialog = closed;
}

void ui_frame() {
    // arrows and gamepads belong to the game until a menu or a dialog opens
    ImGuiIO &io = ImGui::GetIO();
    io.ConfigFlags = ImGuiConfigFlags_DockingEnable | ((dialog != closed || dropdown()) && !controls_waiting() ? ImGuiConfigFlags_NavEnableKeyboard | ImGuiConfigFlags_NavEnableGamepad : 0);
    // tab is the fast forward key: it only moves between fields in a dialog
    GImGui->ConfigNavEnableTabbing = dialog != closed;
    ImGui_ImplSDLRenderer3_NewFrame();
    ImGui_ImplSDL3_NewFrame();
    ImGui::NewFrame();
    menubar();
    dock();
    game();
    for (int i = 0; i < PANELS; i++) if (cfg.panels >> i & 1) {
        bool open = true;
        ImGui::SetNextWindowSize(ImVec2(em(20), em(24)), ImGuiCond_FirstUseEver);
        if (focus == i) {
            ImGui::SetNextWindowFocus();
            focus = -1;
        }
        if (ImGui::Begin(panels[i].name, &open, ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoFocusOnAppearing)) panels[i].body();
        ImGui::End();
        if (!open) toggle(i);
    }
    show_dialog();
    ImGui::Render();
    ImGui_ImplSDLRenderer3_RenderDrawData(ImGui::GetDrawData(), ren);
    if (io.WantSaveIniSettings) {
        size_t size;
        const char *ini = ImGui::SaveIniSettingsToMemory(&size);
        SDL_SaveFile(layout_path, ini, size);
        io.WantSaveIniSettings = false;
    }
    if (dirty) app_changed();
    dirty = false;
}
