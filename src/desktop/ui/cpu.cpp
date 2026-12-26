// processor panels
#include "kit.h"

void cpu_68000() {
    const Regs r = cpu_regs();
    if (ImGui::BeginTable("regs", 4, ImGuiTableFlags_SizingFixedFit)) {
        for (int i = 0; i < 8; i++) {
            ImGui::TableNextColumn(); ImGui::TextColored(dim, "D%d", i);
            ImGui::TableNextColumn(); hex("%08X", r.d[i]);
            ImGui::TableNextColumn(); ImGui::TextColored(dim, "A%d", i);
            ImGui::TableNextColumn(); hex("%08X", r.a[i]);
        }
        ImGui::TableNextColumn(); ImGui::TextColored(dim, "PC");
        ImGui::TableNextColumn(); hex("%08X", r.pc);
        ImGui::TableNextColumn(); ImGui::TextColored(dim, "SR");
        ImGui::TableNextColumn(); hex("%04X", r.sr);
        ImGui::EndTable();
    }
    for (int i = 4; i >= 0; i--) {
        ImGui::TextColored(r.sr >> i & 1 ? orchid : lit, "%c", "CVZNX"[i]);
        ImGui::SameLine();
    }
    ImGui::NewLine();
}

void show_code(int space, Uint32) { open_panel(space == SPACE_Z80 ? PANEL_Z80 : PANEL_68000); }

void cpu_z80() {}
void cpu_breaks() {}
void cpu_calls() {}
void cpu_trace() {}
void cpu_profiler() {}
