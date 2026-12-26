// controls dialog and the pads drawn over the game
#include "kit.h"

enum { up, down, left, right, b, c, a, start, z, y, x, mode, grab = BUTTONS + MACROS };
static int player, binding = -1;
static Uint8 pushed; // pad button waiting for its release, imgui would click with it otherwise

static Player &me() { return cfg.controls.players[player]; }

static void bind(Uint8 *list, Uint8 code) {
    controls_bind(list, binding, code);
    changed();
    controls_stop();
}

bool controls_event(const SDL_Event *e) {
    if (binding < 0) return e->type == SDL_EVENT_KEY_DOWN && e->key.scancode != cfg.controls.grab && controls_typing();
    switch (e->type) {
    case SDL_EVENT_KEY_DOWN: {
        const SDL_Scancode k = e->key.scancode;
        if (k == SDL_SCANCODE_ESCAPE || k > 255) controls_stop();
        else if (binding != grab) bind(me().keys, k);
        else {
            cfg.controls.grab = k;
            changed();
            controls_stop();
        }
        return true;
    }
    case SDL_EVENT_GAMEPAD_BUTTON_DOWN:
        pushed = 1 + e->gbutton.button;
        return true;
    case SDL_EVENT_GAMEPAD_BUTTON_UP:
        if (pushed == 1 + e->gbutton.button && binding != grab) bind(me().buttons, pushed);
        return true;
    case SDL_EVENT_GAMEPAD_AXIS_MOTION: {
        const Uint8 code = PAD_AXIS | e->gaxis.axis << 1 | (e->gaxis.value < 0);
        const int far = SDL_abs(e->gaxis.value);
        if (!pushed && far > 20000) pushed = code;
        if ((pushed | 1) == (code | 1) && far < 8000 && binding != grab) bind(me().buttons, pushed);
        return true;
    }
    }
    return false;
}

bool controls_waiting() { return binding >= 0 || controls_typing(); }

void controls_stop() {
    binding = -1;
    pushed = 0;
}

struct Spot { float x, y, w, h; const char *name, *text; };
static const Spot spots[BUTTONS] = {
    { 66, 46, 20, 18, "Up", "" }, { 66, 82, 20, 18, "Down", "" }, { 48, 64, 18, 20, "Left", "" }, { 84, 64, 18, 20, "Right", "" },
    { 222, 76, 25, 25, "B", "B" }, { 250, 64, 25, 25, "C", "C" }, { 194, 86, 25, 25, "A", "A" }, { 143, 44, 34, 13, "Start", "Start" },
    { 239, 34, 18, 18, "Z", "Z" }, { 213, 45, 18, 18, "Y", "Y" }, { 187, 56, 18, 18, "X", "X" }, { 143, 70, 34, 13, "Mode", "Mode" },
};

static bool is_pad(int device) { return (device >= DEV_PAD3 && device <= DEV_FOUR_WAY) || device == DEV_XE1AP; }
static bool is_gun(int device) { return device == DEV_MENACER || device == DEV_JUSTIFIER; }
static bool is_typed(int device) { return device == DEV_KEYBOARD || device == DEV_XBAND || device == DEV_PIANO; }

static bool six(int device, const Player &p) { return device != DEV_PAD3 && !((device == DEV_TEAM || device == DEV_FOUR_WAY) && p.three); }

// what a button is called on the device, null when it has none
static const char *name(int device, int i) {
    static const char *const xe1ap[] = { "E2", "E1", "D", "Select" };
    if (device == DEV_MOUSE) return i == start ? "Start" : nullptr;
    if (is_gun(device)) {
        if (i == z) return "Trigger";
        if (i == x) return "Reload";
        const bool aims = i < 4 && controls_seat(player).slot & 3; // the first gun has the mouse
        return aims || i == start || (device == DEV_MENACER && (i == a || i == b)) ? spots[i].name : nullptr;
    }
    if (device == DEV_XE1AP && i >= z) return xe1ap[i - z];
    return i < z || six(device, me()) ? spots[i].name : nullptr;
}

static void draw_pad(ImDrawList *dl, ImVec2 o, float s, int device, bool all, Uint16 on, int hot) {
    auto at = [&](float px, float py) { return ImVec2(o.x + px * s, o.y + py * s); };
    dl->PathArcTo(at(66, 64), 58 * s, IM_PI * .35f, IM_PI * 1.5f);
    dl->PathArcTo(at(234, 64), 58 * s, -IM_PI * .5f, IM_PI * .65f);
    dl->PathBezierCubicCurveTo(at(176.5f, 99.8f), at(123.5f, 99.8f), at(92.3f, 115.7f));
    dl->PathFillConcave(IM_COL32(20, 21, 26, 255));
    dl->AddCircleFilled(at(66, 64), 38 * s, ImGui::GetColorU32(plastic));
    dl->AddRectFilled(at(57, 55), at(75, 73), ImGui::GetColorU32(key));
    for (int i = 0; i < (all ? BUTTONS : z); i++) {
        const Spot &p = spots[i];
        const char *text = device == DEV_XE1AP && i >= z ? name(device, i) : p.text;
        dl->AddRectFilled(at(p.x - p.w / 2, p.y - p.h / 2), at(p.x + p.w / 2, p.y + p.h / 2), ImGui::GetColorU32(on >> i & 1 ? orchid : hot == i ? lit : key), i < 4 ? 3 * s : p.h * s / 2);
        const float size = (p.h < 14 ? 10 : p.h < 20 ? 12 : 16) * s;
        if (size < 8) continue;
        const ImVec2 t = ImGui::GetFont()->CalcTextSizeA(size, FLT_MAX, 0, text);
        dl->AddText(nullptr, size, at(p.x, p.y) - t * .5f, IM_COL32_WHITE, text);
    }
}

static int hot = -1;

static void pad(int device) {
    const float room = ImGui::GetContentRegionAvail().x, s = ImMin(room, em(23)) / 300;
    const ImVec2 at = ImGui::GetCursorScreenPos(), o = at + ImVec2((room - 300 * s) / 2, 0);
    const bool all = six(device, me());
    draw_pad(ImGui::GetWindowDrawList(), o, s, device, all, controls_held(player) | (binding >= 0 ? 1 << binding : 0), hot);
    hot = -1;
    for (int i = 0; i < (all ? BUTTONS : z); i++) {
        const Spot &p = spots[i];
        ImGui::SetCursorScreenPos(o + ImVec2(p.x - p.w / 2, p.y - p.h / 2) * s);
        ImGui::PushID(i);
        if (ImGui::InvisibleButton("##spot", ImVec2(p.w, p.h) * s)) binding = i;
        ImGui::PopID();
        if (ImGui::IsItemHovered()) hot = i;
    }
    ImGui::SetCursorScreenPos(at);
    ImGui::Dummy(ImVec2(room, 126 * s));
}

static const char *key_name(Uint8 code) { return code ? SDL_GetKeyName(SDL_GetKeyFromScancode((SDL_Scancode)code, 0, false)) : "-"; }

// the activator seen from above: the low beams inside, the high ones outside
static void ring() {
    const float room = ImGui::GetContentRegionAvail().x, r = em(6);
    const ImVec2 at = ImGui::GetCursorScreenPos(), o = at + ImVec2(room / 2, r);
    const Uint16 on = controls_ring(player);
    ImDrawList *dl = ImGui::GetWindowDrawList();
    for (int i = 0; i < 16; i++) {
        const float mid = IM_PI * ((i & 7) * .25f - .5f), far = r * (i < 8 ? .52f : .85f);
        dl->PathArcTo(o, far, mid - .36f, mid + .36f);
        dl->PathStroke(ImGui::GetColorU32(on >> i & 1 ? orchid : key), r * .28f);
        const char *text = key_name(ring_keys[i]);
        dl->AddText(o + ImVec2(ImCos(mid), ImSin(mid)) * far - ImGui::CalcTextSize(text) * .5f, IM_COL32_WHITE, text);
    }
    ImGui::Dummy(ImVec2(room, 2 * r));
}

static const char *button_name(Uint8 code) {
    static const char *const labels[] = { "", "A", "B", "X", "Y", "Cross", "Circle", "Square", "Triangle" };
    static const char *const names[] = { "Back", "Guide", "Start", "L3", "R3", "LB", "RB", "D-pad up", "D-pad down", "D-pad left", "D-pad right" };
    static const char *const axes[] = { "L-stick right", "L-stick left", "L-stick down", "L-stick up", "R-stick right", "R-stick left", "R-stick down", "R-stick up", "LT", "LT", "RT", "RT" };
    static char other[16];
    if (!code) return "-";
    if (code & PAD_AXIS) return axes[(code & 0x7f) % IM_COUNTOF(axes)];
    const int i = code - 1;
    if (i < SDL_GAMEPAD_BUTTON_BACK) {
        SDL_Gamepad *g = me().gamepad ? controls_gamepad(me().gamepad - 1) : nullptr;
        const int l = SDL_GetGamepadButtonLabelForType(g ? SDL_GetGamepadType(g) : SDL_GAMEPAD_TYPE_XBOX360, (SDL_GamepadButton)i);
        return labels[l ? l : i + 1];
    }
    if (i - SDL_GAMEPAD_BUTTON_BACK < IM_COUNTOF(names)) return names[i - SDL_GAMEPAD_BUTTON_BACK];
    SDL_snprintf(other, sizeof other, "Button %d", i);
    return other;
}

// a button that shows what `i` is bound to, and waits for something else when clicked
static void cell(int i, Uint8 *code, bool key, float width = -FLT_MIN) {
    ImGui::PushID(code);
    const bool waiting = binding == i;
    if (waiting) ImGui::PushStyleColor(ImGuiCol_Button, orchid);
    if (ImGui::Button(waiting ? key ? "Press key" : "or button" : key ? key_name(*code) : button_name(*code), ImVec2(width, 0))) binding = i;
    if (waiting) ImGui::PopStyleColor();
    if (ImGui::IsItemHovered()) hot = i;
    if (i != grab) {
        ImGui::SetItemTooltip("Right click clears it");
        if (ImGui::IsItemClicked(ImGuiMouseButton_Right)) {
            *code = 0;
            changed();
        }
    }
    ImGui::PopID();
}

static void cells(int i, const char *name) {
    ImGui::TableNextColumn();
    ImGui::AlignTextToFramePadding();
    ImGui::TextUnformatted(name);
    ImGui::TableNextColumn();
    cell(i, &me().keys[i], true);
    ImGui::TableNextColumn();
    cell(i, &me().buttons[i], false);
}

static void bindings(int device) {
    static const int order[] = { up, a, down, b, left, c, right, x, start, y, mode, z };
    const int halves = device == DEV_MOUSE ? 1 : 2;
    if (!ImGui::BeginTable("bindings", 4 * halves)) return;
    for (int i = 0; i < halves; i++) {
        ImGui::TableSetupColumn("", ImGuiTableColumnFlags_WidthFixed);
        ImGui::TableSetupColumn("Key", ImGuiTableColumnFlags_WidthStretch);
        ImGui::TableSetupColumn("Gamepad", ImGuiTableColumnFlags_WidthStretch);
        ImGui::TableSetupColumn("Turbo", ImGuiTableColumnFlags_WidthFixed);
    }
    ImGui::PushStyleColor(ImGuiCol_Text, dim);
    ImGui::PushStyleColor(ImGuiCol_TableHeaderBg, plastic);
    ImGui::TableHeadersRow();
    ImGui::PopStyleColor(2);
    for (int i : order) if (const char *n = name(device, i)) {
        cells(i, n);
        ImGui::TableNextColumn();
        ImGui::PushID(i);
        unsigned turbo = me().turbo;
        if (ImGui::CheckboxFlags("##turbo", &turbo, 1u << i)) {
            me().turbo = turbo;
            changed();
        }
        ImGui::PopID();
    }
    ImGui::EndTable();
}

static void macros() {
    static int replace = -1;
    if (!ImGui::BeginTable("macros", 5)) return;
    static const float widths[] = { 0, 1, 1, 2, 0 };
    for (float w : widths) ImGui::TableSetupColumn("", w ? ImGuiTableColumnFlags_WidthStretch : ImGuiTableColumnFlags_WidthFixed, w);
    for (int i = 0; i < MACROS; i++) {
        Text &t = me().macros[i];
        char text[] = "Macro 1";
        text[6] += i;
        ImGui::PushID(i);
        cells(BUTTONS + i, text);
        ImGui::TableNextColumn();
        ImGui::SetNextItemWidth(-FLT_MIN);
        ImGui::InputTextWithHint("##steps", "4D 4DR 3RA", t.s, sizeof t.s);
        if (ImGui::IsItemDeactivatedAfterEdit()) changed();
        ImGui::TableNextColumn();
        ImGui::BeginDisabled(!shell.rom);
        if (ImGui::Button(replace == i ? "Replace?" : "Record", ImVec2(em(5), 0))) {
            if (*t.s && replace != i) replace = i;
            else {
                replace = -1;
                controls_record(player, i);
                ui_menu();
            }
        } else if (replace == i && ImGui::IsMouseClicked(ImGuiMouseButton_Left)) replace = -1;
        ImGui::EndDisabled();
        ImGui::PopID();
    }
    ImGui::EndTable();
}

static void note(const char *fmt, const char *arg = nullptr) {
    ImGui::PushStyleColor(ImGuiCol_Text, dim);
    ImGui::TextWrapped(fmt, arg);
    ImGui::PopStyleColor();
}

static void source() {
    Player &p = me();
    char text[80] = "None";
    auto title = [&](int n) {
        SDL_Gamepad *g = controls_gamepad(n - 1);
        SDL_snprintf(text, sizeof text, "%d %s", n, g ? SDL_GetGamepadName(g) : "not connected");
    };
    label("Played by");
    if (ImGui::Checkbox("Keyboard", &p.keyboard)) changed();
    ImGui::SameLine(0, em(1.5f));
    ImGui::TextUnformatted("Gamepad");
    ImGui::SameLine();
    ImGui::SetNextItemWidth(-FLT_MIN);
    if (p.gamepad) title(p.gamepad);
    if (!ImGui::BeginCombo("##gamepad", text)) return;
    for (int n = 0; n <= 8; n++) if (!n || n == p.gamepad || controls_gamepad(n - 1)) {
        if (n) title(n);
        else SDL_strlcpy(text, "None", sizeof text);
        if (ImGui::Selectable(text, n == p.gamepad)) {
            p.gamepad = n;
            changed();
        }
    }
    ImGui::EndCombo();
}

static void footer() {
    static Player old;
    static int undo = -1;
    static const char *const rates[] = { "5 per second", "6 per second", "7.5 per second", "10 per second", "15 per second", "30 per second" };
    int rate = ImClamp(6 - cfg.controls.turbo, 0, 5);
    label("Turbo");
    ImGui::SetNextItemWidth(em(8));
    if (ImGui::SliderInt("##turbo", &rate, 0, 5, rates[rate], ImGuiSliderFlags_NoInput)) {
        cfg.controls.turbo = 6 - rate;
        changed();
    }
    ImGui::SameLine(0, em(1.5f));
    if (ImGui::Checkbox("Show pads in game", &cfg.controls.show)) changed();
    if (ImGui::IsWindowAppearing()) undo = -1;
    const char *text = undo == player ? "Undo reset" : "Reset to default";
    const float right = ImGui::GetWindowWidth() - ImGui::GetStyle().WindowPadding.x - em(8.5f);
    ImGui::SameLine();
    // a narrow window has no room left on this line
    if (ImGui::GetCursorPosX() <= right) ImGui::SetCursorPosX(right); else ImGui::NewLine();
    if (!ImGui::Button(text, ImVec2(em(8.5f), 0))) return;
    if (undo == player) {
        me() = old;
        undo = -1;
    } else {
        old = me();
        undo = player;
        controls_reset(player);
    }
    changed();
}

static void devices() {
    static const char list[] = "None\0" "3-button pad\0" "6-button pad\0" "Team Player\0" "EA 4 Way Play\0" "Mega Mouse\0" "Menacer\0" "Justifier\0" "Activator\0" "XE-1AP\0" "Saturn keyboard\0" "Miracle Piano\0" "XBAND keyboard\0";
    Uint8 *ports = cfg.controls.ports;
    const float half = ImGui::GetContentRegionAvail().x / 2;
    for (int i = 0; i < 2; i++) {
        if (i) ImGui::SameLine(ImGui::GetStyle().WindowPadding.x + half + em(.5f));
        ImGui::AlignTextToFramePadding();
        ImGui::Text("Port %d", i + 1);
        ImGui::SameLine();
        ImGui::PushID(i);
        ImGui::SetNextItemWidth(i ? -FLT_MIN : half - em(.5f) - ImGui::GetCursorPosX() + ImGui::GetStyle().WindowPadding.x);
        int device = ports[i];
        if (ImGui::Combo("##device", &device, list, DEVICES)) {
            // the 4 way play fills both ports
            if (device == DEV_FOUR_WAY) ports[!i] = device;
            else if (ports[!i] == DEV_FOUR_WAY) ports[!i] = DEV_PAD6;
            ports[i] = device;
            changed();
        }
        ImGui::PopID();
    }
}

static void body(Seat seat) {
    const char *key = key_name(cfg.controls.grab);
    const int device = seat.device;
    if (is_typed(device) || device == DEV_MOUSE) {
        label("Grab key");
        cell(grab, &cfg.controls.grab, true, em(8));
    }
    if (device == DEV_MOUSE) note("Click the game to give it the mouse, %s takes it back.", key);
    if (is_typed(device)) note("%s gives the keyboard to the game or takes it back.", key);
    if (device == DEV_PIANO) note("Play on the rows of Z and Q. Left and Right change the octave, Space is the pedal, F1 to F8 are the panel.");
    if (is_typed(device)) return;
    source();
    if (device == DEV_ACTIVATOR) {
        note("The left stick breaks the low beams, inside, and the right stick the high ones.");
        return ring();
    }
    if (device == DEV_TEAM || device == DEV_FOUR_WAY) {
        bool full = !me().three;
        choice("Pad", &full, "3-button", "6-button");
        me().three = !full;
    }
    if (is_gun(device)) note(seat.slot & 3 ? "Aim with the left stick or the directions." : "Aim with the mouse: the left button fires, the right one reloads.");
    if (device == DEV_XE1AP) note("The left stick steers, the right stick and the triggers move the throttle.");
    if (is_pad(device)) pad(device);
    bindings(device);
    if (is_pad(device)) macros();
    footer();
}

void controls() {
    devices();
    if (!ImGui::BeginTabBar("players")) return;
    for (int i = 0; i < PLAYERS; i++) {
        const Seat seat = controls_seat(i);
        if (!seat.device) break;
        char text[] = "Player 1";
        text[7] += i;
        if (!ImGui::BeginTabItem(text)) continue;
        if (player != i) controls_stop();
        player = i;
        body(seat);
        ImGui::EndTabItem();
    }
    ImGui::EndTabBar();
}

void controls_overlay() {
    if (ui_dialog()) controls_record(-1, 0);
    shell.aimed = ImGui::IsWindowHovered();
    if (ui_dialog() || shell.paused || ImGui::GetIO().WantTextInput) controls_grab(false);
    else if (shell.aimed && ImGui::IsMouseClicked(ImGuiMouseButton_Left)) controls_grab(true);
    ImDrawList *dl = ImGui::GetWindowDrawList();
    SDL_FPoint gun;
    if (controls_aim(&gun)) {
        const float r = em(.6f);
        dl->AddCircle(ImVec2(gun.x, gun.y), r, ImGui::GetColorU32(orchid), 0, 2);
        dl->AddCircleFilled(ImVec2(gun.x, gun.y), 2, ImGui::GetColorU32(orchid));
    }
    if (!cfg.controls.show) return;
    const float s = ImMax(shell.picture.w / 8, em(4)) / 300;
    ImVec2 at(shell.picture.x + shell.picture.w, shell.picture.y + shell.picture.h - 130 * s);
    for (int i = PLAYERS; i--;) {
        const Seat seat = controls_seat(i);
        if (!is_pad(seat.device)) continue;
        at.x -= 300 * s;
        draw_pad(dl, at, s, seat.device, six(seat.device, cfg.controls.players[i]), controls_sent(i), -1);
    }
}
