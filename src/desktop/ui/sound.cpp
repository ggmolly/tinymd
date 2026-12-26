// sound settings and panels
#include "kit.h"

template <class T> static void slider(const char *name, T &v, int lo, int hi, const char *fmt) {
    label(name);
    ImGui::PushID(name);
    ImGui::SetNextItemWidth(-FLT_MIN);
    int n = v;
    if (ImGui::SliderInt("##v", &n, lo, hi, fmt, ImGuiSliderFlags_AlwaysClamp)) { v = (T)n; changed(); }
    ImGui::PopID();
}

void sound_settings() {
    Sound &s = cfg.sound;
    slider("Volume", cfg.volume, 0, 10, "%d");
    ImGui::SeparatorText("Console");
    choice("Chip", &s.ym3438, "YM2612", "YM3438");
    choice("Filter", &s.lowpass, "None", "Model 1");
    ImGui::SeparatorText("Balance");
    slider("FM", s.fm, 0, 200, "%d%%");
    slider("PSG", s.psg, 0, 200, "%d%%");
    ImGui::SeparatorText("Equaliser");
    slider("Low", s.eq[0], -12, 12, "%+d dB");
    slider("Middle", s.eq[1], -12, 12, "%+d dB");
    slider("High", s.eq[2], -12, 12, "%+d dB");
    ImGui::Spacing();
    ImGui::BeginDisabled(!SDL_memcmp(&s, &sound_defaults, sizeof s));
    if (ImGui::Button("Defaults")) { s = sound_defaults; changed(); }
    ImGui::EndDisabled();
}

static const char *const names[TRACES] = { "FM 1", "FM 2", "FM 3", "FM 4", "FM 5", "FM 6", "DAC", "PSG 1", "PSG 2", "PSG 3", "Noise", "Mix" };

static bool muted(int i) { return sound_mute >> i & 1; }

// the name mutes the channel, S mutes all the others
static void listen(int i) {
    const Uint16 bit = 1 << i, others = ((1 << (TRACES - 1)) - 1) ^ bit;
    const bool solo = sound_mute == others;
    ImGui::PushID(i);
    ImGui::PushStyleColor(ImGuiCol_Button, muted(i) ? plastic : key);
    ImGui::PushStyleColor(ImGuiCol_Text, muted(i) ? dim : ImGui::GetStyleColorVec4(ImGuiCol_Text));
    if (ImGui::Button(names[i], ImVec2(em(3.6f), 0))) sound_set_mute(sound_mute ^ bit);
    ImGui::PopStyleColor(2);
    ImGui::SetItemTooltip(muted(i) ? "Unmute" : "Mute");
    ImGui::SameLine(0, 2);
    ImGui::PushStyleColor(ImGuiCol_Button, solo ? orchid : key);
    if (ImGui::Button("S")) sound_set_mute(solo ? 0 : others);
    ImGui::PopStyleColor();
    ImGui::SetItemTooltip("Solo");
    ImGui::PopID();
    ImGui::SameLine();
}

struct Note { char s[5]; int cents; };

// the closest note and how many cents above or below it
static Note note(float hz) {
    Note n = {};
    const int cents = hz > 8 ? (int)SDL_lroundf(1200 * SDL_logf(hz / 440) / SDL_logf(2)) + 6900 : -1;
    if (cents < 0) return n;
    const int key = (cents + 50) / 100;
    SDL_snprintf(n.s, sizeof n.s, "%.2s%d", &"C-C#D-D#E-F-F#G-G#A-A#B-"[key % 12 * 2], key / 12 - 1);
    n.cents = cents - key * 100;
    return n;
}

static void algorithm(const FmChannel &ch) {
    // place of each operator (column, row) and the ones it feeds, one bit each
    static const struct { Uint8 at[4], to[4]; } algs[8] = {
        { { 0x02, 0x12, 0x22, 0x32 }, { 2, 4, 8 } }, { { 0x11, 0x13, 0x22, 0x32 }, { 4, 4, 8 } },
        { { 0x21, 0x13, 0x23, 0x32 }, { 8, 4, 8 } }, { { 0x11, 0x21, 0x23, 0x32 }, { 2, 8, 8 } },
        { { 0x21, 0x31, 0x23, 0x33 }, { 2, 0, 8 } }, { { 0x22, 0x30, 0x32, 0x34 }, { 14 } },
        { { 0x20, 0x30, 0x32, 0x34 }, { 2 } },       { { 0x20, 0x30, 0x24, 0x34 }, {} },
    };
    const auto &a = algs[ch.alg];
    const float box = ImFloor(em(.8f)), dx = box + em(.4f), dy = em(.56f);
    const ImVec2 size(dx * 3 + box, dy * 4 + box);
    ImGui::SetCursorPosX(ImGui::GetCursorPosX() + ImGui::GetContentRegionAvail().x - size.x);
    const ImVec2 o = ImGui::GetCursorScreenPos();
    ImDrawList *dl = ImGui::GetWindowDrawList();
    auto at = [&](int i) { return ImFloor(o + ImVec2((a.at[i] >> 4) * dx, (a.at[i] & 15) * dy)); };
    const ImVec2 out(box, box / 2), in(0, box / 2);
    for (int i = 0; i < 4; i++) for (int j = i + 1; j < 4; j++) if (a.to[i] >> j & 1) dl->AddLine(at(i) + out, at(j) + in, ImGui::GetColorU32(dim));
    for (int i = 0; i < 4; i++) {
        const char digit[] = { (char)('1' + i), 0 };
        const float px = em(.72f);
        const ImVec2 p = at(i);
        dl->AddRectFilled(p, p + ImVec2(box, box), ImGui::GetColorU32(ch.op[i].on ? orchid : a.to[i] ? key : lit));
        dl->AddText(mono, px, p + (ImVec2(box, box) - mono->CalcTextSizeA(px, FLT_MAX, 0, digit)) * .5f, IM_COL32_WHITE, digit);
    }
    ImGui::Dummy(size);
}

static void operators(const FmChannel &ch) {
    ImGui::PushFont(mono, 0);
    ImGui::PushStyleVarY(ImGuiStyleVar_ItemSpacing, 1);
    ImGui::TextColored(dim, "   TL AR DR SR SL RR KS AM ML DT SG");
    for (int i = 0; i < 4; i++) {
        const FmOp &o = ch.op[i];
        char mul[3] = ".5", ssg[2] = "-";
        if (o.multi > 1) SDL_snprintf(mul, sizeof mul, "%d", o.multi / 2);
        if (o.ssg & 8) ssg[0] = '0' + (o.ssg & 7);
        const ImVec2 p = ImGui::GetCursorScreenPos();
        const float width = ImGui::GetContentRegionAvail().x;
        ImGui::GetWindowDrawList()->AddRectFilled(p, p + ImVec2(width * o.level, ImGui::GetTextLineHeight()), ImGui::GetColorU32(key));
        ImGui::TextColored(o.on ? orchid : dim, "%d", i + 1);
        ImGui::SameLine(0, 0);
        ImGui::Text(" %3d %2d %2d %2d %2d %2d %2d %2s %2s %2d %2s", o.tl, o.ar, o.dr, o.sr, o.sl, o.rr, o.ks, o.am ? "on" : "-", mul, o.dt & 4 ? -(o.dt & 3) : o.dt, ssg);
    }
    ImGui::PopStyleVar();
    ImGui::PopFont();
}

static void mono_text(const char *fmt, ...) IM_FMTARGS(1);
static void mono_text(const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    ImGui::PushFont(mono, 0);
    ImGui::TextV(fmt, args);
    ImGui::PopFont();
    va_end(args);
}

static void hertz(float hz) { mono_text("%-4s%7.1f Hz", note(hz).s, hz); }

static void fact(const char *name, const char *value) {
    ImGui::TextColored(dim, "%s", name);
    ImGui::SameLine(0, em(.3f));
    ImGui::TextUnformatted(value);
    ImGui::SameLine();
}

static void fact(const char *name, int value) {
    const char s[] = { (char)('0' + value), 0 };
    fact(name, s);
}

static void fm_channel(const Fm &fm, int i) {
    const FmChannel &ch = fm.ch[i];
    ImGui::BeginGroup();
    listen(i);
    ImGui::AlignTextToFramePadding();
    hertz(ch.op[3].hz);
    fact("FB", ch.fb);
    fact("AM", ch.ams);
    fact("PM", ch.pms);
    fact("Out", ch.left ? ch.right ? "LR" : "L" : ch.right ? "R" : "-");
    ImGui::EndGroup();
    ImGui::SameLine();
    algorithm(ch);
    operators(ch);
    if (i == 2 && fm.mode3) for (int n = 0; n < 4; n++) mono_text("%d %-4s%7.1f Hz", n + 1, note(ch.op[n].hz).s, ch.op[n].hz);
    ImGui::Dummy(ImVec2(0, em(.3f)));
}

static void fm_timer(const char *name, const FmTimer &t) {
    label(name);
    if (t.on) mono_text("%.2f ms", t.ms); else ImGui::TextColored(dim, "Off");
    if (t.flag) { ImGui::SameLine(); ImGui::TextColored(orchid, "Overflow"); }
}

static void fm_common(const Fm &fm) {
    static const char *const modes[] = { "Normal", "Special", "Special, CSM", "Special" };
    listen(6);
    ImGui::AlignTextToFramePadding();
    if (fm.dac_on) hex("$%02X", fm.dac); else ImGui::TextColored(dim, "Off");
    label("LFO");
    if (fm.lfo) mono_text("%.2f Hz", fm.lfo); else ImGui::TextColored(dim, "Off");
    fm_timer("Timer A", fm.timer[0]);
    fm_timer("Timer B", fm.timer[1]);
    label("Channel 3");
    ImGui::TextUnformatted(modes[fm.mode3]);
}

void sound_fm() {
    const Fm fm = sound_fm_state();
    const int columns = ImMax(1, (int)(ImGui::GetContentRegionAvail().x / em(17)));
    ImGui::PushStyleVarX(ImGuiStyleVar_CellPadding, em(.7f));
    const bool open = ImGui::BeginTable("fm", columns);
    ImGui::PopStyleVar();
    if (!open) return;
    for (int i = 0; i < 6; i++) {
        ImGui::TableNextColumn();
        fm_channel(fm, i);
    }
    ImGui::TableNextColumn();
    fm_common(fm);
    ImGui::EndTable();
}

void sound_psg() {
    const Psg psg = sound_psg_state();
    for (int i = 0; i < 4; i++) {
        listen(7 + i);
        ImGui::BeginGroup();
        ImGui::AlignTextToFramePadding();
        if (i < 3) {
            const Note n = note(psg.hz[i]);
            mono_text(*n.s ? "$%03X %8.1f Hz  %s %+03d" : "$%03X %8.1f Hz", psg.period[i], psg.hz[i], n.s, n.cents);
        } else {
            ImGui::TextUnformatted(psg.noise & 4 ? "White" : "Periodic");
            ImGui::SameLine();
            if ((psg.noise & 3) == 3) ImGui::TextUnformatted("from PSG 3"); else mono_text("%.1f Hz", psg.hz[3]);
        }
        // one block per volume step of 2 db
        const ImVec2 p = ImGui::GetCursorScreenPos(), size(ImGui::GetContentRegionAvail().x, em(.35f));
        const float step = ImFloor(size.x / 15);
        for (int v = 0; v < 15; v++) {
            const ImVec4 &col = v >= psg.volume[i] ? key : muted(7 + i) ? dim : orchid;
            ImGui::GetWindowDrawList()->AddRectFilled(p + ImVec2(v * step, 0), p + ImVec2((v + 1) * step - 1, size.y), ImGui::GetColorU32(col));
        }
        ImGui::Dummy(size);
        ImGui::EndGroup();
    }
}

void sound_scope() {
    const ImVec2 room = ImGui::GetContentRegionAvail();
    const float gap = 4;
    const int columns = ImClamp((int)(room.x / em(10)), 1, 4), rows = TRACES / columns;
    const ImVec2 size = ImFloor(ImVec2((room.x - gap * (columns - 1)) / columns, ImMax((room.y - gap * (rows - 1)) / rows, em(3))));
    ImDrawList *dl = ImGui::GetWindowDrawList();
    ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(gap, gap));
    for (int i = 0; i < TRACES; i++) {
        if (i % columns) ImGui::SameLine();
        const ImVec2 p = ImGui::GetCursorScreenPos();
        ImGui::Dummy(size);
        if (!ImGui::IsItemVisible()) continue;
        float wave[TRACE_POINTS];
        ImVec2 line[TRACE_POINTS];
        sound_trace(i, wave);
        for (int n = 0; n < TRACE_POINTS; n++) line[n] = p + ImVec2(size.x * n / (TRACE_POINTS - 1), size.y * (.5f - .42f * wave[n]));
        dl->AddRectFilled(p, p + size, IM_COL32(20, 21, 26, 255));
        dl->AddPolyline(line, TRACE_POINTS, ImGui::GetColorU32(muted(i) ? dim : orchid), 1.f);
        dl->AddText(p + ImVec2(em(.4f), em(.15f)), ImGui::GetColorU32(dim), names[i]);
    }
    ImGui::PopStyleVar();
}
