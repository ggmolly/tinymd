// processor panels
#include "kit.h"

// under the line or the breakpoint that holds the console
static const ImVec4 stopped(orchid.x, orchid.y, orchid.z, .35f);

struct Reg { const char *name; int digits; };
static const Reg regs_68000[] = {
    { "D0", 8 }, { "A0", 8 }, { "D1", 8 }, { "A1", 8 }, { "D2", 8 }, { "A2", 8 }, { "D3", 8 }, { "A3", 8 }, { "D4", 8 }, { "A4", 8 }, { "D5", 8 }, { "A5", 8 }, { "D6", 8 }, { "A6", 8 }, { "D7", 8 }, { "A7", 8 },
    { "PC", 6 }, { "SR", 4 }, { "SP2", 8 },
}, regs_z80[] = {
    { "AF", 4 }, { "BC", 4 }, { "DE", 4 }, { "HL", 4 }, { "AF'", 4 }, { "BC'", 4 }, { "DE'", 4 }, { "HL'", 4 }, { "IX", 4 }, { "IY", 4 }, { "SP", 4 }, { "PC", 4 },
    { "I", 2 }, { "R", 2 }, { "IM", 1 }, { "IFF", 1 },
};

static struct View {
    Uint32 top, pc = ~0u; // first line shown, and the pc already brought into view
    char go[128];
} views[2];

void show_code(int space, Uint32 addr) {
    const int cpu = space == SPACE_Z80;
    views[cpu].top = code_back(cpu, addr, 3);
    cpu_cursor[cpu] = { addr, true };
    open_panel(cpu ? PANEL_Z80 : PANEL_68000);
}

// small text for long lists, the width of a digit is `ImGui::CalcTextSize("0").x`
static void code_font() {
    ImGui::PushFont(mono, 14);
    ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(4, 3));
}
static void code_font_end() {
    ImGui::PopStyleVar();
    ImGui::PopFont();
}

static bool empty() {
    if (!shell.rom) ImGui::TextColored(dim, "No game");
    return !shell.rom;
}

// keeps items on one line while they fit
static void flow(float width) {
    const ImGuiWindow *w = ImGui::GetCurrentWindow();
    if (ImGui::GetItemRectMax().x + ImGui::GetStyle().ItemSpacing.x + width <= w->WorkRect.Max.x) ImGui::SameLine();
}

static bool tool(const char *name, const char *tip) {
    flow(ImGui::CalcTextSize(name).x + 2 * ImGui::GetStyle().FramePadding.x);
    const bool hit = ImGui::Button(name);
    ImGui::SetItemTooltip("%s", tip);
    return hit;
}

// a text box for an address, a symbol or an expression, true when a new one was typed
static bool address(const char *id, const char *hint, char *text, size_t size, Uint32 *out) {
    const bool enter = ImGui::InputTextWithHint(id, hint, text, size, ImGuiInputTextFlags_EnterReturnsTrue | ImGuiInputTextFlags_AutoSelectAll);
    return enter && cpu_eval(text, out);
}

static void toolbar(int cpu) {
    const bool paused = cpu_paused();
    View &v = views[cpu];
    const Cursor &cur = cpu_cursor[cpu];
    ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(4, 4));
    ImGui::PushStyleVar(ImGuiStyleVar_FramePadding, ImVec2(7, 2));
    if (ImGui::Button(paused ? "Run" : "Pause", ImVec2(em(3.4f), 0))) shell.paused = !paused;
    ImGui::SetItemTooltip("F9 when no line is picked");
    static const struct { const char *name, *tip; int how; } steps[] = {
        { "Into", "One instruction (F12)", GO_INTO }, { "Over", "One instruction, calls and loops at full speed (F10)", GO_OVER }, { "Out", "To the end of this function (Shift+F10)", GO_OUT },
        { "Cursor", "To the picked line", GO_TO }, { "V int", "To the next vertical interrupt", GO_VINT }, { "H int", "To the next horizontal interrupt", GO_HINT }, { "Line", "To the next line of the picture", GO_LINE },
    };
    for (const auto &s : steps) {
        if (cpu == SPACE_Z80 && s.how == GO_HINT) continue;
        ImGui::BeginDisabled(s.how == GO_TO && !cur.set);
        if (tool(s.name, s.tip)) cpu_go(cpu, s.how, cur.addr);
        ImGui::EndDisabled();
    }
    const float button = ImGui::CalcTextSize("PC").x + 14;
    ImGui::SetNextItemWidth(-button - 4);
    Uint32 to;
    if (address("##go", "Address, name or expression", v.go, sizeof v.go, &to)) show_code(cpu, cpu == SPACE_Z80 ? to & 0xffff : to & 0xfffffe);
    ImGui::SameLine();
    if (ImGui::Button("PC", ImVec2(button, 0))) v.pc = ~0u;
    ImGui::SetItemTooltip("Back to the current instruction");
    ImGui::PopStyleVar(2);
    if (const char *state = paused ? cpu_state(cpu) : ""; *state) {
        ImGui::PushStyleColor(ImGuiCol_Text, orchid);
        ImGui::TextWrapped("%s", state);
        ImGui::PopStyleColor();
    }
}

// one register, a text box that looks like plain text until the mouse is over it
static void reg(int cpu, int i, const Reg &r, float name) {
    static Uint32 typed;
    const float digit = ImGui::CalcTextSize("0").x;
    Uint32 v = cpu_reg(cpu, i);
    const char format[] = { '%', '0', (char)('0' + r.digits), 'X', 0 };
    ImGui::PushID(i);
    ImGui::AlignTextToFramePadding();
    const char *alt = r.name[0] == 'S' && r.name[1] == 'P' && r.name[2] ? cpu_reg(cpu, 17) & 0x2000 ? "USP" : "SSP" : r.name;
    ImGui::TextColored(dim, "%s", alt);
    ImGui::SameLine(name);
    ImGui::SetNextItemWidth(digit * r.digits + 6);
    if (ImGui::InputScalar("##v", ImGuiDataType_U32, &v, nullptr, nullptr, format, ImGuiInputTextFlags_CharsHexadecimal | ImGuiInputTextFlags_AutoSelectAll | (cpu_paused() ? 0 : ImGuiInputTextFlags_ReadOnly))) typed = v;
    if (ImGui::IsItemDeactivatedAfterEdit()) cpu_set_reg(cpu, i, typed);
    ImGui::PopID();
}

static void flags(int cpu, int i, const char *names) {
    const Uint32 v = cpu_reg(cpu, i);
    const int n = (int)SDL_strlen(names);
    ImGui::BeginDisabled(!cpu_paused());
    ImGui::PushStyleVar(ImGuiStyleVar_DisabledAlpha, 1);
    bool first = true;
    for (int k = 0; k < n; k++) if (names[k] != '.') {
        if (!first) ImGui::SameLine(0, 0);
        first = false;
        const Uint32 bit = 1u << (n - 1 - k);
        const char name[] = { names[k], 0 };
        ImGui::PushID(k);
        ImGui::PushStyleColor(ImGuiCol_Text, v & bit ? orchid : lit);
        const ImVec2 p = ImGui::GetCursorScreenPos(), size(ImGui::CalcTextSize(name).x + 6, ImGui::GetFrameHeight());
        if (ImGui::InvisibleButton("##f", size)) cpu_set_reg(cpu, i, v ^ bit);
        ImGui::GetWindowDrawList()->AddText(p + ImVec2(3, ImGui::GetStyle().FramePadding.y), ImGui::GetColorU32(ImGuiCol_Text), name);
        ImGui::PopStyleColor();
        ImGui::PopID();
    }
    ImGui::PopStyleVar();
    ImGui::EndDisabled();
}

static void registers(int cpu, bool narrow) {
    code_font();
    ImGui::PushStyleVar(ImGuiStyleVar_FramePadding, ImVec2(3, 1));
    ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(4, 0));
    ImGui::PushStyleColor(ImGuiCol_FrameBg, 0);
    const bool z80 = cpu == SPACE_Z80;
    const Reg *list = z80 ? regs_z80 : regs_68000;
    const int n = z80 ? IM_COUNTOF(regs_z80) : IM_COUNTOF(regs_68000);
    const float digit = ImGui::CalcTextSize("0").x, left = ImGui::GetCursorPosX(), name = digit * 3 + 4, cell = name + digit * (z80 ? 4 : 8) + (z80 ? 10 : 24);
    const int cols = z80 && narrow ? 4 : 2;
    for (int i = 0; i < n; i++) {
        if (i % cols) ImGui::SameLine(left + i % cols * cell);
        reg(cpu, i, list[i], left + i % cols * cell + name);
    }
    if (!z80) ImGui::SameLine(left + cell);
    flags(cpu, z80 ? 0 : 17, z80 ? "SZYHXPNC" : "T.S........XNZVC");
    ImGui::PopStyleColor();
    ImGui::PopStyleVar(2);
    code_font_end();
}

static void code(int cpu, float width) {
    View &v = views[cpu];
    Cursor &cur = cpu_cursor[cpu];
    const bool paused = cpu_paused();
    const Uint32 pc = cpu_pc(cpu);
    code_font();
    const float row = ImGui::GetTextLineHeight() + 3, digit = ImGui::CalcTextSize("0").x;
    if (ImGui::BeginChild("code", ImVec2(width, ImMax(ImGui::GetContentRegionAvail().y, row * 8)), 0, ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse)) {
        const ImVec2 p = ImGui::GetCursorScreenPos(), size = ImGui::GetContentRegionAvail();
        const int rows = ImClamp((int)(size.y / row), 1, 200);
        static CodeLine lines[200];
        ImGui::InvisibleButton("##lines", size);
        const bool hovered = ImGui::IsItemHovered();
        ImGui::SetItemKeyOwner(ImGuiKey_MouseWheelY);
        if (const int wheel = hovered ? (int)ImGui::GetIO().MouseWheel : 0) {
            if (wheel > 0) v.top = code_back(cpu, v.top, wheel * 3);
            else {
                code_lines(cpu, v.top, lines, ImMin(-wheel * 3, 60) + 1);
                v.top = lines[ImMin(-wheel * 3, 60)].addr;
            }
        }
        code_lines(cpu, v.top, lines, rows);
        if (!paused) v.pc = ~0u;
        else if (v.pc != pc) {
            v.pc = pc;
            // the last lines may be pushed out by the names
            int seen = 0;
            while (seen < rows * 2 / 3 && lines[seen].addr != pc) seen++;
            if (seen == rows * 2 / 3) code_lines(cpu, v.top = code_back(cpu, pc, rows / 4), lines, rows);
        }
        ImDrawList *dl = ImGui::GetWindowDrawList();
        const ImVec2 mouse = ImGui::GetMousePos() - p;
        const int digits = cpu == SPACE_Z80 ? 4 : 6;
        const float margin = row, text = margin + (digits + 2) * digit;
        const ImU32 white = ImGui::GetColorU32(ImGuiCol_Text), grey = ImGui::GetColorU32(dim), accent = ImGui::GetColorU32(orchid);
        float y = 0;
        for (int i = 0; i < rows && y < size.y; i++) {
            const CodeLine &l = lines[i];
            if (*l.name) {
                dl->AddText(p + ImVec2(margin, y + 1), accent, l.name);
                y += row;
            }
            const ImVec2 q = p + ImVec2(0, y);
            const bool here = paused && l.addr == pc, over = hovered && mouse.y >= y && mouse.y < y + row;
            const char *args = SDL_strchr(l.text, ' ');
            const float end = text + ImGui::CalcTextSize(l.text).x, arg = args ? text + (args - l.text) * digit : text;
            const bool link = over && l.jumps && mouse.x >= arg && mouse.x < end;
            if (here) dl->AddRectFilled(q, q + ImVec2(size.x, row), ImGui::GetColorU32(stopped));
            else if (cur.set && cur.addr == l.addr) dl->AddRectFilled(q, q + ImVec2(size.x, row), ImGui::GetColorU32(key));
            const ImVec2 dot = q + ImVec2(margin / 2 - 1, row / 2);
            if (l.mark == 1) dl->AddCircleFilled(dot, row * .28f, accent);
            else if (l.mark || (over && mouse.x < margin)) dl->AddCircle(dot, row * .28f, l.mark ? accent : ImGui::GetColorU32(lit), 0, 1.5f);
            char addr[8];
            SDL_snprintf(addr, sizeof addr, "%0*X", digits, l.addr);
            dl->AddText(q + ImVec2(margin, 1), grey, addr);
            dl->AddText(q + ImVec2(text, 1), white, l.text);
            if (link) {
                dl->AddLine(q + ImVec2(arg + digit, row - 1), q + ImVec2(end, row - 1), white);
                ImGui::SetMouseCursor(ImGuiMouseCursor_Hand);
            }
            if (over && ImGui::IsItemClicked()) {
                if (mouse.x < margin) break_toggle(cpu, l.addr);
                else if (link) show_code(cpu, l.target);
                else cur = { l.addr, !(cur.set && cur.addr == l.addr) };
            }
            y += row;
        }
    }
    ImGui::EndChild();
    code_font_end();
}

static void processor(int cpu) {
    if (empty()) return;
    if (ImGui::IsWindowFocused(ImGuiFocusedFlags_ChildWindows)) cpu_active = cpu;
    toolbar(cpu);
    const float side = em(cpu == SPACE_Z80 ? 9 : 15), room = ImGui::GetContentRegionAvail().x;
    if (room < em(22) + side) {
        registers(cpu, true);
        ImGui::Spacing();
        return code(cpu, 0);
    }
    code(cpu, room - side);
    ImGui::SameLine();
    if (ImGui::BeginChild("registers")) registers(cpu, false);
    ImGui::EndChild();
}

void cpu_68000() { processor(SPACE_M68K); }
void cpu_z80() { processor(SPACE_Z80); }

// breakpoints

static const char *const spaces = "68000\0Z80\0VRAM\0CRAM\0VSRAM\0VDP registers\0";

static void range(char *out, size_t size, const Break &b) {
    static const char *const names[] = { "", "Z80 ", "VRAM ", "CRAM ", "VSRAM ", "Register " };
    const int digits = b.space == SPACE_M68K ? 6 : b.space <= SPACE_VRAM ? 4 : 2;
    const int n = SDL_snprintf(out, size, "%s$%0*X", names[b.space], digits, b.lo);
    if (b.hi != b.lo) SDL_snprintf(out + n, size - n, "-%0*X", digits, b.hi);
}

// one end of the range, its text is what was typed until it makes no sense
static bool bound(const char *name, Uint32 *v) {
    char text[64];
    SDL_snprintf(text, sizeof text, "$%X", *v);
    label(name);
    ImGui::SetNextItemWidth(-FLT_MIN);
    ImGui::PushID(name);
    ImGui::PushFont(mono, 0);
    const bool done = address("##a", "", text, sizeof text, v);
    ImGui::PopFont();
    ImGui::PopID();
    return done;
}

static void edit(Break &b) {
    bool touched = false;
    label("Where");
    ImGui::SetNextItemWidth(-FLT_MIN);
    int space = b.space;
    if (ImGui::Combo("##space", &space, spaces)) {
        b.space = space;
        // only the processors run code
        if (space > SPACE_Z80) b.kind = b.kind & ~BREAK_EXEC ? b.kind & ~BREAK_EXEC : BREAK_WRITE;
        touched = true;
    }
    const bool alone = b.lo == b.hi;
    if (bound("From", &b.lo)) {
        if (alone) b.hi = b.lo;
        touched = true;
    }
    touched |= bound("To", &b.hi);
    label("When");
    static const struct { const char *name; int bit; } kinds[] = { { "Run", BREAK_EXEC }, { "Read", BREAK_READ }, { "Written", BREAK_WRITE } };
    bool first = true;
    for (const auto &k : kinds) {
        // vdp memories are only seen when they are written
        if (b.space > SPACE_Z80 && k.bit != BREAK_WRITE) continue;
        if (!first) flow(ImGui::GetFrameHeight() + ImGui::CalcTextSize(k.name).x + 6);
        first = false;
        bool on = b.kind & k.bit;
        if (ImGui::Checkbox(k.name, &on)) {
            b.kind ^= k.bit;
            touched = true;
        }
    }
    label("Only if");
    ImGui::SetNextItemWidth(-FLT_MIN);
    ImGui::PushFont(mono, 0);
    ImGui::InputTextWithHint("##if", "d0 == $10", b.cond, sizeof b.cond);
    ImGui::PopFont();
    Uint32 ignored;
    if (*b.cond && !ImGui::IsItemActive() && !cpu_eval(b.cond, &ignored)) {
        label("");
        ImGui::TextColored(orchid, "No value, so it always stops");
    }
    label("Then");
    if (ImGui::RadioButton("Stop", b.stops)) b.stops = true;
    flow(em(5));
    if (ImGui::RadioButton("Log", !b.stops)) b.stops = false;
    ImGui::SetItemTooltip("Write it in the messages and go on");
    label("Hits");
    ImGui::AlignTextToFramePadding();
    hex("%u", b.hits);
    ImGui::SameLine();
    if (ImGui::SmallButton("Reset")) b.hits = 0;
    if (touched) break_changed();
}

void cpu_breaks() {
    static int picked = -1;
    static Break removed;
    static bool undo;
    int n;
    Break *list = break_list(&n);
    if (ImGui::Button("Add")) {
        const Uint32 at = cpu_cursor[0].set ? cpu_cursor[0].addr : shell.rom ? cpu_pc(SPACE_M68K) : 0;
        if (break_add(SPACE_M68K, BREAK_EXEC, at, at)) picked = n++;
    }
    if (undo) {
        ImGui::SameLine();
        if (ImGui::Button("Undo delete") && break_add(removed.space, removed.kind, removed.lo, removed.hi)) {
            picked = n++;
            list[picked] = removed;
            break_changed();
            undo = false;
        }
    }
    if (picked >= n) picked = -1;
    if (!n) ImGui::TextColored(dim, "Click left of a line of code, or add one");
    const int hit = break_hit();
    int gone = -1;
    if (n && ImGui::BeginTable("list", 5, ImGuiTableFlags_SizingFixedFit | ImGuiTableFlags_PadOuterX)) {
        ImGui::TableSetupColumn("on");
        ImGui::TableSetupColumn("where", ImGuiTableColumnFlags_WidthStretch);
        for (int i = 0; i < n; i++) {
            Break &b = list[i];
            char text[64];
            range(text, sizeof text, b);
            ImGui::PushID(i);
            ImGui::TableNextRow();
            if (i == hit) ImGui::TableSetBgColor(ImGuiTableBgTarget_RowBg0, ImGui::GetColorU32(stopped));
            ImGui::TableNextColumn();
            ImGui::PushStyleVar(ImGuiStyleVar_FramePadding, ImVec2(1, 1));
            if (ImGui::Checkbox("##on", &b.on)) break_changed();
            ImGui::PopStyleVar();
            ImGui::TableNextColumn();
            code_font();
            if (ImGui::Selectable(text, picked == i, ImGuiSelectableFlags_SpanAllColumns | ImGuiSelectableFlags_AllowOverlap)) picked = picked == i ? -1 : i;
            ImGui::TableNextColumn();
            ImGui::TextColored(dim, "%c%c%c", b.kind & BREAK_EXEC ? 'X' : '-', b.kind & BREAK_READ ? 'R' : '-', b.kind & BREAK_WRITE ? 'W' : '-');
            ImGui::TableNextColumn();
            ImGui::Text("%u", b.hits);
            code_font_end();
            ImGui::TableNextColumn();
            if (ImGui::SmallButton("Delete")) gone = i;
            ImGui::PopID();
        }
        ImGui::EndTable();
    }
    if (gone >= 0) {
        removed = list[gone];
        undo = true;
        break_remove(gone);
        picked = -1;
    } else if (picked >= 0) {
        ImGui::Separator();
        ImGui::PushID(picked);
        edit(list[picked]);
        ImGui::PopID();
    }
}

// a switch between the two processors
static void both(int *cpu) {
    ImGui::RadioButton("68000", cpu, SPACE_M68K);
    ImGui::SameLine();
    ImGui::RadioButton("Z80", cpu, SPACE_Z80);
}

void cpu_calls() {
    static int cpu;
    if (empty()) return;
    both(&cpu);
    code_font();
    if (ImGui::BeginChild("calls")) {
        ImGuiListClipper clip;
        clip.Begin(call_rows(cpu));
        while (clip.Step()) for (int i = clip.DisplayStart; i < clip.DisplayEnd; i++) {
            Call c;
            call_row(cpu, i, &c);
            ImGui::PushID(i);
            if (ImGui::Selectable("##at")) show_code(cpu, c.addr);
            ImGui::PopID();
            ImGui::SameLine(0, 0);
            ImGui::TextUnformatted(c.name);
            if (*c.what) {
                ImGui::SameLine();
                ImGui::TextColored(dim, "%s", c.what);
            }
        }
    }
    ImGui::EndChild();
    code_font_end();
}

void cpu_trace() {
    static int cpu;
    static Uint32 shown;
    if (empty()) return;
    both(&cpu);
    ImGui::SameLine();
    if (ImGui::Button("Save")) trace_save(cpu);
    ImGui::SetItemTooltip("Every instruction with its registers, in a text file next to the game");
    code_font();
    const float digit = ImGui::CalcTextSize("0").x;
    if (ImGui::BeginChild("steps", ImVec2(), 0, ImGuiWindowFlags_HorizontalScrollbar)) {
        const int n = trace_rows(cpu);
        ImGuiListClipper clip;
        clip.Begin(n);
        while (clip.Step()) for (int i = clip.DisplayStart; i < clip.DisplayEnd; i++) {
            TraceRow r;
            trace_row(cpu, i, &r);
            if (r.repeats) {
                ImGui::TextColored(orchid, "%*s%u more times", cpu ? 6 : 8, "", r.repeats);
                continue;
            }
            const float x = ImGui::GetCursorPosX();
            ImGui::PushID(i);
            if (ImGui::Selectable("##at")) show_code(cpu, r.addr);
            ImGui::PopID();
            ImGui::SameLine(x);
            ImGui::TextColored(dim, "%0*X", cpu ? 4 : 6, r.addr);
            ImGui::SameLine(x + digit * (cpu ? 6 : 8));
            ImGui::TextUnformatted(r.text);
            ImGui::SameLine(ImMax(x + digit * 40, ImGui::GetItemRectMax().x - ImGui::GetWindowPos().x + ImGui::GetScrollX() + digit * 2));
            ImGui::TextColored(dim, "%s", r.changes);
        }
        // the newest is at the bottom
        if (shown != (Uint32)n) ImGui::SetScrollY(ImGui::GetTextLineHeightWithSpacing() * n);
        shown = n;
    }
    ImGui::EndChild();
    code_font_end();
}

void cpu_profiler() {
    static int average;
    if (empty()) return;
    ImGui::RadioButton("Last frame", &average, 0);
    ImGui::SameLine();
    ImGui::RadioButton("Average", &average, 1);
    ImGui::SameLine();
    if (ImGui::Button("Restart")) func_restart();
    code_font();
    const ImGuiTableFlags look = ImGuiTableFlags_Sortable | ImGuiTableFlags_ScrollY | ImGuiTableFlags_SizingFixedFit;
    if (ImGui::BeginTable("functions", 6, look)) {
        const ImGuiTableColumnFlags number = ImGuiTableColumnFlags_PreferSortDescending;
        ImGui::TableSetupScrollFreeze(0, 1);
        ImGui::TableSetupColumn("Function", ImGuiTableColumnFlags_WidthStretch, 0, SORT_NAME);
        ImGui::TableSetupColumn("  Calls", number, 0, SORT_CALLS);
        ImGui::TableSetupColumn("    Own", number | ImGuiTableColumnFlags_DefaultSort, 0, SORT_OWN);
        ImGui::TableSetupColumn("    %##own", number, 0, SORT_OWN);
        ImGui::TableSetupColumn("  Total", number, 0, SORT_TOTAL);
        ImGui::TableSetupColumn("    %##total", number, 0, SORT_TOTAL);
        ImGui::TableHeadersRow();
        const ImGuiTableSortSpecs *specs = ImGui::TableGetSortSpecs();
        const bool any = specs && specs->SpecsCount;
        const int n = func_rows(average, any ? specs->Specs->ColumnUserID : SORT_OWN, !any || specs->Specs->SortDirection == ImGuiSortDirection_Descending);
        const double frame = func_frame() / 100;
        ImGuiListClipper clip;
        clip.Begin(n);
        while (clip.Step()) for (int i = clip.DisplayStart; i < clip.DisplayEnd; i++) {
            FuncRow f;
            func_row(i, &f);
            ImGui::TableNextRow();
            ImGui::TableNextColumn();
            ImGui::PushID(i);
            if (ImGui::Selectable(f.name, false, ImGuiSelectableFlags_SpanAllColumns)) show_code(SPACE_M68K, f.addr);
            ImGui::PopID();
            ImGui::TableNextColumn();
            ImGui::Text(average ? "%7.1f" : "%7.0f", f.calls);
            ImGui::TableNextColumn();
            ImGui::Text("%7.0f", f.own);
            ImGui::TableNextColumn();
            ImGui::TextColored(dim, "%5.1f", f.own / frame);
            ImGui::TableNextColumn();
            ImGui::Text("%7.0f", f.total);
            ImGui::TableNextColumn();
            ImGui::TextColored(dim, "%5.1f", f.total / frame);
        }
        ImGui::EndTable();
    }
    code_font_end();
}
