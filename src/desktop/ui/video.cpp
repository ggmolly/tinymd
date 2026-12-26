// video panels
#include "kit.h"
#include <stdio.h>
#include <string.h>

static const char *const layers[] = { "Plane A", "Plane B", "Window", "Sprites" };

// stays on the line when the next item fits
static void flow(float next) {
    const float right = ImGui::GetCursorScreenPos().x + ImGui::GetContentRegionAvail().x;
    if (ImGui::GetItemRectMax().x + ImGui::GetStyle().ItemSpacing.x + next < right) ImGui::SameLine();
}

static float box(const char *name) { return ImGui::CalcTextSize(name).x + ImGui::GetFrameHeight() + ImGui::GetStyle().ItemInnerSpacing.x; }

static void zoom(int *k) {
    flow(em(4));
    ImGui::SetNextItemWidth(em(4));
    int i = *k - 1;
    if (ImGui::Combo("##zoom", &i, "1x\0" "2x\0" "3x\0" "4x\0")) *k = i + 1;
}

static void check(const char *name, bool *v) {
    flow(box(name));
    ImGui::Checkbox(name, v);
}

static void word(const char *text, bool on) {
    flow(ImGui::CalcTextSize(text).x);
    ImGui::TextColored(on ? ImGui::GetStyle().Colors[ImGuiCol_Text] : lit, "%s", text);
}

static bool link(const char *fmt, Uint32 v) {
    char text[16];
    snprintf(text, sizeof text, fmt, v);
    ImGui::PushFont(mono, 0);
    ImGui::PushStyleColor(ImGuiCol_TextLink, IM_COL32_WHITE);
    const bool hit = ImGui::TextLink(text);
    ImGui::PopStyleColor();
    ImGui::PopFont();
    return hit;
}

// an address that opens the memory it names
static void place(int space, const char *fmt, Uint32 addr) {
    if (link(fmt, addr)) show_memory(space, addr);
}

// puts an image in a texture of 1024x1024 or 2048x512 made on first use
static void show(SDL_Texture **tex, const Image &im, float kx, float ky, int width = 1024) {
    if (!*tex) *tex = SDL_CreateTexture(ren, SDL_PIXELFORMAT_ABGR8888, SDL_TEXTUREACCESS_STREAMING, width, 1024 * 1024 / width);
    const SDL_Rect r = { 0, 0, im.w, im.h };
    SDL_UpdateTexture(*tex, &r, im.px, im.w * 4);
    pixels(*tex, ImVec2(im.w * kx, im.h * ky), ImVec2((float)im.w / (*tex)->w, (float)im.h / (*tex)->h));
}

// a part of a texture, sized in texels
static void crop(SDL_Texture *tex, ImVec2 at, ImVec2 part, ImVec2 size) {
    const ImVec2 all((float)tex->w, (float)tex->h);
    pixels(tex, size, (at + part) / all, at / all);
}

static void outline(ImVec2 a, ImVec2 b, const ImVec4 &color = orchid) {
    ImGui::GetWindowDrawList()->AddRect(a, b, ImGui::GetColorU32(color), 0.f, 2.f);
}

// first row of a table, names end with a 0
static void headers(const char *names) {
    ImGui::TableSetupScrollFreeze(0, 1);
    for (; *names; names += strlen(names) + 1) ImGui::TableSetupColumn(names);
    ImGui::TableHeadersRow();
}

static bool scroller(ImVec2 size = ImVec2()) {
    return ImGui::BeginChild("view", size, 0, ImGuiWindowFlags_HorizontalScrollbar);
}

void video_tiles() {
    static SDL_Texture *tex;
    static int palette = 0, k = 1;
    static bool tall = false;
    ImGui::AlignTextToFramePadding();
    ImGui::TextColored(dim, "Palette");
    for (int i = 0; i < 4; i++) {
        const char name[] = { (char)('0' + i), 0 };
        ImGui::SameLine();
        ImGui::RadioButton(name, &palette, i);
    }
    zoom(&k);
    check("8x16", &tall);
    if (scroller()) {
        int cols = 16;
        while (cols < 128 && cols * 16 * k <= ImGui::GetContentRegionAvail().x) cols *= 2;
        const ImVec2 p = ImGui::GetCursorScreenPos();
        const float cell = 8.f * k;
        show(&tex, tiles_draw(cols, palette, tall), k, k);
        if (ImGui::IsItemHovered()) {
            const ImVec2 m = (ImGui::GetMousePos() - p) / cell;
            const int col = ImClamp((int)m.x, 0, cols - 1), row = ImClamp((int)m.y, 0, 2048 / cols - 1);
            const int tile = tall ? (row / 2 * cols + col) * 2 + row % 2 : row * cols + col;
            const ImVec2 t = p + ImVec2(col * cell, row * cell);
            outline(t, t + ImVec2(cell, cell));
            if (ImGui::IsMouseClicked(0)) show_memory(SPACE_VRAM, tile * 32);
            const Uses u = tile_uses(tile);
            ImGui::BeginTooltip();
            crop(tex, ImVec2(col * 8.f, row * 8.f), ImVec2(8, 8), ImVec2(em(6), em(6)));
            ImGui::SameLine();
            ImGui::BeginGroup();
            ImGui::TextColored(dim, "Tile"); ImGui::SameLine(em(4)); hex("$%03X", tile);
            ImGui::TextColored(dim, "At"); ImGui::SameLine(em(4)); hex("$%04X", tile * 32);
            const int uses[] = { u.layer[0], u.layer[1], u.layer[2], u.sprites };
            for (int i = 0; i < 4; i++) if (uses[i]) { ImGui::TextColored(dim, "%s", layers[i]); ImGui::SameLine(em(4)); hex("%d", uses[i]); }
            if (!(uses[0] + uses[1] + uses[2] + uses[3])) ImGui::TextColored(dim, "Not used");
            ImGui::EndGroup();
            ImGui::EndTooltip();
        }
    }
    ImGui::EndChild();
}

void video_palettes() {
    const Video v = video_state();
    ImDrawList *dl = ImGui::GetWindowDrawList();
    static int pick = 0, shade = 0;
    static const char *const shades[] = { "Normal", "Shadow", "Highlight" };
    for (int i = 0; i < 3; i++) {
        if (i) flow(box(shades[i]));
        ImGui::RadioButton(shades[i], &shade, i);
    }
    const float digit = em(1.2f), cell = ImFloor(ImClamp((ImGui::GetContentRegionAvail().x - digit) / 16 - 2, 8.f, 32.f));
    for (int line = 0; line < 4; line++) {
        ImGui::TextColored(dim, "%d", line);
        for (int i = 0; i < 16; i++) {
            const int n = line * 16 + i;
            ImGui::SameLine(ImGui::GetStyle().WindowPadding.x + digit + i * (cell + 2), 0);
            const ImVec2 p = ImGui::GetCursorScreenPos(), q = p + ImVec2(cell, cell);
            ImGui::PushID(n);
            if (ImGui::InvisibleButton("##c", ImVec2(cell, cell))) pick = n;
            ImGui::PopID();
            dl->AddRectFilled(p, q, v.colors[shade * 64 + n]);
            if (pick == n) outline(p, q);
        }
    }
    Uint16 value = v.cram[pick];
    ImGui::AlignTextToFramePadding();
    ImGui::TextColored(dim, "Line %d, colour %d", pick / 16, pick % 16);
    ImGui::SameLine(em(9));
    ImGui::AlignTextToFramePadding();
    place(SPACE_CRAM, "$%02X", pick * 2);
    ImGui::SameLine();
    ImGui::PushFont(mono, 0);
    ImGui::SetNextItemWidth(em(3.4f));
    if (ImGui::InputScalar("##value", ImGuiDataType_U16, &value, nullptr, nullptr, "%03X", ImGuiInputTextFlags_CharsHexadecimal)) video_color(pick, value);
    ImGui::PopFont();
    // each step shows the colour it would give
    const float step = ImMin(em(1.6f), ImFloor((ImGui::GetContentRegionAvail().x - em(5)) / 8) - 2);
    for (int part = 0; part < 3; part++) {
        label(&"Red\0  Green\0Blue"[part * 6]);
        const int shift = part * 4 + 1;
        for (int i = 0; i < 8; i++) {
            if (i) ImGui::SameLine(0, 2);
            const ImVec2 p = ImGui::GetCursorScreenPos(), q = p + ImVec2(step, step);
            ImGui::PushID(100 + part * 8 + i);
            if (ImGui::InvisibleButton("##s", ImVec2(step, step))) video_color(pick, (value & ~(7 << shift)) | i << shift);
            ImGui::PopID();
            const Uint32 mask = 0xffu << part * 8;
            dl->AddRectFilled(p, q, (v.colors[pick] & ~mask) | (Uint32)v.levels[i] << part * 8);
            if ((value >> shift & 7) == i) outline(p, q);
        }
    }
    for (int i = 0; i < 3; i++) {
        const Uint32 c = v.colors[i * 64 + pick];
        label(shades[i]);
        const ImVec2 p = ImGui::GetCursorScreenPos();
        dl->AddRectFilled(p, p + ImVec2(step * 2 + 2, step), c);
        ImGui::Dummy(ImVec2(step * 2 + 2, step));
        ImGui::SameLine();
        ImGui::AlignTextToFramePadding();
        hex("#%06X", (c & 0xff) << 16 | (c & 0xff00) | (c >> 16 & 0xff));
    }
}

void video_planes() {
    static SDL_Texture *tex;
    static int layer = 0, k = 1;
    static bool grid = false, priority = false;
    for (int i = 0; i < 3; i++) {
        if (i) flow(box(layers[i]));
        ImGui::RadioButton(layers[i], &layer, i);
    }
    zoom(&k);
    check("Grid", &grid);
    check("Priority", &priority);
    if (scroller()) {
        const Plane pl = plane_state(layer);
        const ImVec2 p = ImGui::GetCursorScreenPos(), cell(8.f * k, pl.tile_h * (float)k), size = cell * ImVec2(pl.cols, pl.rows);
        show(&tex, plane_draw(layer, priority), k, k);
        ImDrawList *dl = ImGui::GetWindowDrawList();
        if (grid) {
            for (int i = 1; i < pl.cols; i++) dl->AddLine(p + ImVec2(i * cell.x, 0), p + ImVec2(i * cell.x, size.y), IM_COL32(255, 255, 255, 50));
            for (int i = 1; i < pl.rows; i++) dl->AddLine(p + ImVec2(0, i * cell.y), p + ImVec2(size.x, i * cell.y), IM_COL32(255, 255, 255, 50));
        }
        if (ImGui::IsItemHovered()) {
            const ImVec2 m = (ImGui::GetMousePos() - p) / cell;
            const int col = ImClamp((int)m.x, 0, pl.cols - 1), row = ImClamp((int)m.y, 0, pl.rows - 1);
            const Cell c = plane_cell(layer, col, row);
            const ImVec2 t = p + cell * ImVec2(col, row);
            outline(t, t + cell);
            if (ImGui::IsMouseClicked(0)) show_memory(SPACE_VRAM, c.addr);
            ImGui::BeginTooltip();
            crop(tex, ImVec2(col * 8.f, row * (float)pl.tile_h), ImVec2(8, pl.tile_h), ImVec2(em(6), em(6) * pl.tile_h / 8));
            ImGui::SameLine();
            ImGui::BeginGroup();
            ImGui::TextColored(dim, "Cell"); ImGui::SameLine(em(4)); hex("%d", col); ImGui::SameLine(); hex("%d", row);
            ImGui::TextColored(dim, "At"); ImGui::SameLine(em(4)); hex("$%04X", c.addr); ImGui::SameLine(); hex("= $%04X", c.word);
            ImGui::TextColored(dim, "Tile"); ImGui::SameLine(em(4)); hex("$%03X", c.word & 0x7ff);
            ImGui::TextColored(dim, "Palette"); ImGui::SameLine(em(4)); hex("%d", c.word >> 13 & 3);
            ImGui::TextColored(dim, "Priority"); ImGui::SameLine(em(4)); ImGui::TextUnformatted(c.word & 0x8000 ? "High" : "Low");
            ImGui::TextColored(dim, "Flip"); ImGui::SameLine(em(4));
            ImGui::TextUnformatted(&"None\0      Horizontal\0Vertical\0  Both"[(c.word >> 11 & 3) * 11]);
            ImGui::EndGroup();
            ImGui::EndTooltip();
        }
    }
    ImGui::EndChild();
}

// the picture with a box per sprite, and how full each line is on its right
static void sprite_map(const Sprites *s, const Video &v, int *pick, int hover, ImVec2 size) {
    const float bars = em(1.4f), w = size.x - bars * 2 - 8, ky = size.y / s->lines, kx = w / (v.wide ? 320 : 256);
    const ImVec2 p = ImGui::GetCursorScreenPos(), m = ImGui::GetMousePos() - p;
    crop(shell.tex, ImVec2(v.x, v.y), ImVec2(v.w, v.h), ImVec2(w, size.y));
    ImDrawList *dl = ImGui::GetWindowDrawList();
    const bool over = ImGui::IsItemHovered();
    dl->PushClipRect(p, p + ImVec2(w, size.y), true);
    dl->AddRectFilled(p, p + ImVec2(w, size.y), IM_COL32(0, 0, 0, 90));
    int under = -1;
    for (int i = s->n - 1; i >= 0; i--) {
        const Sprite &e = s->list[i];
        const ImVec2 a(e.x * kx, e.y * ky), b = a + ImVec2(e.w * 8 * kx, e.h * (v.tall ? 16 : 8) * ky);
        if (over && ImRect(a, b).Contains(m)) under = i;
        if (e.index != *pick && i != hover) dl->AddRect(p + a, p + b, IM_COL32(255, 255, 255, 110));
    }
    for (int i = 0; i < s->n; i++) if (s->list[i].index == *pick || i == hover || i == under) {
        const Sprite &e = s->list[i];
        const ImVec2 a = p + ImVec2(e.x * kx, e.y * ky);
        outline(a, a + ImVec2(e.w * 8 * kx, e.h * (v.tall ? 16 : 8) * ky), e.index == *pick ? orchid : ImVec4(1, 1, 1, 1));
    }
    dl->PopClipRect();
    if (under >= 0 && ImGui::IsMouseClicked(0)) *pick = s->list[under].index;
    ImGui::SameLine(0, 0);
    ImGui::Dummy(ImVec2(bars * 2 + 8, size.y));
    const ImVec2 q = p + ImVec2(w + 4, 0);
    dl->AddRectFilled(q, q + ImVec2(bars, size.y), ImGui::GetColorU32(key));
    dl->AddRectFilled(q + ImVec2(bars + 4, 0), q + ImVec2(bars * 2 + 4, size.y), ImGui::GetColorU32(key));
    for (int y = 0; y < s->lines; y++) {
        const SpriteLine &l = s->line[y];
        const float part[] = { (float)l.sprites / s->max_sprites, (float)l.pixels / s->max_pixels };
        for (int i = 0; i < 2; i++) if (part[i] > 0) {
            const ImVec2 a = q + ImVec2(i * (bars + 4), y * ky);
            dl->AddRectFilled(a, a + ImVec2(ImMin(part[i], 1.f) * bars, ImMax(ky, 1.f)), part[i] > 1 ? IM_COL32(255, 90, 80, 255) : IM_COL32(150, 180, 200, 255));
        }
    }
    if (m.y >= 0 && m.y < size.y && m.x >= 0 && m.x < size.x && ImGui::IsWindowHovered()) {
        const int y = ImClamp((int)(m.y / ky), 0, s->lines - 1);
        ImGui::BeginTooltip();
        ImGui::TextColored(dim, "Line %d", y);
        ImGui::Text("%d of %d sprites", s->line[y].sprites, s->max_sprites);
        ImGui::Text("%d of %d pixels", s->line[y].pixels, s->max_pixels);
        if (under >= 0) ImGui::TextColored(dim, "Sprite %d", s->list[under].index);
        ImGui::EndTooltip();
    }
}

void video_sprites() {
    static SDL_Texture *tex;
    static int pick = 0, hover = -1;
    const Video v = video_state();
    const Sprites *s = sprites_read();
    const ImVec2 room = ImGui::GetContentRegionAvail();
    const bool beside = room.x > em(44);
    const float w = beside ? ImMin(room.x - em(24), room.y * 4 / 3 + em(3)) : ImMin(room.x, em(24)), h = ImFloor((w - em(3)) * .7f);
    sprite_map(s, v, &pick, hover, ImVec2(w, h));
    if (beside) ImGui::SameLine();
    hover = -1;
    const float row = em(2), left = ImGui::GetContentRegionAvail().y;
    if (!ImGui::BeginTable("list", 7, ImGuiTableFlags_ScrollY | ImGuiTableFlags_ScrollX | ImGuiTableFlags_SizingFixedFit | ImGuiTableFlags_RowBg, ImVec2(0, ImMax(left, em(10))))) return;
    headers(" \0No\0X, Y\0Size\0Tile\0Attributes\0Next\0");
    static const char *const flips[] = { "", "H", "V", "HV" };
    const Image im = sprites_draw();
    if (!tex) tex = SDL_CreateTexture(ren, SDL_PIXELFORMAT_ABGR8888, SDL_TEXTUREACCESS_STREAMING, im.w, im.h);
    SDL_UpdateTexture(tex, nullptr, im.px, im.w * 4);
    SDL_SetTextureBlendMode(tex, SDL_BLENDMODE_BLEND);
    ImGuiListClipper clip;
    clip.Begin(s->n);
    while (clip.Step()) for (int i = clip.DisplayStart; i < clip.DisplayEnd; i++) {
        const Sprite &e = s->list[i];
        const float eh = e.h * (v.tall ? 16.f : 8.f), k = row / ImMax(e.w * 8.f, eh);
        ImGui::PushID(i);
        ImGui::TableNextRow(0, row);
        ImGui::TableNextColumn();
        const ImVec2 at = ImGui::GetCursorPos();
        if (ImGui::Selectable("##row", pick == e.index, ImGuiSelectableFlags_SpanAllColumns | ImGuiSelectableFlags_AllowOverlap, ImVec2(0, row))) pick = e.index;
        if (ImGui::IsItemHovered()) hover = i;
        ImGui::SetCursorPos(at);
        crop(tex, ImVec2(i % 10 * 32.f, i / 10 * 64.f), ImVec2(e.w * 8.f, eh), ImVec2(e.w * 8.f, eh) * k);
        ImGui::SetCursorPos(at);
        ImGui::Dummy(ImVec2(row, row));
        ImGui::TableNextColumn(); hex("%2d", e.index);
        ImGui::TableNextColumn(); hex("%4d", (Uint32)e.x); ImGui::SameLine(0, em(.4f)); hex("%4d", (Uint32)e.y);
        ImGui::TableNextColumn(); hex("%d", e.w); ImGui::SameLine(0, 0); hex("x%d", e.h);
        ImGui::TableNextColumn(); const int tile = v.tall ? (e.word & 0x3ff) * 2 : e.word & 0x7ff;
        if (link("$%03X", tile)) show_memory(SPACE_VRAM, tile * 32);
        ImGui::TableNextColumn(); hex("%d", e.word >> 13 & 3); ImGui::SameLine(); if (e.word & 0x8000) { ImGui::TextUnformatted("High"); ImGui::SameLine(); } ImGui::TextUnformatted(flips[e.word >> 11 & 3]);
        ImGui::TableNextColumn(); hex("%2d", e.link);
        ImGui::PopID();
    }
    ImGui::EndTable();
}

// what a register holds: options separated by 0 make a list, none makes a switch
struct Field { Uint8 reg, mask; const char *name, *options; };
static const Field fields[] = {
    { 0, 0x20, "Hide left 8 pixels" }, { 0, 0x10, "Horizontal interrupt" }, { 0, 0x04, "All colours" }, { 0, 0x02, "Freeze HV counter" },
    { 1, 0x40, "Display" }, { 1, 0x20, "Vertical interrupt" }, { 1, 0x10, "DMA" }, { 1, 0x08, "240 lines" }, { 1, 0x04, "Mega Drive mode" }, { 1, 0x80, "128 KB VRAM" },
    { 11, 0x03, "H scroll", "Whole plane\0First 8 lines\0By cell\0By line\0" }, { 11, 0x04, "V scroll by column" }, { 11, 0x08, "External interrupt" },
    { 12, 0x81, "40 cells" }, { 12, 0x06, "Interlace", "Off\0Same lines\0Off (2)\0Double lines\0" }, { 12, 0x08, "Shadow and highlight" },
    { 16, 0x03, "Width", "32 cells\0" "64 cells\0Invalid\0" "128 cells\0" }, { 16, 0x30, "Height", "32 cells\0" "64 cells\0Invalid\0" "128 cells\0" },
    { 17, 0x80, "Right side" }, { 18, 0x80, "Bottom side" },
};

// tables in vram: the bits of the register that count and how far they move
static const struct { Uint8 reg, mask, shift; const char *name; } tables[] = {
    { 2, 0x38, 10, "Plane A" }, { 3, 0x3e, 10, "Window" }, { 4, 0x07, 13, "Plane B" }, { 5, 0x7f, 9, "Sprites" }, { 13, 0x3f, 10, "Horizontal scroll" },
};

static int bit(int mask) { int i = 0; while (!(mask >> i & 1)) i++; return i; }

static void registers(const Video &v) {
    Uint8 *r = v.regs;
    for (int i = 0; i < 24; i++) {
        ImGui::PushID(i);
        ImGui::AlignTextToFramePadding();
        ImGui::PushFont(mono, 0);
        ImGui::TextColored(dim, "$%02X", i);
        ImGui::SameLine();
        ImGui::SetNextItemWidth(em(2.2f));
        ImGui::InputScalar("##hex", ImGuiDataType_U8, &r[i], nullptr, nullptr, "%02X", ImGuiInputTextFlags_CharsHexadecimal);
        ImGui::PopFont();
        const float indent = em(5);
        ImGui::SameLine(indent);
        ImGui::BeginGroup();
        bool first = true;
        for (const Field &f : fields) if (f.reg == i) {
            const float wide = f.options ? em(7.6f) + ImGui::CalcTextSize(f.name).x : box(f.name);
            if (!first) flow(wide);
            first = false;
            const int at = bit(f.mask);
            if (f.options) {
                int n = (r[i] & f.mask) >> at;
                ImGui::SetNextItemWidth(em(7.2f));
                if (ImGui::Combo(f.name, &n, f.options)) r[i] = (r[i] & ~f.mask) | n << at;
            } else {
                bool on = r[i] & f.mask;
                if (ImGui::Checkbox(f.name, &on)) r[i] = on ? r[i] | f.mask : r[i] & ~f.mask;
            }
        }
        for (const auto &t : tables) if (t.reg == i) {
            ImGui::AlignTextToFramePadding();
            ImGui::TextUnformatted(t.name);
            ImGui::SameLine();
            place(SPACE_VRAM, "$%04X", (r[i] & t.mask) << t.shift & 0xffff);
        }
        switch (i) {
        case 6: case 14: ImGui::TextColored(dim, "Tiles in the second 64 KB"); break;
        case 7: {
            ImGui::Text("Backdrop, line %d colour %d", r[7] >> 4 & 3, r[7] & 15);
            ImGui::SameLine();
            const ImVec2 p = ImGui::GetCursorScreenPos();
            ImGui::GetWindowDrawList()->AddRectFilled(p, p + ImVec2(em(1.4f), em(1.4f)), v.colors[r[7] & 63]);
            ImGui::Dummy(ImVec2(em(1.4f), em(1.4f)));
            break;
        }
        case 8: case 9: ImGui::TextColored(dim, "Not used"); break;
        case 10: ImGui::Text("H interrupt every %d lines", r[10] + 1); break;
        case 15: ImGui::Text("Add %d after each access", r[15]); break;
        case 17: ImGui::Text("%s column %d", r[17] & 0x80 ? "from" : "until", (r[17] & 31) * 2); break;
        case 18: ImGui::Text("%s row %d", r[18] & 0x80 ? "from" : "until", r[18] & 31); break;
        case 19: ImGui::Text("DMA length %d", r[20] << 8 | r[19]); break;
        case 20: ImGui::TextColored(dim, "DMA length, high byte"); break;
        case 21: ImGui::Text("DMA source"); ImGui::SameLine(); hex("$%06X", (r[23] & 0x7f) << 17 | r[22] << 9 | r[21] << 1); break;
        case 22: ImGui::TextColored(dim, "DMA source, middle byte"); break;
        case 23: ImGui::TextUnformatted(r[23] >> 6 == 2 ? "Fill" : r[23] >> 6 == 3 ? "Copy" : "From the 68000 bus"); break;
        }
        ImGui::EndGroup();
        ImGui::PopID();
    }
}

static void state(const Video &v) {
    const Beam b = video_beam();
    const Uint8 *r = v.regs;
    label("Show");
    ImGui::BeginGroup();
    for (int i = 0; i < 4; i++) {
        bool on = !(*v.hide >> i & 1);
        if (i) flow(box(layers[i]));
        if (ImGui::Checkbox(layers[i], &on)) *v.hide ^= 1 << i;
    }
    ImGui::EndGroup();
    label("Beam");
    ImGui::Text("Line %d", b.line); ImGui::SameLine(); hex("slot $%02X", b.slot);
    label("HV counter");
    hex("$%04X", b.hv);
    label("Status");
    ImGui::BeginGroup();
    hex("$%03X", b.status);
    static const char *const flags[] = { "PAL", "DMA", "H blank", "V blank", "odd field", "collision", "overflow", "V interrupt", "FIFO full", "FIFO empty" };
    for (int i = 9; i >= 0; i--) word(flags[i], b.status >> i & 1);
    ImGui::EndGroup();
    label("Interrupts");
    ImGui::BeginGroup();
    const struct { const char *name; bool pending, on; } ints[] = { { "Vertical", b.vint, !!(r[1] & 0x20) }, { "Horizontal", b.hint, !!(r[0] & 0x10) }, { "External", b.xint, !!(r[11] & 8) } };
    for (const auto &i : ints) ImGui::TextColored(i.pending && i.on ? orchid : i.on ? ImVec4(1, 1, 1, 1) : dim, "%s %s, %s", i.name, i.on ? "on" : "off", i.pending ? "pending" : "not pending");
    ImGui::TextColored(dim, "Horizontal counter %d", b.hint_in);
    ImGui::EndGroup();
    label("Access");
    static const char *const codes[] = { "VRAM read", "VRAM write", nullptr, "CRAM write", "VSRAM read", "VSRAM write", nullptr, nullptr, "CRAM read", nullptr, nullptr, nullptr, "VRAM byte read", nullptr, nullptr, nullptr };
    static const Uint8 space[] = { SPACE_VRAM, SPACE_VRAM, SPACE_VRAM, SPACE_CRAM, SPACE_VSRAM, SPACE_VSRAM, SPACE_VRAM, SPACE_VRAM, SPACE_CRAM };
    ImGui::Text("%s at", codes[b.code & 15] ? codes[b.code & 15] : "Nothing");
    ImGui::SameLine();
    place((b.code & 15) < 9 ? space[b.code & 15] : SPACE_VRAM, "$%04X", b.addr & 0xffff);
    label("FIFO");
    ImGui::BeginGroup();
    ImGui::Text("%d of 4", b.fifo);
    for (int i = 0; i < b.fifo; i++) { hex("$%04X", b.word[i].addr); ImGui::SameLine(); hex("= $%04X", b.word[i].value); }
    ImGui::EndGroup();
    label("DMA");
    ImGui::BeginGroup();
    const int mode = r[23] >> 6, length = r[20] << 8 | r[19];
    ImGui::Text("%s, %s", mode == 2 ? "Fill" : mode == 3 ? "Copy" : "From the 68000", b.dma ? "running" : r[1] & 0x10 ? "idle" : "disabled");
    ImGui::Text("Length"); ImGui::SameLine(); hex("$%04X", length);
    if (mode != 2) {
        ImGui::Text("Source");
        ImGui::SameLine();
        const Uint32 low = r[22] << 8 | r[21];
        place(mode == 3 ? SPACE_VRAM : SPACE_M68K, mode == 3 ? "$%04X" : "$%06X", mode == 3 ? low : (r[23] & 0x7fu) << 17 | low << 1);
    }
    ImGui::EndGroup();
}

static void scroll(const Video &v) {
    const int mode = v.regs[11] & 3, lines = v.h / (v.h > 300 ? 2 : 1), step = mode == 3 || mode == 1 ? 1 : 8;
    const int rows = mode == 0 ? 1 : mode == 1 ? 8 : lines / step, table = (v.regs[13] & 0x3f) << 10;
    const int cols = v.regs[11] & 4 ? 20 : 1;
    static const char *const names[] = { "whole plane", "first 8 lines", "by cell", "by line" };
    const ImVec2 half((ImGui::GetContentRegionAvail().x - ImGui::GetStyle().ItemSpacing.x) / 2, 0);
    for (int side = 0; side < 2; side++) {
        if (side) ImGui::SameLine();
        ImGui::BeginChild(side ? "v" : "h", half);
        ImGui::TextColored(dim, "%s", side ? "Vertical" : "Horizontal");
        ImGui::TextUnformatted(side ? cols > 1 ? "by column" : "whole plane" : names[mode]);
        if (ImGui::BeginTable("t", 3, ImGuiTableFlags_ScrollY | ImGuiTableFlags_RowBg)) {
            headers(side ? "Col\0A\0B\0" : "Line\0A\0B\0");
            ImGuiListClipper clip;
            clip.Begin(side ? cols : rows);
            while (clip.Step()) for (int i = clip.DisplayStart; i < clip.DisplayEnd; i++) {
                ImGui::PushID(i);
                ImGui::TableNextColumn();
                hex("%3d", side ? i * 2 : i * step);
                for (int b = 0; b < 2; b++) {
                    const int a = side ? (i * 2 + b) * 2 : table + i * step * 4 + b * 2;
                    ImGui::TableNextColumn();
                    ImGui::PushID(b);
                    hex("$%03X", side ? v.vsram[a / 2] : (v.vram[a & 0xffff] << 8 | v.vram[(a + 1) & 0xffff]) & 0x3ff);
                    if (ImGui::IsItemClicked()) show_memory(side ? SPACE_VSRAM : SPACE_VRAM, a);
                    ImGui::PopID();
                }
                ImGui::PopID();
            }
            ImGui::EndTable();
        }
        ImGui::EndChild();
    }
}

void video_registers() {
    static const struct { const char *name; void (*body)(const Video &); } tabs[] = { { "State", state }, { "Registers", registers }, { "Scroll", scroll } };
    if (!ImGui::BeginTabBar("tabs")) return;
    for (const auto &t : tabs) if (ImGui::BeginTabItem(t.name)) {
        if (ImGui::BeginChild("body")) t.body(video_state());
        ImGui::EndChild();
        ImGui::EndTabItem();
    }
    ImGui::EndTabBar();
}

static const char *const kinds[EVENTS] = {
    "Register write", "VRAM write", "CRAM write", "VSRAM write", "DMA from the 68000", "DMA fill", "DMA copy", nullptr, "Data read", "Status read",
    "HV counter read", "H interrupt", "V interrupt", "Acknowledge", "YM2612 write", "PSG write", "Z80 bus request", "Z80 reset", "Display off",
};
static const Uint32 colors[EVENTS] = {
    IM_COL32(255, 214, 64, 255), IM_COL32(72, 142, 255, 255), IM_COL32(255, 84, 120, 255), IM_COL32(64, 220, 200, 255),
    IM_COL32(60, 200, 90, 255), IM_COL32(170, 210, 60, 255), IM_COL32(40, 160, 150, 255), 0,
    IM_COL32(150, 190, 255, 255), IM_COL32(150, 155, 170, 255), IM_COL32(215, 215, 225, 255),
    IM_COL32(255, 150, 40, 255), IM_COL32(255, 50, 50, 255), IM_COL32(255, 255, 255, 255),
    IM_COL32(190, 110, 255, 255), IM_COL32(255, 130, 230, 255), IM_COL32(190, 130, 80, 255), IM_COL32(120, 80, 50, 255), IM_COL32(200, 60, 40, 90),
};

static void events_filter(Uint32 *shown) {
    ImGui::SetNextItemWidth(em(7));
    if (!ImGui::BeginCombo("##kinds", "Events", ImGuiComboFlags_HeightLargest)) return;
    if (ImGui::Button("All")) *shown = ~0u;
    ImGui::SameLine();
    if (ImGui::Button("None")) *shown = 0;
    for (int i = 0; i < EVENTS; i++) if (kinds[i]) {
        const ImVec2 p = ImGui::GetCursorScreenPos();
        const float h = ImGui::GetFrameHeight();
        ImGui::GetWindowDrawList()->AddRectFilled(p + ImVec2(0, h * .25f), p + ImVec2(h * .5f, h * .75f), colors[i] | IM_COL32_A_MASK);
        ImGui::SetCursorPosX(ImGui::GetCursorPosX() + h * .75f);
        ImGui::CheckboxFlags(kinds[i], shown, 1u << i);
    }
    ImGui::EndCombo();
}

// where a click on an event leads
static int space_of(int kind) {
    switch (kind) {
    case EVENT_REG: return SPACE_VDP_REG;
    case EVENT_CRAM: return SPACE_CRAM;
    case EVENT_VSRAM: return SPACE_VSRAM;
    case EVENT_VRAM: case EVENT_FILL: case EVENT_COPY: return SPACE_VRAM;
    default: return -1;
    }
}

static void event_text(const Record &e) {
    ImGui::TextColored(ImColor(colors[e.kind] | IM_COL32_A_MASK), "%s", kinds[e.kind]);
    char text[64] = "";
    switch (e.kind) {
    case EVENT_REG: case EVENT_YM: snprintf(text, sizeof text, "$%02X = $%02X", e.addr, e.value); break;
    case EVENT_VRAM: snprintf(text, sizeof text, "$%04X = $%02X", e.addr, e.value); break;
    case EVENT_CRAM: snprintf(text, sizeof text, "line %d colour %d = $%03X", e.addr >> 4, e.addr & 15, e.value); break;
    case EVENT_VSRAM: snprintf(text, sizeof text, "entry %d = $%03X", e.addr, e.value); break;
    case EVENT_DMA: case EVENT_FILL: case EVENT_COPY: snprintf(text, sizeof text, "%d %s to $%04X", e.value ? e.value : 0x10000, e.kind == EVENT_DMA ? "words" : "bytes", e.addr & 0xffff); break;
    case EVENT_READ: snprintf(text, sizeof text, "$%04X", e.addr & 0xffff); break;
    case EVENT_STATUS: case EVENT_HV: snprintf(text, sizeof text, "$%04X", e.value); break;
    case EVENT_IACK: snprintf(text, sizeof text, "level %d", e.value); break;
    case EVENT_PSG: snprintf(text, sizeof text, "$%02X", e.value); break;
    case EVENT_BUSREQ: snprintf(text, sizeof text, "%s", e.value ? "taken" : "released"); break;
    case EVENT_Z80_RESET: snprintf(text, sizeof text, "%s", e.value ? "released" : "held"); break;
    }
    ImGui::PushFont(mono, 0);
    if (*text) ImGui::TextUnformatted(text);
    if (e.kind != EVENT_HINT && e.kind != EVENT_VINT) {
        ImGui::TextColored(dim, e.by == 1 ? "Z80 at $%04X" : "68000 at $%06X", e.pc);
    }
    ImGui::PopFont();
}

static const char *const targets[] = { "", "", "VRAM", "CRAM", "VSRAM" };

static void dma_list(const Events &ev, ImVec2 size) {
    if (!ImGui::BeginTable("dma", 8, ImGuiTableFlags_ScrollY | ImGuiTableFlags_ScrollX | ImGuiTableFlags_SizingFixedFit | ImGuiTableFlags_RowBg, size)) return;
    headers("Line\0Kind\0Source\0Target\0Length\0Lines\0Wasted\0Code\0");
    ImGuiListClipper clip;
    clip.Begin(ev.dmas);
    while (clip.Step()) for (int i = clip.DisplayStart; i < clip.DisplayEnd; i++) {
        const Dma &d = *events_dma(i);
        ImGui::PushID(i);
        ImGui::TableNextColumn(); hex("%3d", (d.start.line + ev.active) % ev.lines);
        ImGui::TableNextColumn(); ImGui::TextUnformatted(d.start.kind == EVENT_DMA ? "68000" : d.start.kind == EVENT_FILL ? "Fill" : "Copy");
        ImGui::TableNextColumn();
        if (d.start.kind == EVENT_DMA) place(SPACE_M68K, "$%06X", d.src); else if (d.start.kind == EVENT_COPY) place(SPACE_VRAM, "$%04X", d.src);
        ImGui::TableNextColumn(); ImGui::TextUnformatted(targets[d.target]); ImGui::SameLine(em(3.6f)); ImGui::PushID("to"); place(d.target, "$%04X", d.start.addr & 0xffff); ImGui::PopID();
        ImGui::TableNextColumn(); hex("%5d", d.len);
        char text[16];
        ImGui::PushFont(mono, 0);
        ImGui::TableNextColumn(); snprintf(text, sizeof text, "%6.2f", d.time / 3420.f); ImGui::TextUnformatted(d.time ? text : "     -");
        ImGui::TableNextColumn(); snprintf(text, sizeof text, "%6.2f", d.time > d.best ? (d.time - d.best) / 3420.f : 0.f); ImGui::TextUnformatted(d.time ? text : "     -");
        ImGui::PopFont();
        ImGui::TableNextColumn(); ImGui::PushID("pc"); if (link("$%06X", d.start.pc)) show_code(SPACE_M68K, d.start.pc); ImGui::PopID();
        ImGui::PopID();
    }
    ImGui::EndTable();
}

static void line_map(const Events &ev, Uint32 shown, int k, ImVec2 size) {
    static SDL_Texture *tex;
    if (!ImGui::BeginChild("map", size, 0, ImGuiWindowFlags_HorizontalScrollbar)) return ImGui::EndChild();
    const ImVec2 room = ImGui::GetContentRegionAvail();
    const int bars = (int)em(3);
    const int total = ImMin((int)room.x * k, 2048), w = total - bars, ky = ImMax((int)(room.y / ev.lines), 1) * k;
    const ImVec2 p = ImGui::GetCursorScreenPos();
    const Video v = video_state();
    const int blank = ev.lines - ev.active;
    const float kx = w / 3420.f;
    ImDrawList *dl = ImGui::GetWindowDrawList();
    dl->AddRectFilled(p, p + ImVec2(w, ev.lines * ky), IM_COL32(20, 21, 26, 255));
    // the picture is a dim background, its lines follow the vertical blank
    const ImVec2 all((float)shell.tex->w, (float)shell.tex->h), at(v.x, v.y);
    dl->AddCallback(ImGui::GetPlatformIO().DrawCallback_SetSamplerNearest, nullptr);
    dl->AddImage((ImTextureID)(intptr_t)shell.tex, p + ImVec2(ev.left * kx, blank * ky), p + ImVec2(ev.right * kx, ev.lines * ky), at / all, (at + ImVec2(v.w, v.h)) / all, IM_COL32(110, 110, 110, 255));
    dl->AddCallback(ImGui::GetPlatformIO().DrawCallback_SetSamplerLinear, nullptr);
    show(&tex, events_draw(colors, shown, w, bars), 1, ky, 2048);
    if (ev.beam >= 0) {
        const ImVec2 b = p + ImVec2(ev.beam % 3420 * kx, ev.beam / 3420 * ky);
        dl->AddLine(ImVec2(p.x, b.y), ImVec2(p.x + w, b.y), IM_COL32(255, 255, 255, 120));
        dl->AddLine(b - ImVec2(0, em(.4f)), b + ImVec2(0, em(.4f)), IM_COL32_WHITE, 2);
    }
    if (ImGui::IsItemHovered()) {
        const ImVec2 m = ImGui::GetMousePos() - p;
        const int under = ImClamp((int)(m.y / ky), 0, ev.lines - 1), x = (int)(m.x / kx);
        const Record *e = m.x < w ? events_find(shown, under, x, 3 / ky, (int)(5 / kx)) : nullptr;
        const int line = e ? e->line : under;
        const LineLoad &l = ev.load[line];
        ImGui::BeginTooltip();
        ImGui::Text("Line %d", (line + ev.active) % ev.lines);
        if (e) { ImGui::SameLine(); hex("slot $%02X", e->slot); }
        ImGui::TextColored(dim, "%d of %d writes, %d bytes", l.used, l.room, l.bytes);
        if (e) {
            event_text(*e);
            const int space = space_of(e->kind);
            if (ImGui::IsMouseClicked(0) && e->pc) show_code(e->by == 1 ? SPACE_Z80 : SPACE_M68K, e->pc);
            if (space >= 0) {
                ImGui::TextColored(dim, "Right click for memory");
                if (ImGui::IsMouseClicked(1)) show_memory(space, space == SPACE_CRAM || space == SPACE_VSRAM ? e->addr * 2 : e->addr & 0xffff);
            }
        }
        ImGui::EndTooltip();
    }
    ImGui::EndChild();
}

void video_lines() {
    static Uint32 shown = ~0u;
    static int k = 1;
    static bool list = false;
    const Events ev = events_read();
    Uint32 time = 0, waste = 0, bytes = 0;
    for (int i = 0; i < ev.dmas; i++) {
        const Dma &d = *events_dma(i);
        time += d.time;
        if (d.time > d.best) waste += d.time - d.best;
    }
    for (int i = 0; i < ev.lines; i++) bytes += ev.load[i].bytes;
    events_filter(&shown);
    zoom(&k);
    char text[64];
    check("DMA list", &list);
    if (!ev.n) snprintf(text, sizeof text, "Run the game to record a frame");
    else snprintf(text, sizeof text, "%u bytes, DMA %.1f lines, %.1f wasted", bytes, time / 3420.f, waste / 3420.f);
    flow(ImGui::CalcTextSize(text).x);
    ImGui::TextColored(dim, "%s", text);
    const ImVec2 room = ImGui::GetContentRegionAvail();
    const bool both = room.x > em(60);
    if (!list || both) line_map(ev, shown, k, ImVec2(list ? room.x - em(34) : 0, 0));
    if (list && both) ImGui::SameLine();
    if (list) dma_list(ev, ImVec2());
}
