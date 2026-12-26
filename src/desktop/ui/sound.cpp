// sound settings and panels
#include "kit.h"

void sound_settings() {
    label("Volume");
    ImGui::SetNextItemWidth(-FLT_MIN);
    int volume = cfg.volume;
    if (ImGui::SliderInt("##volume", &volume, 0, 10)) { cfg.volume = volume; changed(); }
}

void sound_fm() {}
void sound_psg() {}
void sound_scope() {}
