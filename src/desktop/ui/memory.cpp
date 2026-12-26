// memory panels
#include "kit.h"

static const char mem_names[] = "68000 RAM\0ROM\0Save\0Z80 RAM\0VRAM\0CRAM\0VSRAM\0" "68000 bus\0";
static const char size_names[] = "Byte\0Word\0Long\0";
static const Uint8 sizes[] = { 1, 2, 4 };

static bool memory_combo(int *mem, float width) {
    ImGui::SetNextItemWidth(width);
    return ImGui::Combo("##memory", mem, mem_names, MEMS);
}

// an address that can be clicked, in the code font
static bool address(Uint32 addr, Uint32 last) {
    char s[16];
    SDL_snprintf(s, sizeof s, "$%0*X", last > 0xffff ? 6 : last > 0xff ? 4 : 2, addr);
    ImGui::PushFont(mono, 0);
    ImGui::PushStyleColor(ImGuiCol_TextLink, orchid);
    const bool hit = ImGui::TextLink(s);
    ImGui::PopStyleColor();
    ImGui::PopFont();
    return hit;
}

static void number(Uint32 v, Uint8 size, Uint8 format) {
    char s[40];
    mem_print(s, sizeof s, v, size, format);
    ImGui::PushFont(mono, 0);
    ImGui::TextUnformatted(s);
    ImGui::PopFont();
}

// editor: the selection goes from `anchor` to `cursor`, which are addresses
static int mem;
static Uint32 cursor, anchor;
static ImS64 top; // first line shown
static bool ascii, low, seek; // typing in the text column, on the second digit, scroll to the cursor

static void go(int to, Uint32 addr, Uint32 len) {
    mem = to;
    cursor = addr;
    anchor = addr + len - 1;
    low = false;
    seek = true;
    open_panel(PANEL_MEMORY);
}

void show_memory(int space, Uint32 addr) {
    if (!shell.rom) return;
    int to;
    addr = mem_place(space, addr, &to);
    go(to, addr, 1);
}

static void move(const Area &area, ImS64 by) {
    cursor = area.base + (Uint32)ImClamp((ImS64)(cursor - area.base) + by, (ImS64)0, (ImS64)area.size - 1);
    if (!ImGui::GetIO().KeyShift) anchor = cursor;
    low = false;
    seek = true;
}

static void type(const Area &area, ImWchar ch) {
    int v = ch;
    if (!ascii) {
        const int digit = ch >= '0' && ch <= '9' ? ch - '0' : (ch | 32) >= 'a' && (ch | 32) <= 'f' ? (ch | 32) - 'a' + 10 : -1;
        const int old = mem_peek(mem, cursor);
        if (digit < 0 || old < 0) return;
        v = low ? (old & 0xf0) | digit : (old & 15) | digit << 4;
    } else if (ch < 32 || ch > 126) return;
    if (!mem_edit(mem, cursor, (Uint8)v, low)) return;
    anchor = cursor;
    seek = true;
    if (ascii || low) {
        if (cursor - area.base < area.size - 1) anchor = ++cursor;
        low = false;
    } else low = true;
}

static void keys(const Area &area, int per_line, int lines) {
    // typed characters come here and not to the game
    GImGui->PlatformImeData.WantTextInput = true;
    static const struct { ImGuiKey key; int bytes, lines; } moves[] = {
        { ImGuiKey_LeftArrow, -1, 0 }, { ImGuiKey_RightArrow, 1, 0 }, { ImGuiKey_UpArrow, 0, -1 }, { ImGuiKey_DownArrow, 0, 1 },
    };
    for (const auto &m : moves) if (ImGui::IsKeyPressed(m.key)) move(area, m.bytes + m.lines * per_line);
    if (ImGui::IsKeyPressed(ImGuiKey_PageUp)) move(area, -(ImS64)lines * per_line);
    if (ImGui::IsKeyPressed(ImGuiKey_PageDown)) move(area, (ImS64)lines * per_line);
    const ImGuiIO &io = ImGui::GetIO();
    if (io.KeyCtrl) {
        if (ImGui::IsKeyPressed(ImGuiKey_Z) && mem_undo(&mem, &cursor)) {
            anchor = cursor;
            low = false;
            seek = true;
        }
        return;
    }
    for (ImWchar ch : io.InputQueueCharacters) type(area, ch);
}

// 0 to 1, how recently a visible byte changed
static float heat(Uint32 addr, int v) {
    static struct { Uint32 key; int v; double at; } seen[4096];
    auto &s = seen[addr & 4095];
    const Uint32 id = (Uint32)mem << 24 | addr;
    const double now = ImGui::GetTime();
    if (s.key != id) s = { id, v, -1 };
    if (s.v != v) { s.v = v; s.at = now; }
    return s.at < 0 ? 0 : ImSaturate(1 - (float)(now - s.at));
}

static void grid(const Area &area, float height) {
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2());
    ImGui::BeginChild("grid", ImVec2(0, height), ImGuiChildFlags_None, ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse | ImGuiWindowFlags_NoMove);
    ImGui::PopStyleVar();
    ImGui::PushFont(mono, 0);
    const float cw = ImGui::CalcTextSize("0").x, lh = ImGui::GetTextLineHeight() + 2, bar = ImGui::GetStyle().ScrollbarSize;
    const ImVec2 p = ImGui::GetCursorScreenPos(), room = ImGui::GetContentRegionAvail();
    const int digits = area.base + area.size > 0x10000 ? 6 : 4;
    const float hex_x = (digits + 1.5f) * cw;
    int n = 4;
    // a byte takes two digits, a space and its character
    while (n < 32 && hex_x + (n * 2 * 4 + 1) * cw + bar <= room.x) n *= 2;
    const float text_x = hex_x + (n * 3 + .5f) * cw;
    const int lines = ImMax(1, (int)(room.y / lh));
    const ImS64 total = ((ImS64)area.size + n - 1) / n;

    const ImRect rail(p.x + room.x - bar, p.y, p.x + room.x, p.y + room.y);
    ImGui::ScrollbarEx(rail, ImGui::GetID("scroll"), ImGuiAxis_Y, &top, lines, total);
    if (ImGui::IsWindowHovered()) top -= (ImS64)(ImGui::GetIO().MouseWheel * 3);
    if (ImGui::IsWindowFocused()) keys(area, n, lines);
    if (seek) {
        const ImS64 line = (cursor - area.base) / n;
        // a far place comes in the middle, the next line only scrolls by one
        if (line < top - lines || line >= top + lines * 2) top = line - lines / 2;
        else if (line < top || line >= top + lines) top = line - (line < top ? 0 : lines - 1);
        seek = false;
    }
    top = ImClamp(top, (ImS64)0, ImMax((ImS64)0, total - lines));

    ImGui::SetCursorScreenPos(p);
    ImGui::InvisibleButton("bytes", ImVec2(ImMax(1.f, room.x - bar), lines * lh), ImGuiButtonFlags_MouseButtonLeft | ImGuiButtonFlags_MouseButtonRight);
    // the wheel moves the bytes, not the panel around them
    ImGui::SetItemKeyOwner(ImGuiKey_MouseWheelY);
    const bool click = ImGui::IsItemActivated();
    if (ImGui::IsItemActive()) {
        const ImVec2 m = ImGui::GetMousePos() - p;
        if (click) ascii = m.x >= text_x - cw / 2;
        const int col = ImClamp((int)(ascii ? (m.x - text_x) / cw : (m.x - hex_x + cw / 2) / (cw * 3)), 0, n - 1);
        const ImS64 at = ImClamp((top + (ImS64)ImFloor(m.y / lh)) * n + col, (ImS64)0, (ImS64)area.size - 1);
        const Uint32 to = area.base + (Uint32)at;
        const bool inside = to >= ImMin(cursor, anchor) && to <= ImMax(cursor, anchor);
        if (ImGui::IsMouseDown(ImGuiMouseButton_Left) || (click && !inside)) {
            cursor = to;
            if (click && !ImGui::GetIO().KeyShift) anchor = to;
            low = false;
            seek = true;
        }
    }
    const bool menu = ImGui::IsItemClicked(ImGuiMouseButton_Right);

    ImDrawList *dl = ImGui::GetWindowDrawList();
    const Uint32 from = ImMin(cursor, anchor), to = ImMax(cursor, anchor);
    const ImU32 grey = ImGui::GetColorU32(dim), faint = ImGui::GetColorU32(lit), white = IM_COL32_WHITE;
    for (int l = 0; l < lines && top + l < total; l++) {
        const Uint32 start = area.base + (Uint32)(top + l) * n;
        const float y = p.y + l * lh;
        char s[8];
        SDL_snprintf(s, sizeof s, "%0*X", digits, start);
        dl->AddText(ImVec2(p.x, y), grey, s);
        for (int i = 0; i < n && start + i - area.base < area.size; i++) {
            const Uint32 a = start + i;
            const int v = mem_peek(mem, a);
            const ImVec2 h(p.x + hex_x + i * 3 * cw, y), t(p.x + text_x + i * cw, y);
            const ImVec2 h0(h.x - cw / 2, y), h1(h.x + cw * 2.5f, y + lh), t1(t.x + cw, y + lh);
            if (const float k = heat(a, v); k > 0) {
                const ImU32 tint = ImGui::GetColorU32(ImVec4(orchid.x, orchid.y, orchid.z, k * .5f));
                dl->AddRectFilled(h0, h1, tint);
                dl->AddRectFilled(t, t1, tint);
            }
            const bool selected = a >= from && a <= to;
            if (selected) {
                dl->AddRectFilled(h0, h1, faint);
                dl->AddRectFilled(t, t1, faint);
            }
            if (a == cursor && ImGui::IsWindowFocused()) {
                const float x = ascii ? t.x : h.x + (low ? cw : 0);
                dl->AddRectFilled(ImVec2(x, y + lh - 2), ImVec2(x + cw, y + lh), ImGui::GetColorU32(orchid));
            }
            const bool printable = v >= 32 && v < 127;
            SDL_snprintf(s, sizeof s, v < 0 ? "--" : "%02X", v);
            dl->AddText(h, v > 0 || selected ? white : grey, s);
            const char ch = printable ? (char)v : '.';
            dl->AddText(t, printable ? white : grey, &ch, &ch + 1);
        }
    }
    ImGui::PopFont();
    ImGui::EndChild();
    if (menu) ImGui::OpenPopup("actions");
}

static void actions(const Area &area, Uint32 from, Uint32 to) {
    if (!ImGui::BeginPopup("actions")) return;
    const bool code = area.space == SPACE_M68K || area.space == SPACE_Z80;
    int kind = 0;
    if (ImGui::MenuItem("Break on read", nullptr, false, area.space >= 0)) kind = BREAK_READ;
    if (ImGui::MenuItem("Break on write", nullptr, false, area.space >= 0)) kind = BREAK_WRITE;
    if (ImGui::MenuItem("Break on execution", nullptr, false, code)) kind = BREAK_EXEC;
    if (kind) {
        break_add(area.space, kind, from, to);
        open_panel(PANEL_BREAKS);
    }
    ImGui::Separator();
    if (ImGui::MenuItem("Watch")) {
        const Uint32 size = to - from + 1;
        watch_add(mem, from, size >= 4 ? 4 : size >= 2 ? 2 : 1);
        open_panel(PANEL_WATCH);
    }
    if (ImGui::MenuItem("Show code", nullptr, false, code)) show_code(area.space, from);
    ImGui::EndPopup();
}

// stays on the line when `width` still fits
static void flow(float width) {
    ImGui::SameLine(0, em(1));
    if (ImGui::GetContentRegionAvail().x < width) ImGui::NewLine();
}

static void selection(const Area &area, Uint32 from, Uint32 to) {
    static bool is_signed;
    ImGui::AlignTextToFramePadding();
    hex(area.base + area.size > 0x10000 ? "$%06X" : "$%04X", from);
    ImGui::SameLine();
    ImGui::TextColored(dim, to == from ? "%u byte" : "%u bytes", to - from + 1);
    for (int i = 0; i < 3; i++) {
        Uint32 v;
        if (!mem_load(mem, from, sizes[i], &v)) continue;
        static const char *const names[] = { "Byte", "Word", "Long" };
        static const float widths[] = { 5, 7, 10 };
        flow(em(widths[i]));
        ImGui::AlignTextToFramePadding();
        ImGui::TextColored(dim, "%s", names[i]);
        ImGui::SameLine(0, em(.4f));
        number(v, sizes[i], is_signed ? AS_SIGNED : AS_UNSIGNED);
    }
    flow(em(5));
    ImGui::Checkbox("Signed", &is_signed);
}

static void writer(Uint32 addr) {
    if (ImGui::Checkbox("Writers", &cfg.memory.origin)) changed();
    ImGui::SetItemTooltip("Remember which instruction wrote each byte");
    if (!cfg.memory.origin || mem == MEM_ROM || mem == MEM_SAVE) return;
    const Origin o = mem_origin(mem, addr);
    ImGui::SameLine(0, em(1));
    if (o.by == BY_NONE) return ImGui::TextColored(dim, "Not seen yet");
    ImGui::TextColored(dim, o.by == BY_Z80 ? "Z80" : "68000");
    ImGui::SameLine(0, em(.4f));
    if (address(o.pc, o.by == BY_Z80 ? 0xffff : 0xffffff)) show_code(o.by == BY_Z80 ? SPACE_Z80 : SPACE_M68K, o.pc);
    if (o.by < BY_DMA) return;
    ImGui::SameLine();
    ImGui::TextColored(dim, o.by == BY_FILL ? "fill" : o.by == BY_DMA ? "DMA" : "copy");
    if (o.by == BY_FILL) return;
    ImGui::SameLine(0, em(.4f));
    ImGui::PushID("src");
    const bool vram = o.by == BY_COPY;
    if (address(o.src, vram ? 0xffff : 0xffffff)) show_memory(vram ? SPACE_VRAM : SPACE_M68K, o.src);
    ImGui::PopID();
}

void memory_editor() {
    if (!shell.rom) return;
    const ImGuiStyle &st = ImGui::GetStyle();
    if (memory_combo(&mem, em(7))) {
        top = 0;
        low = false;
        cursor = anchor = mem_area(mem).base;
    }
    ImGui::SameLine();
    static char text[64];
    const float button = ImGui::CalcTextSize("Actions").x + st.FramePadding.x * 2;
    ImGui::SetNextItemWidth(ImMin(em(16), ImGui::GetContentRegionAvail().x - button - st.ItemSpacing.x));
    if (ImGui::InputTextWithHint("##address", "Address", text, sizeof text, ImGuiInputTextFlags_EnterReturnsTrue | ImGuiInputTextFlags_AutoSelectAll)) {
        Uint32 a;
        // an address outside of this memory is still one for the 68000
        if (mem_address(mem, text, &a)) go(mem, a, 1);
        else if (mem_area(mem).space == SPACE_M68K && mem_address(MEM_BUS, text, &a)) go(MEM_BUS, a, 1);
        else ImGui::OpenPopup("wrong");
    }
    if (ImGui::BeginPopup("wrong")) {
        ImGui::TextUnformatted("No such address here");
        ImGui::EndPopup();
    }
    ImGui::SameLine();
    if (ImGui::Button("Actions")) ImGui::OpenPopup("actions");

    const Area area = mem_area(mem);
    // another game can have a smaller rom or save
    if (cursor - area.base >= area.size || anchor - area.base >= area.size) cursor = anchor = area.base;
    static float footer = 0;
    grid(area, ImMax(ImGui::GetContentRegionAvail().y - footer, em(1.3f) * 4));
    const float y = ImGui::GetCursorPosY();
    const Uint32 from = ImMin(cursor, anchor), to = ImMax(cursor, anchor);
    actions(area, from, to);
    selection(area, from, to);
    flow(em(20));
    writer(from);
    footer = ImGui::GetCursorPosY() - y;
}

// search

static void result(int in, Uint32 addr, Uint32 len) {
    ImGui::AlignTextToFramePadding();
    if (address(addr, mem_area(in).base + mem_area(in).size - 1)) go(in, addr, len);
    ImGui::TableNextColumn();
}

static void search_value() {
    static int want = 0, size = 0;
    static bool is_signed;
    static char text[32];
    ImGui::SetNextItemWidth(em(8));
    // the last four compare to the last search
    ImGui::Combo("##want", &want, "Equal to\0Different from\0Less than\0Greater than\0Unchanged\0Changed\0Decreased\0Increased\0", 8);
    ImGui::SameLine();
    ImGui::BeginDisabled(want >= 4);
    ImGui::SetNextItemWidth(-FLT_MIN);
    bool run = ImGui::InputTextWithHint("##value", "Value", text, sizeof text, ImGuiInputTextFlags_EnterReturnsTrue | ImGuiInputTextFlags_AutoSelectAll);
    ImGui::EndDisabled();
    ImGui::SetNextItemWidth(em(8));
    ImGui::Combo("##size", &size, size_names);
    ImGui::SameLine();
    ImGui::Checkbox("Signed", &is_signed);
    Uint32 v = 0;
    const bool ready = want >= 4 || mem_number(text, &v);
    ImGui::BeginDisabled(!ready);
    run |= ImGui::Button("Filter");
    ImGui::EndDisabled();
    if (run && ready) search_filter(want & 3, want < 4 ? &v : nullptr, sizes[size], is_signed);
    ImGui::SameLine();
    ImGui::BeginDisabled(!search_undoable());
    if (ImGui::Button("Undo")) search_undo();
    ImGui::EndDisabled();
    ImGui::SameLine();
    if (ImGui::Button("New")) search_start();
    ImGui::SameLine();
    const int left = search_count();
    ImGui::TextColored(dim, "%d left", left);
    if (!ImGui::BeginTable("hits", 4, ImGuiTableFlags_ScrollY | ImGuiTableFlags_SizingFixedFit, ImVec2(0, ImMax(ImGui::GetContentRegionAvail().y, em(8))))) return;
    ImGui::TableSetupScrollFreeze(0, 1);
    ImGui::TableSetupColumn("Address");
    ImGui::TableSetupColumn("Now", ImGuiTableColumnFlags_WidthStretch);
    ImGui::TableSetupColumn("Last", ImGuiTableColumnFlags_WidthStretch);
    ImGui::TableSetupColumn("");
    ImGui::TableHeadersRow();
    ImGuiListClipper clip;
    clip.Begin(left, ImGui::GetFrameHeight() + ImGui::GetStyle().CellPadding.y * 2);
    while (clip.Step()) {
        Hit hits[128];
        const int n = search_list(clip.DisplayStart, hits, ImMin(clip.DisplayEnd - clip.DisplayStart, 128), sizes[size]);
        for (int i = 0; i < n; i++) {
            const Hit &h = hits[i];
            ImGui::PushID(clip.DisplayStart + i);
            ImGui::TableNextColumn();
            result(h.mem, h.addr, sizes[size]);
            Uint32 now;
            const Uint8 format = is_signed ? AS_SIGNED : AS_UNSIGNED;
            if (mem_load(h.mem, h.addr, sizes[size], &now)) number(now, sizes[size], format);
            ImGui::TableNextColumn();
            ImGui::PushStyleColor(ImGuiCol_Text, dim);
            number(h.last, sizes[size], format);
            ImGui::PopStyleColor();
            ImGui::TableNextColumn();
            if (ImGui::Button("Watch")) {
                const bool added = watch_add(h.mem, h.addr, sizes[size]);
                if (added && is_signed) watches[watch_count - 1].format = AS_SIGNED;
                open_panel(PANEL_WATCH);
            }
            ImGui::PopID();
        }
    }
    ImGui::EndTable();
}

static void search_bytes() {
    static int in = MEM_ROM, found_in, found = -2, as_text = 1;
    static char text[128];
    static Uint32 hits[1024], len;
    memory_combo(&in, em(8));
    ImGui::SameLine();
    ImGui::RadioButton("Text", &as_text, 1);
    ImGui::SameLine();
    ImGui::RadioButton("Hex", &as_text, 0);
    const float button = ImGui::CalcTextSize("Find").x + ImGui::GetStyle().FramePadding.x * 2;
    ImGui::SetNextItemWidth(-button - ImGui::GetStyle().ItemSpacing.x);
    bool run = ImGui::InputTextWithHint("##bytes", as_text ? "Text" : "4E 75", text, sizeof text, ImGuiInputTextFlags_EnterReturnsTrue | ImGuiInputTextFlags_AutoSelectAll);
    ImGui::SameLine();
    run |= ImGui::Button("Find");
    if (run && *text) {
        found = mem_find(in, text, as_text, hits, IM_COUNTOF(hits));
        found_in = in;
        len = 0;
        for (const char *p = text; *p; p++) len += as_text || (*p != ' ' && *p != '$');
        if (!as_text) len /= 2;
    }
    if (found == -2) return;
    ImGui::TextColored(dim, found < 0 ? "Type pairs of hexadecimal digits" : found == IM_COUNTOF(hits) ? "First %d places" : "%d found", found);
    if (found <= 0 || !ImGui::BeginTable("found", 2, ImGuiTableFlags_ScrollY | ImGuiTableFlags_SizingFixedFit, ImVec2(0, ImMax(ImGui::GetContentRegionAvail().y, em(8))))) return;
    ImGuiListClipper clip;
    clip.Begin(found, ImGui::GetFrameHeight() + ImGui::GetStyle().CellPadding.y * 2);
    while (clip.Step()) for (int i = clip.DisplayStart; i < clip.DisplayEnd; i++) {
        ImGui::PushID(i);
        ImGui::TableNextColumn();
        result(found_in, hits[i], len);
        // what surrounds the match
        char s[33];
        for (int k = 0; k < 32; k++) {
            const int v = mem_peek(found_in, hits[i] + k);
            s[k] = v >= 32 && v < 127 ? (char)v : '.';
        }
        s[32] = 0;
        ImGui::PushFont(mono, 0);
        ImGui::TextUnformatted(s);
        ImGui::PopFont();
        ImGui::PopID();
    }
    ImGui::EndTable();
}

void memory_search() {
    if (!shell.rom || !ImGui::BeginTabBar("kind")) return;
    if (ImGui::BeginTabItem("Value")) { search_value(); ImGui::EndTabItem(); }
    if (ImGui::BeginTabItem("Text or bytes")) { search_bytes(); ImGui::EndTabItem(); }
    ImGui::EndTabBar();
}

// watches

// true when the watch must go
static bool watch_edit(Watch *w) {
    label("Name");
    ImGui::SetNextItemWidth(em(14));
    ImGui::InputText("##name", w->name, sizeof w->name);
    label("Address");
    ImGui::SetNextItemWidth(em(14));
    bool moved = ImGui::InputTextWithHint("##where", "$FF0000", w->where, sizeof w->where);
    label("Memory");
    int in = w->mem;
    ImGui::BeginDisabled(w->size == 0);
    moved |= memory_combo(&in, em(14));
    w->mem = (Uint8)in;
    ImGui::EndDisabled();
    label("Size");
    int size = w->size == 4 ? 2 : w->size == 0 ? 3 : w->size - 1, format = w->format;
    ImGui::SetNextItemWidth(em(14));
    // the last one shows the result of the expression in the address box
    if (ImGui::Combo("##size", &size, "Byte\0Word\0Long\0Address itself\0")) {
        w->size = size == 3 ? 0 : sizes[size];
        moved = true;
    }
    label("Format");
    ImGui::SetNextItemWidth(em(14));
    if (ImGui::Combo("##format", &format, "Decimal\0Signed\0Hexadecimal\0Binary\0")) w->format = (Uint8)format;
    // the frozen value was the one of the old place
    if (moved) w->frozen = false;
    Uint32 addr;
    ImGui::BeginDisabled(!watch_place(w, &addr));
    if (ImGui::Button("Show in memory")) go(w->mem, addr, w->size);
    ImGui::EndDisabled();
    ImGui::SameLine();
    return ImGui::Button("Remove");
}

void memory_watch() {
    if (!shell.rom) return;
    static int added = -1;
    ImGui::BeginDisabled(watch_count == WATCHES);
    if (ImGui::Button("Add") && watch_add(MEM_RAM, 0xff0000, 2)) added = watch_count - 1;
    ImGui::EndDisabled();
    if (!watch_count || !ImGui::BeginTable("watches", 3, ImGuiTableFlags_ScrollY | ImGuiTableFlags_SizingFixedFit, ImVec2(0, ImMax(ImGui::GetContentRegionAvail().y, em(8))))) return;
    ImGui::TableSetupScrollFreeze(0, 1);
    ImGui::TableSetupColumn("Freeze");
    ImGui::TableSetupColumn("Name", ImGuiTableColumnFlags_WidthStretch);
    ImGui::TableSetupColumn("Value", ImGuiTableColumnFlags_WidthStretch);
    ImGui::TableHeadersRow();
    int gone = -1;
    for (int i = 0; i < watch_count; i++) {
        Watch *w = &watches[i];
        Uint32 v = 0, place;
        const bool known = watch_load(w, &v), fixed = !watch_place(w, &place);
        ImGui::PushID(i);
        ImGui::TableNextColumn();
        ImGui::BeginDisabled(!known || fixed);
        if (ImGui::Checkbox("##freeze", &w->frozen)) w->value = v;
        ImGui::EndDisabled();
        ImGui::TableNextColumn();
        ImGui::AlignTextToFramePadding();
        if (ImGui::Selectable(*w->name ? w->name : *w->where ? w->where : "New", false, ImGuiSelectableFlags_None, ImVec2(0, ImGui::GetFrameHeight())) || added == i) ImGui::OpenPopup("edit");
        if (added == i) added = -1;
        if (ImGui::BeginPopup("edit")) {
            if (watch_edit(w)) {
                gone = i;
                ImGui::CloseCurrentPopup();
            }
            ImGui::EndPopup();
        }
        ImGui::TableNextColumn();
        char s[40] = "";
        if (known) mem_print(s, sizeof s, v, w->size ? w->size : 4, w->format);
        ImGui::SetNextItemWidth(-FLT_MIN);
        ImGui::PushFont(mono, 0);
        ImGui::BeginDisabled(!known);
        if (ImGui::InputText("##value", s, sizeof s, ImGuiInputTextFlags_EnterReturnsTrue | ImGuiInputTextFlags_AutoSelectAll | (fixed ? ImGuiInputTextFlags_ReadOnly : 0)) && mem_number(s, &v)) watch_store(w, v);
        ImGui::EndDisabled();
        ImGui::PopFont();
        ImGui::PopID();
    }
    ImGui::EndTable();
    if (gone >= 0) watch_remove(gone);
}
