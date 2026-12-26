#pragma once

typedef struct {
    bool ym3438, lowpass;
    Uint8 fm, psg; // volumes in percent
    Sint8 eq[3]; // db for the low, middle and high band
} Sound;

// the raw registers of an operator, except multi: twice the factor
typedef struct {
    Uint8 multi, dt, tl, ar, ks, dr, sr, sl, rr, ssg;
    bool am, on;
    float level, hz; // what is left after the envelope and tl: 1 is full, 0 is 96 db lower
} FmOp;

typedef struct {
    Uint8 alg, fb, ams, pms;
    bool left, right;
    FmOp op[4];
} FmChannel;

typedef struct {
    bool on, flag;
    float ms;
} FmTimer;

typedef struct {
    FmChannel ch[6];
    FmTimer timer[2];
    float lfo; // hz, 0 when off
    Uint8 mode3, dac; // mode of channel 3: 0 normal, 2 csm, 1 and 3 special
    bool dac_on;
} Fm;

typedef struct {
    Uint16 period[3];
    Uint8 volume[4], noise;
    float hz[4];
} Psg;

// fm 1 to 6, dac, tones 1 to 3, noise, then the mix that can't be muted
enum { TRACES = 12, TRACE_POINTS = 800 };

// zig side
extern const Sound sound_defaults;
extern Uint16 sound_mute;
void sound_set_mute(Uint16 mask);
Fm sound_fm_state(void);
Psg sound_psg_state(void);
void sound_trace(int channel, float *out);
