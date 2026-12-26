// video panels
#include "kit.h"

void video_palettes() {
    const Video v = video_state();
    ImDrawList *dl = ImGui::GetWindowDrawList();
    const float digit = em(1.2f), cell = ImFloor(ImClamp((ImGui::GetContentRegionAvail().x - digit) / 16 - 2, 8.f, 32.f));
    static int pick = 0;
    for (int line = 0; line < 4; line++) {
        ImGui::AlignTextToFramePadding();
        ImGui::TextColored(dim, "%d", line);
        for (int i = 0; i < 16; i++) {
            const int n = line * 16 + i;
            ImGui::SameLine(ImGui::GetStyle().WindowPadding.x + digit + i * (cell + 2), 0);
            const ImVec2 p = ImGui::GetCursorScreenPos(), q = p + ImVec2(cell, cell);
            ImGui::PushID(n);
            if (ImGui::InvisibleButton("##c", ImVec2(cell, cell))) pick = n;
            ImGui::PopID();
            dl->AddRectFilled(p, q, v.colors[n]);
            if (pick == n) dl->AddRect(p, q, ImGui::GetColorU32(orchid), 0.f, 2.f);
        }
    }
    ImGui::TextColored(dim, "Line %d, colour %d", pick / 16, pick % 16);
    ImGui::SameLine();
    hex("$%04X", v.cram[pick]);
}

void video_tiles() {
    static SDL_Texture *tex = SDL_CreateTexture(ren, SDL_PIXELFORMAT_ABGR8888, SDL_TEXTUREACCESS_STREAMING, 512, 256);
    static int line = 0;
    const Video v = video_state();
    ImGui::AlignTextToFramePadding();
    ImGui::TextColored(dim, "Palette");
    for (int i = 0; i < 4; i++) {
        const char name[] = { (char)('0' + i), 0 };
        ImGui::SameLine();
        ImGui::RadioButton(name, &line, i);
    }
    void *px;
    int pitch;
    if (SDL_LockTexture(tex, nullptr, &px, &pitch)) {
        for (int i = 0; i < 0x10000; i++) {
            const int tile = i >> 5, col = (tile & 63) * 8 + (i & 3) * 2, row = (tile >> 6) * 8 + (i >> 2 & 7);
            Uint32 *out = (Uint32 *)((Uint8 *)px + row * pitch) + col;
            out[0] = v.colors[line * 16 + (v.vram[i] >> 4)];
            out[1] = v.colors[line * 16 + (v.vram[i] & 15)];
        }
        SDL_UnlockTexture(tex);
    }
    const ImVec2 avail = ImGui::GetContentRegionAvail();
    const float fit = ImMin(avail.x / 512, (avail.y - ImGui::GetTextLineHeightWithSpacing()) / 256), k = fit < 1 ? .5f : ImFloor(fit);
    const ImVec2 p = ImGui::GetCursorScreenPos();
    pixels(tex, ImVec2(512 * k, 256 * k));
    static int tile = 0;
    if (ImGui::IsItemHovered()) {
        const ImVec2 m = ImGui::GetMousePos() - p;
        tile = ImClamp((int)(m.y / (8 * k)), 0, 31) * 64 + ImClamp((int)(m.x / (8 * k)), 0, 63);
    }
    const ImVec2 t = p + ImVec2((tile & 63) * 8 * k, (tile >> 6) * 8 * k);
    ImGui::GetWindowDrawList()->AddRect(t, t + ImVec2(8 * k, 8 * k), ImGui::GetColorU32(orchid), 0.f, 2.f);
    ImGui::TextColored(dim, "Tile");
    ImGui::SameLine();
    hex("$%03X", tile);
    ImGui::SameLine();
    ImGui::TextColored(dim, "at");
    ImGui::SameLine();
    hex("$%04X", tile * 32);
}

void video_planes() {}
void video_sprites() {}
void video_registers() {}
void video_lines() {}
