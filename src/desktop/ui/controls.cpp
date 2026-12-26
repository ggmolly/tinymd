// controls dialog
#include "kit.h"

enum { up, down, left, right, b, c, a, start, z, y, x, mode };
static int binding = -1;

// true when the event was used to change a key
bool controls_event(const SDL_Event *e) {
    if (binding < 0 || e->type != SDL_EVENT_KEY_DOWN) return false;
    const SDL_Scancode k = e->key.scancode;
    if (k != SDL_SCANCODE_ESCAPE && k < 256) {
        // two buttons never share a key: the other one takes the old key
        for (Uint8 &other : cfg.controls.keys) if (other == k) other = cfg.controls.keys[binding];
        cfg.controls.keys[binding] = (Uint8)k;
        changed();
    }
    binding = -1;
    return true;
}

bool controls_waiting() { return binding >= 0; }

void controls_stop() { binding = -1; }

struct Spot { float x, y, w, h; const char *name, *text; };
static const Spot spots[12] = {
    { 66, 46, 20, 18, "Up", "" }, { 66, 82, 20, 18, "Down", "" }, { 48, 64, 18, 20, "Left", "" }, { 84, 64, 18, 20, "Right", "" },
    { 222, 76, 25, 25, "B", "B" }, { 250, 64, 25, 25, "C", "C" }, { 194, 86, 25, 25, "A", "A" }, { 143, 44, 34, 13, "Start", "Start" },
    { 239, 34, 18, 18, "Z", "Z" }, { 213, 45, 18, 18, "Y", "Y" }, { 187, 56, 18, 18, "X", "X" }, { 143, 70, 34, 13, "Mode", "Mode" },
};

static bool has(int i) { return cfg.controls.ports[0] == 2 || i < z; }

static void pad(float width) {
    static int hot = -1;
    const Uint16 held = controls_held();
    const float s = width / 300;
    const ImVec2 o = ImGui::GetCursorScreenPos();
    ImDrawList *dl = ImGui::GetWindowDrawList();
    auto at = [&](float px, float py) { return ImVec2(o.x + px * s, o.y + py * s); };
    dl->PathArcTo(at(66, 64), 58 * s, IM_PI * .35f, IM_PI * 1.5f);
    dl->PathArcTo(at(234, 64), 58 * s, -IM_PI * .5f, IM_PI * .65f);
    dl->PathBezierCubicCurveTo(at(176.5f, 99.8f), at(123.5f, 99.8f), at(92.3f, 115.7f));
    dl->PathFillConcave(IM_COL32(20, 21, 26, 255));
    dl->AddCircleFilled(at(66, 64), 38 * s, ImGui::GetColorU32(plastic));
    dl->AddRectFilled(at(57, 55), at(75, 73), ImGui::GetColorU32(key));
    int over = -1;
    for (int i = 0; i < 12; i++) if (has(i)) {
        const Spot &p = spots[i];
        const ImVec2 p0 = at(p.x - p.w / 2, p.y - p.h / 2), p1 = at(p.x + p.w / 2, p.y + p.h / 2);
        ImGui::SetCursorScreenPos(p0);
        ImGui::PushID(i);
        if (ImGui::InvisibleButton("##spot", p1 - p0, ImGuiButtonFlags_MouseButtonLeft)) binding = i;
        ImGui::PopID();
        if (ImGui::IsItemHovered()) over = i;
        const bool on = held >> i & 1;
        const ImU32 col = ImGui::GetColorU32(on || binding == i ? orchid : hot == i ? lit : key);
        dl->AddRectFilled(p0, p1, col, i < 4 ? 3 * s : p.h * s / 2);
        const float size = (p.h < 14 ? 10 : p.h < 20 ? 12 : 16) * s;
        const ImVec2 t = ImGui::GetFont()->CalcTextSizeA(size, FLT_MAX, 0, p.text);
        dl->AddText(nullptr, size, at(p.x, p.y) - t * .5f, IM_COL32_WHITE, p.text);
    }
    hot = over;
    ImGui::SetCursorScreenPos(o);
    ImGui::Dummy(ImVec2(width, 126 * s));
    static const int order[12] = { up, a, down, b, left, c, right, x, start, y, mode, z };
    if (ImGui::BeginTable("keys", 4)) {
        for (int i = 0; i < 4; i++) ImGui::TableSetupColumn("", i & 1 ? ImGuiTableColumnFlags_WidthStretch : ImGuiTableColumnFlags_WidthFixed);
        for (int i : order) {
            ImGui::BeginDisabled(!has(i));
            ImGui::TableNextColumn();
            ImGui::AlignTextToFramePadding();
            ImGui::TextUnformatted(spots[i].name);
            ImGui::TableNextColumn();
            ImGui::PushID(i);
            const bool waiting = binding == i;
            if (waiting) ImGui::PushStyleColor(ImGuiCol_Button, orchid);
            if (ImGui::Button(waiting ? "Press key" : SDL_GetScancodeName((SDL_Scancode)cfg.controls.keys[i]), ImVec2(-FLT_MIN, 0))) binding = i;
            if (waiting) ImGui::PopStyleColor();
            if (ImGui::IsItemHovered()) hot = i;
            ImGui::PopID();
            ImGui::EndDisabled();
        }
        ImGui::EndTable();
    }
}

void controls() {
    bool six = cfg.controls.ports[0] == 2;
    choice("Pad", &six, "3-button", "6-button");
    cfg.controls.ports[0] = cfg.controls.ports[1] = six ? 2 : 1;
    pad(ImGui::GetContentRegionAvail().x);
    ImGui::PushStyleColor(ImGuiCol_Text, dim);
    ImGui::TextWrapped("Click a button, then press its new key.");
    ImGui::PopStyleColor();
}
