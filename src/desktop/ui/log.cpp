// homebrew panels
#include "kit.h"

static const char *const kinds[LOG_KINDS] = {
    "Text", "Unmapped reads", "Unmapped writes", "ROM writes", "Unset RAM", "Z80 bus", "Z80 bank",
    "VDP ports", "VDP busy", "DMA source", "DMA border", "Exceptions",
};

static void filters() {
    if (ImGui::Button("Filter")) ImGui::OpenPopup("filter");
    if (!ImGui::BeginPopup("filter")) return;
    for (int i = 0; i < LOG_KINDS; i++) {
        bool on = !(cfg.log.hidden >> i & 1);
        if (ImGui::Checkbox(kinds[i], &on)) { cfg.log.hidden ^= 1 << i; changed(); }
    }
    ImGui::EndPopup();
}

// the name comes first, it is what a narrow column must show
static void place(const LogLine &l) {
    ImGui::PushFont(mono, 0);
    if (l.name) {
        ImGui::TextUnformatted(l.name);
        if (l.offset) { ImGui::SameLine(0, 0); ImGui::TextColored(dim, "+$%X", l.offset); }
        ImGui::SameLine();
    }
    ImGui::TextColored(dim, l.z80 ? "Z80 $%04X" : "$%06X", l.pc);
    ImGui::PopFont();
}

void log_messages() {
    filters();
    ImGui::SameLine();
    if (ImGui::Button("Clear")) log_clear();
    ImGui::SameLine();
    if (ImGui::Button("Copy")) log_copy();
    ImGui::SameLine();
    if (ImGui::Checkbox("Pause on alert", &cfg.log.pause)) changed();
    ImGui::SameLine();
    if (ImGui::GetContentRegionAvail().x < em(9)) ImGui::NewLine();
    if (ImGui::Checkbox("Find unset RAM", &cfg.log.unset)) { changed(); log_unset(); }

    if (!ImGui::BeginTable("log", 3, ImGuiTableFlags_ScrollY | ImGuiTableFlags_Resizable | ImGuiTableFlags_NoSavedSettings)) return;
    ImGui::TableSetupScrollFreeze(0, 1);
    ImGui::TableSetupColumn("Frame", ImGuiTableColumnFlags_WidthFixed, em(3.4f));
    ImGui::TableSetupColumn("Message", ImGuiTableColumnFlags_WidthStretch, 3);
    ImGui::TableSetupColumn("From", ImGuiTableColumnFlags_WidthStretch, 2);
    ImGui::TableHeadersRow();
    static Uint32 last = 0;
    const Uint32 total = log_total();
    const bool follow = total != last && ImGui::GetScrollY() >= ImGui::GetScrollMaxY();
    ImGuiListClipper clip;
    clip.Begin(log_count());
    while (clip.Step()) for (int i = clip.DisplayStart; i < clip.DisplayEnd; i++) {
        const LogLine l = log_line(i);
        ImGui::PushID(i);
        ImGui::TableNextColumn();
        ImGui::PushFont(mono, 0);
        char frame[12];
        SDL_snprintf(frame, sizeof frame, "%u", l.frame);
        if (ImGui::Selectable(frame, false, ImGuiSelectableFlags_SpanAllColumns)) show_code(l.z80 ? SPACE_Z80 : SPACE_M68K, l.pc);
        ImGui::PopFont();
        ImGui::TableNextColumn();
        if (l.count > 1) { ImGui::TextColored(orchid, "%ux", l.count); ImGui::SameLine(); }
        ImGui::TextUnformatted(l.text);
        ImGui::SetItemTooltip("%s", l.text);
        ImGui::TableNextColumn();
        place(l);
        ImGui::PopID();
    }
    if (follow) ImGui::SetScrollY(ImGui::GetScrollMaxY() + em(4));
    last = total;
    ImGui::EndTable();
}

// sdl may call this from another thread, so the panel picks the path up at its next frame
static void *picked;
static void SDLCALL chosen(void *, const char *const *files, int) {
    if (files && *files) SDL_free(SDL_SetAtomicPointer(&picked, SDL_strdup(*files)));
}

void log_symbols() {
    if (ImGui::Checkbox("GDB on port", &cfg.log.gdb)) changed();
    ImGui::SameLine();
    int port = cfg.log.port;
    ImGui::SetNextItemWidth(em(4));
    ImGui::PushFont(mono, 0);
    ImGui::InputInt("##port", &port, 0);
    if (ImGui::IsItemDeactivatedAfterEdit()) { cfg.log.port = ImClamp(port, 1, 65535); changed(); }
    ImGui::PopFont();
    if (gdb_connected()) { ImGui::SameLine(); ImGui::TextColored(orchid, "connected"); }
    if (ImGui::Checkbox("Reload the game when its file changes", &cfg.log.reload)) changed();
    static char find[64];
    if (ImGui::Button("Load")) SDL_ShowOpenFileDialog(chosen, nullptr, SDL_GetRenderWindow(ren), nullptr, 0, nullptr, false);
    if (char *path = (char *)SDL_SetAtomicPointer(&picked, nullptr)) { symbols_load(path); SDL_free(path); }
    ImGui::SameLine();
    ImGui::SetNextItemWidth(-FLT_MIN);
    ImGui::InputTextWithHint("##find", "Find a symbol", find, sizeof find);
    const Uint32 n = symbols_find(find);
    if (!n) {
        ImGui::TextColored(dim, *symbols_file() ? "Nothing found" : "No symbol file next to the game");
        return;
    }
    if (!ImGui::BeginTable("symbols", 2, ImGuiTableFlags_ScrollY | ImGuiTableFlags_NoSavedSettings)) return;
    ImGui::TableSetupColumn("a", ImGuiTableColumnFlags_WidthFixed);
    ImGui::PushFont(mono, 0);
    ImGuiListClipper clip;
    clip.Begin(n);
    while (clip.Step()) for (int i = clip.DisplayStart; i < clip.DisplayEnd; i++) {
        const Symbol s = symbols_at(i);
        ImGui::PushID(i);
        ImGui::TableNextColumn();
        char addr[8];
        SDL_snprintf(addr, sizeof addr, "$%06X", s.addr);
        if (ImGui::Selectable(addr, false, ImGuiSelectableFlags_SpanAllColumns)) (s.addr < 0x400000 ? show_code : show_memory)(SPACE_M68K, s.addr);
        ImGui::TableNextColumn();
        ImGui::TextUnformatted(s.name);
        ImGui::PopID();
    }
    ImGui::PopFont();
    ImGui::EndTable();
}
