// save states dialog and settings about saves and time
#include "kit.h"

void play_settings() {
    static const Uint16 sizes[] = { 0, 16, 32, 64, 128, 256 };
    Play &p = cfg.play;
    if (ImGui::Checkbox("Resume games where you left them", &p.resume_game)) changed();
    // the only way there without a mouse
    ImGui::BeginDisabled(!shell.rom);
    if (ImGui::Button("Save states")) ui_states();
    ImGui::EndDisabled();
    ImGui::SeparatorText("Time");
    label("Rewind");
    ImGui::SetNextItemWidth(em(8));
    char text[16] = "Off";
    if (p.rewind) SDL_snprintf(text, sizeof text, "%d MB", p.rewind);
    if (ImGui::BeginCombo("##rewind", text)) {
        for (Uint16 n : sizes) {
            SDL_snprintf(text, sizeof text, n ? "%d MB" : "Off", n);
            if (ImGui::Selectable(text, n == p.rewind)) { p.rewind = n; changed(); }
            if (n == p.rewind) ImGui::SetItemDefaultFocus();
        }
        ImGui::EndCombo();
    }
    const int s = shell.rom ? rewind_seconds() : 0;
    ImGui::SameLine();
    ImGui::TextColored(dim, "%d:%02d recorded", s / 60, s % 60);
    label("Run-ahead");
    ImGui::SetNextItemWidth(-FLT_MIN);
    int n = p.ahead;
    if (ImGui::SliderInt("##ahead", &n, 0, 4, n ? n > 1 ? "%d frames" : "%d frame" : "Off", ImGuiSliderFlags_AlwaysClamp)) { p.ahead = n; changed(); }
    ImGui::TextColored(dim, "Hold Backspace to rewind, Tab to go fast.");
    ImGui::SeparatorText("Online saves");
    static const struct { const char *name, *hint; Text Play::*text; ImGuiInputTextFlags flags; } fields[] = {
        { "Address", "WebDAV folder, https://...", &Play::address }, { "User", "", &Play::user }, { "Password", "", &Play::password, ImGuiInputTextFlags_Password },
    };
    for (const auto &f : fields) {
        label(f.name);
        ImGui::PushID(f.name);
        ImGui::SetNextItemWidth(-FLT_MIN);
        ImGui::InputTextWithHint("##text", f.hint, (p.*f.text).s, sizeof(Text), f.flags);
        if (ImGui::IsItemDeactivatedAfterEdit()) { changed(); sync_try(); }
        ImGui::PopID();
    }
    if (*p.address.s) ImGui::TextWrapped("%s", sync_status);
}

static void close_with(void (*action)()) {
    action();
    ui_menu();
}

// a button of the last row
static bool action(const char *name, ImGuiKey shortcut, bool on) {
    ImGui::BeginDisabled(!on);
    const bool used = ImGui::Button(name) || (on && shortcut && ImGui::IsKeyPressed(shortcut, false));
    ImGui::EndDisabled();
    ImGui::SameLine();
    return used;
}

static void slot(int i, float width, const char *today) {
    Play &p = cfg.play;
    const State &s = state_list[i];
    const float line = ImGui::GetTextLineHeight(), height = ImFloor(width * 3 / 4);
    const ImVec2 at = ImGui::GetCursorScreenPos(), end = at + ImVec2(width, height);
    ImGui::PushID(i);
    const bool pressed = ImGui::InvisibleButton("##slot", ImVec2(width, height + line + em(.3f)), ImGuiButtonFlags_EnableNav);
    if (p.slot == i && ImGui::IsWindowAppearing()) ImGui::SetItemDefaultFocus();
    // the current slot loads when it is chosen again
    const bool again = ImGui::IsMouseReleased(ImGuiMouseButton_Left) ? ImGui::GetIO().MouseClickedLastCount[0] == 2 : p.slot == i;
    if (pressed && again && s.kind == STATE_READY) close_with(state_load);
    else if (pressed && p.slot != i) { p.slot = i; changed(); }
    ImDrawList *dl = ImGui::GetWindowDrawList();
    if (s.kind == STATE_READY) {
        const ImVec2 cell(i % 5 / 5.f, i / 5 / 2.f);
        dl->AddImage((ImTextureID)(intptr_t)state_pictures, at, end, cell, cell + ImVec2(s.w / 1600, s.h / 480));
    } else {
        const char *text = s.kind == STATE_EMPTY ? "Empty" : "Other version";
        dl->AddRectFilled(at, end, ImGui::GetColorU32(key));
        dl->AddText(ImFloor((at + end - ImGui::CalcTextSize(text)) * .5f), ImGui::GetColorU32(dim), text);
    }
    if (p.slot == i) dl->AddRect(at - ImVec2(2, 2), end + ImVec2(2, 2), ImGui::GetColorU32(orchid), 0, 2);
    char number[2] = { (char)('0' + i) };
    dl->AddText(ImVec2(at.x, end.y + em(.2f)), IM_COL32_WHITE, number);
    // the hour is enough for a state of today
    const char *from = SDL_strncmp(s.date, today, 10) ? s.date : s.date + 11, *to = from == s.date && *from ? from + 10 : nullptr;
    dl->AddText(ImVec2(end.x - ImGui::CalcTextSize(from, to).x, end.y + em(.2f)), ImGui::GetColorU32(dim), from, to);
    ImGui::PopID();
}

void states() {
    if (ImGui::IsWindowAppearing()) state_scan();
    SDL_Time now;
    SDL_DateTime t;
    SDL_GetCurrentTime(&now);
    SDL_TimeToDateTime(now, &t, true);
    char today[11];
    SDL_snprintf(today, sizeof today, "%04d-%02d-%02d", t.year, t.month, t.day);
    const float room = ImGui::GetContentRegionAvail().x, gap = ImGui::GetStyle().ItemSpacing.x;
    const int columns = ImClamp((int)(room / em(6.5f)), 2, 5);
    const float width = ImFloor((room - gap * (columns - 1)) / columns);
    for (int i = 0; i < SLOTS; i++) {
        if (i % columns) ImGui::SameLine();
        slot(i, width, today);
    }
    const StateKind kind = state_list[cfg.play.slot].kind;
    if (action("Save", ImGuiKey_F5, true)) state_save();
    if (action("Load", ImGuiKey_F8, kind == STATE_READY)) close_with(state_load);
    if (action("Delete", ImGuiKey_Delete, kind != STATE_EMPTY)) state_delete();
    if (action(state_can_restore == 2 ? "Undo delete" : "Undo save", ImGuiKey_None, state_can_restore)) state_restore();
    if (action("Undo load", ImGuiKey_None, state_can_unload)) close_with(state_unload);
}
