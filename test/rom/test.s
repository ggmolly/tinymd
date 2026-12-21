| tinymd hardware accuracy test rom (gnu as, -m68000 --register-prefix-optional)
| results: 'TMDT' at $ff0000 (written last), u16 count, u16 failures, then 16 byte entries
| { u32 name ptr, u32 got, u32 expected, u8 status 1 pass 2 fail 3 skip, 3 pad }
| timing tests run on ntsc and pal, expected values come from hardware docs (cited inline)

	.equ VDATA, 0xC00000
	.equ VCTRL, 0xC00004
	.equ HVC, 0xC00008
	.equ RES, 0xFF0000
	.equ LJ, 0xFF0F00		| hv linearisation: first h after the jump
	.equ LS, 0xFF0F02		| amount removed from h after the jump
	.equ LV, 0xFF0F04		| h where the v counter increments
	.equ LM, 0xFF0F06		| h values per line
	.equ HCNT, 0xFF0F08
	.equ VINTHV, 0xFF0F0A
	.equ AECONT, 0xFF0F0C
	.equ AEF, 0xFF0F10
	.equ FILLST, 0xFF0F20
	.equ PALF, 0xFF0F30		| nonzero on a pal console
	.equ HINTHV, 0xFF0F32
	.equ BUF, 0xFF2000
	.equ Z80RAM, 0xA00000
	.equ BUSREQ, 0xA11100
	.equ Z80RST, 0xA11200
	.equ YM, 0xA04000
	.equ PAD, 0xA10003
	.equ PADC, 0xA10009
	.equ VRAMW, 0x40000000
	.equ CRAMW, 0xC0000000
	.equ VSRAMW, 0x40000010
	.equ VRAMR, 0x00000000
	.equ CRAMR, 0x00000020
	.equ VSRAMR, 0x00000010

	.macro SETV base, a
	move.l #(\base+((\a&0x3fff)<<16)+(\a>>14)),(a6)
	.endm

	.macro WAITV v
9:	cmpi.b #\v,(a4)
	bne.s 9b
	.endm

| a vram read of two words at \a -> d0 = first << 16 | second
	.macro VRD2 a
	SETV VRAMR, \a
	move.w (a5),d0
	swap d0
	move.w (a5),d0
	.endm

| \fn moves \bytes from line 0 on -> checks the bytes per line
	.macro RATE name, fn, bytes, exp, tol
	lea \fn(pc),a0
	move.w #\bytes,d3
	bsr rate
	move.l #\exp,d1
	CHECK "\name", \tol
	.endm

| word read of \addr with a nop prefetched right behind it
	.macro OPENBUS name, addr, exp
	lea \addr,a0
	bsr obus
	move.l #\exp,d1
	CHECK "\name", 0
	.endm

| 68k->vram dma of \words started right after line 40 begins -> lines until the 68k runs again
	.macro DMALINES name, words, exp
	move.w #0x8154,(a6)
	move.l #(0x93009400+((\words&0xFF)<<16)+(\words>>8)),(a6)
	bsr dmarom
	WAITV 0x3F
	WAITV 0x40
	bsr dmav
	moveq #0,d0
	move.b (a4),d0
	subi.b #0x40,d0
	move.w #0x8104,(a6)
	moveq #\exp,d1
	CHECK "\name", 0
	.endm

| d0 = got, d1 = expected, passes when |got - expected| <= tol
	.macro CHECK name, tol=0
	.pushsection .rodata
str\@:	.asciz "\name"
	.popsection
	lea str\@,a0
	move.l #\tol,d2
	bsr report
	.endm

| 64 copies of body against 64 copies of base, both after the same prologue
	.macro TIMED name, exp, tol, pro, body, base
	lea ta\@,a0
	lea tb\@,a1
	bsr cyc64
	move.l #\exp,d1
	CHECK "\name", \tol
	bra.w te\@
ta\@:	\pro
	.rept 64
	\body
	.endr
	rts
tb\@:	\pro
	.rept 64
	\base
	.endr
	rts
te\@:
	.endm

| ym2612 register write after the busy flag clears, a0 = YM
	.macro YMW r, v
8:	btst #7,(a0)
	bne.s 8b
	move.b #\r,(a0)
	move.b #\v,1(a0)
	.endm

	.text
	.long 0x00FFFF00, start, hang, aerr
	.rept 24
	.long hang
	.endr
	.long hint, hang, vint, hang, trap0
	.rept 31
	.long hang
	.endr

	.ascii "SEGA MEGA DRIVE (C)TMD  2026.DEC"
	.ascii "TINYMD HARDWARE ACCURACY TEST"
	.org 0x150, 0x20
	.ascii "TINYMD HARDWARE ACCURACY TEST"
	.org 0x180, 0x20
	.ascii "GM 00000000-00"
	.word 0
	.ascii "J6"
	.org 0x1A0, 0x20
	.long 0, 0, 0xFF0000, 0xFFFFFF
	.org 0x1F0, 0x20
	.ascii "JUE"
	.org 0x200, 0x20

start:
	move.w #0x2700,sr
	move.b 0xA10001,d0
	andi.b #0x0F,d0
	beq.s 1f
	move.l #0x53454741,0xA14000	| tmss: 'SEGA'
1:	lea VDATA,a5
	lea VCTRL,a6
	lea HVC,a4
	tst.w (a6)
	lea RES,a0
	move.w #0xFF00/4-1,d0
2:	clr.l (a0)+
	dbf d0,2b
	btst #6,0xA10001
	sne PALF
	lea vdpinit(pc),a0
	moveq #(vdpinit_end-vdpinit)/2-1,d0
3:	move.w (a0)+,(a6)
	dbf d0,3b
	moveq #0,d1
	SETV VRAMW, 0
	move.w #0x7FFF,d0
4:	move.w d1,(a5)
	dbf d0,4b
	SETV CRAMW, 0
	moveq #63,d0
5:	move.w d1,(a5)
	dbf d0,5b
	SETV VSRAMW, 0
	moveq #39,d0
6:	move.w d1,(a5)
	dbf d0,6b
	move.l #0x9FBFDFFF,d0		| mute the psg
	moveq #3,d1
7:	rol.l #8,d0
	move.b d0,0xC00011
	dbf d1,7b
	lea z80halt(pc),a0
	moveq #1,d0
	bsr z80load
	bsr cputests
	bsr vdptests
	bsr bustests
	move.l #0x544D4454,RES		| 'TMDT' last: the table is complete
	bra results

vdpinit:
	.word 0x8004, 0x8104, 0x8230, 0x832C, 0x8407, 0x8578, 0x8700, 0x8A00
	.word 0x8B00, 0x8C81, 0x8D3F, 0x8F02, 0x9001, 0x9100, 0x9200
vdpinit_end:

hang:	bra.s hang
trap0:	rte
hint:	move.w (a4),HINTHV
	addq.w #1,HCNT
	rte
vint:	move.w (a4),VINTHV
	rte
| saves the group 0 frame (ssw, address, ir, sr, pc) and resumes at AECONT
aerr:	move.l (sp),AEF
	move.l 4(sp),AEF+4
	move.l 8(sp),AEF+8
	move.w 12(sp),AEF+12
	lea 14(sp),sp
	move.l AECONT,-(sp)
	rts

| a0 = name, d0 = got, d1 = expected, d2 = tolerance
report:
	movem.l d3/a1,-(sp)
	lea RES+4,a1
	move.w (a1),d3
	addq.w #1,(a1)
	lsl.w #4,d3
	lea RES+8,a1
	adda.w d3,a1
	move.l a0,(a1)+
	move.l d0,(a1)+
	move.l d1,(a1)+
	move.l d0,d3
	sub.l d1,d3
	bpl.s 1f
	neg.l d3
1:	cmp.l d2,d3
	bls.s 2f
	move.b #2,(a1)
	addq.w #1,RES+6
	bra.s 3f
2:	move.b #1,(a1)
3:	movem.l (sp)+,d3/a1
	rts

h32:	move.w #0x8C00,(a6)
	move.l #0x00E90055,LJ		| h32: 00-93 then e9-ff, v increments at h=85
	move.l #0x008500AB,LV
	rts
h40:	move.w #0x8C81,(a6)
	move.l #0x00E4002D,LJ		| h40: 00-b6 then e4-ff, v increments at h=a5
	move.l #0x00A500D3,LV
	rts

| d0.w = hv counter -> d0.l = v * LM + h distance from the v increment point
lin:	moveq #0,d1
	move.b d0,d1
	cmp.w LJ,d1
	bcs.s 1f
	sub.w LS,d1
1:	sub.w LV,d1
	bpl.s 2f
	add.w LM,d1
2:	lsr.w #8,d0
	mulu LM,d0
	add.l d1,d0
	rts

| runs (a0) from the start of line 0 -> d0.l = elapsed hv counter units
timeit:
	move.w #0x2700,sr
	bsr frame0
	move.w (a4),d0
	move.l d0,-(sp)
	jsr (a0)
	move.w (a4),d0
	bsr lin
	move.l (sp),d1
	move.l d0,(sp)
	move.w d1,d0
	bsr lin
	move.l (sp)+,d1
	sub.l d0,d1
	move.l d1,d0
	rts

| waits for line 0; pal counts 00-ff, 00-02, ca-ff, so it first waits for the 02>ca jump
frame0:	tst.b PALF
	beq.s 3f
1:	WAITV 0x02
2:	cmpi.b #0x02,(a4)
	beq.s 2b
	cmpi.b #0xCA,(a4)
	bne.s 1b
3:	cmpi.b #0xFF,(a4)
	bne.s 3b
4:	tst.b (a4)
	bne.s 4b
	rts

| a0 = 64 tested instructions, a1 = 64 baselines -> d0 = cycles per instruction (h32)
cyc64:
	move.l a1,-(sp)
	bsr timeit
	move.l (sp),a0
	move.l d0,(sp)
	bsr timeit
	move.l (sp)+,d1
	sub.l d0,d1
	mulu #20,d1			| one h32 unit is 20 mclk
	addi.l #224,d1
	divu #448,d1			| 7 mclk per cycle, 64 instructions
	moveq #0,d0
	move.w d1,d0
	rts

| d0 = hv units -> d0 = 68000 cycles (h32)
u2cyc:	mulu #20,d0
	addq.l #3,d0
	divu #7,d0
	andi.l #0xFFFF,d0
	rts

| a0 = routine, d3 = bytes moved -> d0 = bytes per line
rate:	bsr timeit
	move.l d0,d1
	move.w LM,d0
	mulu d3,d0
	move.l d1,d2
	lsr.l #1,d2
	add.l d2,d0
	divu d1,d0
	andi.l #0xFFFF,d0
	rts

| a0 = z80 code, d0 = length - 1
z80load:
	move.w #0x100,Z80RST		| busack never comes while the z80 is held in reset
	bsr zreq
	lea Z80RAM,a1
1:	move.b (a0)+,(a1)+
	dbf d0,1b
	move.w #0,Z80RST
	bsr zrel
	moveq #15,d0
2:	dbf d0,2b
	move.w #0x100,Z80RST
	rts
zreq:	move.w #0x100,BUSREQ
1:	btst #0,BUSREQ
	bne.s 1b
	rts
zrel:	move.w #0,BUSREQ
	rts

| waits 40 lines (~2.5 ms), or d7 + 1 lines from wlines
wait40:	moveq #39,d7
wlines:
1:	move.b (a4),d0
2:	cmp.b (a4),d0
	beq.s 2b
	dbf d7,1b
	rts

cputests:
	bsr h32
	move.w #0x8104,(a6)
| cycle counts: m68000 user manual section 8, mulu/muls 38+2n (yacht.txt)
	TIMED "MULU #0", 38, 1, "moveq #0,d1", "mulu d1,d0", ""
	TIMED "MULU #FFFF", 70, 2, "move.w #0xFFFF,d1", "mulu d1,d0", ""
	TIMED "MULS #0", 38, 1, "moveq #0,d1", "muls d1,d0", ""
	TIMED "MULS #5555", 70, 2, "move.w #0x5555,d1", "muls d1,d0", ""
| divide timings: jorge cwik, exact cycle counts for divu/divs (verified on hardware)
	TIMED "DIVU 0/1", 136, 3, "moveq #0,d3; moveq #1,d1", "move.l d3,d0; divu d1,d0", "move.l d3,d0"
	TIMED "DIVU FFFE0000/FFFF", 76, 2, "move.l #0xFFFE0000,d3; move.w #0xFFFF,d1", "move.l d3,d0; divu d1,d0", "move.l d3,d0"
	TIMED "DIVU OVERFLOW", 10, 1, "move.l #0xFFFF0000,d3; moveq #1,d1", "move.l d3,d0; divu d1,d0", "move.l d3,d0"
	TIMED "DIVS 100000/7", 132, 3, "move.l #100000,d3; moveq #7,d1", "move.l d3,d0; divs d1,d0", "move.l d3,d0"
	TIMED "DIVS -100000/7", 138, 3, "move.l #-100000,d3; moveq #7,d1", "move.l d3,d0; divs d1,d0", "move.l d3,d0"
	TIMED "DIVS OVERFLOW", 16, 1, "move.l #0x7FFFFFFF,d3; moveq #1,d1", "move.l d3,d0; divs d1,d0", "move.l d3,d0"
| branches, dbcc, scc: m68000 user manual table 8-11/8-12
	TIMED "DBF TAKEN", 10, 1, "", "moveq #1,d1; dbf d1,.+4", "moveq #1,d1"
	TIMED "DBF EXPIRED", 14, 1, "", "moveq #0,d1; dbf d1,.+4", "moveq #0,d1"
	TIMED "BRA.S", 10, 1, "", "bra.s .+4; nop", ""
	TIMED "BNE.S NOT TAKEN", 8, 1, "cmp.w d0,d0", "bne.s .+4; nop", "nop"
	TIMED "BNE.W NOT TAKEN", 12, 1, "cmp.w d0,d0", "bne.w .+6; nop", "nop"
	TIMED "ST D0", 6, 1, "", "st d0", ""
	TIMED "SF D0", 4, 1, "", "sf d0", ""
| movem 12+8n / 8+8n, shifts 8+2n (count mod 64), trap 34 + rte 20
	TIMED "MOVEM.L (A0),8R", 76, 2, "lea 0xFF2000,a0", "movem.l (a0),d0-d7", ""
	TIMED "MOVEM.L 8R,-(A0)", 72, 2, "lea 0xFF2100,a2", "move.l a2,a0; movem.l d0-d7,-(a0)", "move.l a2,a0"
	TIMED "LSL.L #8", 24, 1, "", "lsl.l #8,d0", ""
	TIMED "ASL.L D1=63", 134, 3, "moveq #63,d1", "asl.l d1,d0", ""
	TIMED "TRAP+RTE", 54, 2, "", "trap #0", ""
	TIMED "MOVE.L (A0)+,(A1)+", 20, 1, "lea 0xFF2000,a0; lea 0xFF3000,a1", "move.l (a0)+,(a1)+", ""
	TIMED "ABCD -(A0),-(A1)", 18, 1, "lea 0xFF2100,a0; lea 0xFF3100,a1", "abcd -(a0),-(a1)", ""
	TIMED "MOVE.W ABS.L,D0", 16, 1, "", "move.w 0xFF2000,d0", ""
	TIMED "EXG D0,D1", 6, 1, "", "exg d0,d1", ""
	TIMED "CLR.L D0", 6, 1, "", "clr.l d0", ""
| dram refresh steals ~2 cycles every 128 (blastem notes, measured on hardware)
	lea rloop(pc),a0
	bsr timeit
	move.l d0,-(sp)
	lea rnone(pc),a0
	bsr timeit
	move.l (sp)+,d1
	sub.l d0,d1
	mulu #1000,d1
	addi.l #14492,d1
	divu #28984,d1			| 82812 nominal cycles in h32 units
	moveq #0,d0
	move.w d1,d0
	move.l #1016,d1
	CHECK "REFRESH PERMILLE", 6
| tas write cycle never reaches memory on the mega drive (gargoyles, sega docs)
	lea 0xFF1000,a0
	clr.b (a0)
	tas (a0)
	moveq #0,d0
	move.b (a0),d0
	moveq #0,d1
	CHECK "TAS WRITE LOST", 0
| address error frame: m68000 user manual 6.3.9; i/n reads 0 for data accesses on real
| silicon (microcode-derived tomharte/singlestep frames), not 1 as the manual says
	lea 1f(pc),a0
	move.l a0,AECONT
	move.w 0xFF1001,d0
1:	moveq #0x1F,d0
	and.w AEF,d0
	moveq #0x15,d1
	CHECK "ADDRERR READ SSW", 0
	move.l AEF+2,d0
	andi.l #0xFFFFFF,d0
	move.l #0xFF1001,d1
	CHECK "ADDRERR ADDRESS", 0
	moveq #0,d0
	move.w AEF+6,d0
	move.l #0x3039,d1
	CHECK "ADDRERR IR", 0
	lea 2f(pc),a0
	move.l a0,AECONT
	move.w d0,0xFF1001
2:	moveq #0x1F,d0
	and.w AEF,d0
	moveq #0x05,d1
	CHECK "ADDRERR WRITE SSW", 0
	rts
rloop:	move.w #599,d7
1:	.rept 32
	nop
	.endr
	dbf d7,1b
rnone:	rts

| samples the hv counter 12000 times, 12 cycles apart (with a dbf every 16)
hvsample:
	moveq #1,d7			| let a h32/h40 switch settle
	bsr wlines
	lea BUF,a0
	move.w #749,d7
1:	.rept 16
	move.w (a4),(a0)+
	.endr
	dbf d7,1b
| -> d2 = last h before the jump << 8 | first h after it, d4 = lowest h seen with a new v
	lea BUF,a0
	moveq #0,d2
	move.w #0xFF,d3
	move.w #0xFF,d4
	move.w (a0)+,d5
	move.w #11998,d7
2:	move.w (a0)+,d0
	moveq #0,d1
	move.b d0,d1
	move.w d0,d6
	eor.w d5,d6
	lsr.w #8,d6
	beq.s 3f
	cmp.w d4,d1
	bcc.s 3f
	move.w d1,d4
3:	move.w d0,d5
	cmpi.b #0xE0,d1
	bcc.s 4f
	cmpi.b #0x80,d1
	bcs.s 5f
	cmp.w d2,d1
	bls.s 5f
	move.w d1,d2
	bra.s 5f
4:	cmp.w d3,d1
	bcc.s 5f
	move.w d1,d3
5:	dbf d7,2b
	lsl.w #8,d2
	or.w d3,d2
	rts

| status/hv pairs 12 cycles apart -> d4 = lowest h read after hblank rose, d5 = after it fell
hbsample:
	moveq #1,d7
	bsr wlines
	lea BUF,a0
	move.w #749,d7
1:	.rept 8
	move.w (a6),(a0)+
	move.w (a4),(a0)+
	.endr
	dbf d7,1b
	lea BUF,a0
	move.w #0xFF,d4
	move.w #0xFF,d5
	move.w (a0),d3
	move.w #5998,d7
2:	move.w (a0)+,d0
	moveq #0,d1
	move.b 1(a0),d1
	addq.l #2,a0
	eor.w d0,d3
	btst #2,d3
	beq.s 4f
	btst #2,d0
	beq.s 3f
	cmp.w d4,d1
	bcc.s 4f
	move.w d1,d4
	bra.s 4f
3:	cmp.w d5,d1
	bcc.s 4f
	move.w d1,d5
4:	move.w d0,d3
	dbf d7,2b
	rts

vdptests:
| hv counter progression: nemesis, spritesmind "hv counter progression" thread
	bsr h40
	move.w #0x8104,(a6)
	bsr hvsample
	move.l d4,-(sp)
	move.l d2,d0
	move.l #0xB6E4,d1
	CHECK "H40 H JUMP B6>E4", 0
	move.l (sp)+,d0
	move.l #0xA5,d1
	CHECK "H40 V INC AT H", 0
	bsr h32
	bsr hvsample
	move.l d4,-(sp)
	move.l d2,d0
	move.l #0x93E9,d1
	CHECK "H32 H JUMP 93>E9", 0
	move.l (sp)+,d0
	move.l #0x85,d1
	CHECK "H32 V INC AT H", 0
| hblank set at b3 and cleared at 06 (h40, same thread); the hv read lands 84 mclk later,
| which crosses the half-width b6/e4 steps on the rising edge
	bsr h40
	move.w #0x8144,(a6)
	bsr hbsample
	move.l d5,-(sp)
	move.l d4,d0
	move.l #0xE6,d1
	CHECK "HBLANK SET (+84MCLK)", 1
	move.l (sp)+,d0
	moveq #0x0B,d1
	CHECK "HBLANK CLR (+84MCLK)", 1
| v counter: ntsc v28 runs 00-ea then e5-ff, pal v28 00-ff, 00-02, ca-ff
	moveq #0,d2
	moveq #0,d5
	move.b (a4),d5
	move.w #12000,d7
1:	move.b (a4),d0
	cmp.b d5,d0
	beq.s 2f
	move.b d5,d1
	addq.b #1,d1
	cmp.b d1,d0
	beq.s 2f
	move.b d5,d2
	lsl.w #8,d2
	move.b d0,d2
2:	move.b d0,d5
	dbf d7,1b
	move.l d2,d0
	move.l #0xEAE5,d1
	btst #6,0xA10001
	beq.s 3f
	move.w #0x02CA,d1
3:	CHECK "V28 V JUMP", 0
| vint at line e0 (genvdp 4.); a stale pending f flag may fire first, so take the second one
	move.w #0x8164,(a6)
	stop #0x2500
	stop #0x2500
	move.w #0x2700,sr
	move.w #0x8144,(a6)
	moveq #0,d0
	move.b VINTHV,d0
	move.l #0xE0,d1
	CHECK "VINT AT V=E0", 0
| f flag stays set when vint is disabled (nemesis, hv counter thread); the vint above
| was acked in this frame, so look at the next one
	WAITV 0x10
	WAITV 0xE2
	move.w (a6),d0
	andi.l #0x80,d0
	move.l #0x80,d1
	CHECK "F FLAG IN VBLANK", 0
	WAITV 0x40
	move.w (a6),d0
	andi.l #0x80,d0
	move.l #0x80,d1
	CHECK "F FLAG STICKY", 0
| vblank flag: forced when the display is off, set at v=e0, cleared at v=ff
	move.w #0x8104,(a6)
	WAITV 0x50
	moveq #8,d0
	and.w (a6),d0
	moveq #8,d1
	CHECK "VBLANK DISPLAY OFF", 0
	move.w #0x8144,(a6)
	WAITV 0x50
	moveq #8,d0
	and.w (a6),d0
	moveq #0,d1
	CHECK "VBLANK ACTIVE", 0
	WAITV 0xE0
	moveq #8,d0
	and.w (a6),d0
	moveq #8,d1
	CHECK "VBLANK AT V=E0", 0
	tst.b PALF
	beq.s 1f
	WAITV 0xCA			| pal: the first ff is line 255, still in vblank
1:	WAITV 0xFF
	moveq #8,d0
	and.w (a6),d0
	moveq #0,d1
	CHECK "VBLANK AT V=FF", 0
| hint counter: decremented on lines 0-224, reloaded on 225-261 and on expiry, not on write (genvdp)
	move.w #0x8A00,d0
	move.w d0,d1
	bsr hintrun
	move.l #225,d1
	CHECK "HINTS R10=0", 0
	move.w #0x8A01,d0
	move.w d0,d1
	bsr hintrun
	moveq #112,d1
	CHECK "HINTS R10=1", 0
	move.w #0x8AC8,d0
	move.w #0x8A00,d1
	bsr hintrun
	moveq #25,d1
	CHECK "HINT R10 NO RELOAD", 0
| fifo status bits (genvdp status register)
	move.w #0x8144,(a6)
	move.w #0x300,d0
	and.w (a6),d0
	move.l #0x200,d1
	CHECK "FIFO EMPTY IDLE", 0
	WAITV 0x40
	SETV VRAMW, 0x8000
	move.l d1,(a5)
	move.l d1,(a5)
	move.w d1,(a5)
	move.w #0x300,d0
	and.w (a6),d0
	move.l #0x100,d1
	CHECK "FIFO FULL 5 WRITES", 0
| dma transfer rates per line: genesis software manual (genvdp.txt table), cram 198 (mask of destiny)
	move.w #0x8114,(a6)
	move.l #0x93009420,(a6)
	bsr dmarom
	RATE "DMA VRAM H40 BLANK", dmav, 0x4000, 205, 2
	move.w #0x8154,(a6)
	move.l #0x93009404,(a6)
	bsr dmarom
	RATE "DMA VRAM H40 ACTIVE", dmav, 0x800, 18, 1
	move.w #0x8114,(a6)
	move.l #0x93009420,(a6)
	bsr dmarom
	RATE "DMA CRAM H40 BLANK", dmac, 0x2000, 198, 2
	bsr h32
	move.l #0x93009420,(a6)
	bsr dmarom
	RATE "DMA VRAM H32 BLANK", dmav, 0x4000, 167, 2
	move.w #0x8154,(a6)
	move.l #0x93009404,(a6)
	bsr dmarom
	RATE "DMA VRAM H32 ACTIVE", dmav, 0x800, 16, 1
	bsr h40
	move.w #0x8114,(a6)
	move.w #0x8F01,(a6)
	move.l #0x93009440,(a6)
	move.w #0x9780,(a6)
	RATE "FILL H40 BLANK", dmaf, 0x4000, 204, 2
	moveq #2,d0
	and.w FILLST,d0
	moveq #2,d1
	CHECK "DMA BUSY IN FILL", 0
	move.w #0x8154,(a6)
	move.w #0x8F01,(a6)
	move.l #0x93009408,(a6)
	move.w #0x9780,(a6)
	RATE "FILL H40 ACTIVE", dmaf, 0x800, 17, 1
	move.w #0x8114,(a6)
	move.w #0x8F01,(a6)
	move.l #0x93009420,(a6)
	move.l #0x95009600,(a6)
	move.w #0x97C0,(a6)
	RATE "COPY H40 BLANK", dmacp, 0x2000, 102, 2
	move.w #0x8F02,(a6)
	move.w #0x8104,(a6)
| fill writes the first word as is, then the high byte at address ^ 1 (exodus TestDMAFillDataPortWritesVRAM)
	move.w #0x8114,(a6)
	move.w #0x8F01,(a6)
	move.l #0x93089400,(a6)
	move.w #0x9780,(a6)
	move.l #0x40000082,(a6)
	move.w #0x1234,(a5)
	bsr dmawait
	VRD2 0x8000
	move.l #0x12341212,d1
	CHECK "FILL BYTE ORDER", 0
| vram copy byte addressing (exodus TestDMACopy cases 1 and 2)
	move.l #0x95009690,d5
	move.l #0x000000C2,d4
	bsr copytest
	move.l #0x1122F0AA,d1
	CHECK "COPY 9000>8000 9B", 0
	move.l #0x000100C2,d4
	bsr copytest
	move.l #0x220DAA77,d1
	CHECK "COPY 9000>8001 9B", 0
| odd vram addresses swap the bytes of a write (exodus TestVRAMByteswapping)
	SETV VRAMW, 0x8021
	move.w #0x1122,(a5)
	SETV VRAMR, 0x8020
	moveq #0,d0
	move.w (a5),d0
	move.l #0x2211,d1
	CHECK "VRAM ODD WRITE SWAP", 0
| byte writes to the data port are duplicated in both halves (gen-hw.txt)
	SETV VRAMW, 0x8010
	move.b #0xA5,(a5)
	SETV VRAMR, 0x8010
	moveq #0,d0
	move.w (a5),d0
	move.l #0xA5A5,d1
	CHECK "VDP BYTE WRITE DUP", 0
| cram/vsram reads fill unused bits from the next fifo slot, written 4 writes ago (nemesis);
| vsram is 11 bits wide (double resolution interlace scrolls with all 11)
	SETV VRAMW, 0x8000
	move.w #0xFFFF,(a5)
	SETV CRAMW, 0
	moveq #0,d1
	move.w d1,(a5)
	move.l d1,(a5)
	SETV CRAMR, 0
	moveq #0,d0
	move.w (a5),d0
	move.l #0xF111,d1
	CHECK "CRAM READ UNUSED BITS", 0
	SETV VRAMW, 0x8000
	move.w #0xFFFF,(a5)
	SETV VSRAMW, 0
	moveq #0,d1
	move.w d1,(a5)
	move.l d1,(a5)
	SETV VSRAMR, 0
	moveq #0,d0
	move.w (a5),d0
	move.l #0xF800,d1
	CHECK "VSRAM READ UNUSED BITS", 0
| a status read clears the control port write pending flag (exodus TestCPWritePendingReset)
	SETV VRAMW, 0x8000
	moveq #0,d1
	move.l d1,(a5)
	move.l d1,(a5)
	move.w #0x8F04,(a6)
	move.w #0x4002,(a6)
	tst.w (a6)
	move.w #0x8F02,(a6)		| register write now, not the second command word
	SETV VRAMW, 0x8000
	move.w #0xAAAA,(a5)
	move.w #0xBBBB,(a5)
	SETV VRAMR, 0x8002
	moveq #0,d0
	move.w (a5),d0
	move.l #0xBBBB,d1
	CHECK "PENDING CLR BY STATUS", 0
	move.w #0x8F04,(a6)
	move.w #0x4002,(a6)
	move.w #0x8F02,(a6)		| second command word: vram write at 8002
	move.w #0xCCCC,(a5)
	move.w #0x8F02,(a6)
	SETV VRAMR, 0x8002
	moveq #0,d0
	move.w (a5),d0
	move.l #0xCCCC,d1
	CHECK "PENDING 2ND WORD", 0
| sprites: 20 per line in h40, then the overflow flag; opaque overlap sets collision (genvdp)
	SETV VRAMW, 0x0020
	moveq #-1,d0
	moveq #7,d7
1:	move.l d0,(a5)
	dbf d7,1b
	SETV VRAMW, 0xF000
	moveq #1,d1
	move.w #128,d2
	moveq #20,d7
2:	move.w #0xE4,(a5)
	move.w d1,(a5)
	move.w #1,(a5)
	move.w d2,(a5)
	addq.w #1,d1
	addi.w #12,d2
	cmpi.w #21,d1
	bne.s 3f
	moveq #0,d1
3:	dbf d7,2b
	bsr spritestatus
	moveq #0x40,d1
	CHECK "SPRITE OVERFLOW", 0
	SETV VRAMW, 0xF000
	move.l #0x00E40001,(a5)
	move.l #0x000100C8,(a5)
	move.l #0x00E40000,(a5)
	move.l #0x000100CC,(a5)
	bsr spritestatus
	moveq #0x20,d1
	CHECK "SPRITE COLLISION", 0
	SETV VRAMW, 0xF000
	moveq #0,d0
	move.l d0,(a5)
	move.w #0x8104,(a6)
| interrupt latency: nemesis logic analyzer (vdp-internals thread) flags hint with the v increment
| (9-bit h 14a h40, 10a h32), so as v becomes r10, and vint at h 001; the 68000 then needs ~62
| cycles to the handler's read (ipl sync, nop end, 44 cycle exception + ~10 e clock autovector)
	bsr h40
	bsr intpos
	moveq #0,d0
	move.b HINTHV,d0
	moveq #0x3F,d1
	CHECK "HINT LINE R10=3F", 0
	moveq #0,d0
	move.b HINTHV+1,d0
	move.l #0xED,d1
	CHECK "HINT HANDLER H40", 3
	moveq #0,d0
	move.b VINTHV+1,d0
	moveq #0x1B,d1
	CHECK "VINT HANDLER H40", 3
	bsr h32
	bsr intpos
	moveq #0,d0
	move.b HINTHV+1,d0
	move.l #0xEF,d1
	CHECK "HINT HANDLER H32", 3
	moveq #0,d0
	move.b VINTHV+1,d0
	moveq #0x16,d1
	CHECK "VINT HANDLER H32", 3
| lines between two v counter jumps: 262 ntsc, 313 pal (nemesis, vdp-internals thread)
	moveq #0,d0
	moveq #1,d2
	move.b (a4),d5
1:	move.b (a4),d1
	cmp.b d5,d1
	beq.s 1b
	addq.w #1,d0
	addq.b #1,d5
	exg d1,d5
	cmp.b d1,d5
	beq.s 1b
	subq.w #1,d2
	bmi.s 2f
	moveq #0,d0
	bra.s 1b
2:	move.l #262,d1
	tst.b PALF
	beq.s 3f
	move.w #313,d1
3:	CHECK "LINES PER FRAME", 0
| 68k data port writes and reads use the same external slots as dma: one byte per slot,
| 18 slots per h40 line, 16 per h32 line (genvdp dma table, nemesis slot maps)
	move.w #0x8144,(a6)
	RATE "FIFO VRAM H32 ACTIVE", fifow, 0x800, 16, 1
	bsr h40
	RATE "FIFO VRAM H40 ACTIVE", fifow, 0x800, 18, 1
	RATE "VRAM READ H40 ACTIVE", fifor, 0x800, 18, 1
| a read waits for the fifo to drain before its prefetch (nemesis, dma-and-fifo thread)
	WAITV 0x40
	SETV VRAMW, 0x8000
	move.l #0x11112222,(a5)
	move.l #0x33334444,(a5)
	SETV VRAMR, 0x8006
	moveq #0,d0
	move.w (a5),d0
	move.l #0x4444,d1
	CHECK "READ WAITS FOR FIFO", 0
	move.w #0x8104,(a6)
| 128kb mode on a 64kb console: words go to the interleaved address and only the low byte
| lands (nemesis via railgun wiki "garbled", blastem write_vram_word)
	SETV VRAMW, 0x4000
	moveq #0,d0
	move.w d0,(a5)
	SETV VRAMW, 0x8000
	move.w d0,(a5)
	move.w #0x8184,(a6)
	SETV VRAMW, 0x8000
	move.w #0x1234,(a5)
1:	btst #1,(a6)
	beq.s 1b
	move.w #0x8104,(a6)
	VRD2 0x4000
	SETV VRAMR, 0x8000
	move.w (a5),d0
	move.l #0x00340000,d1
	CHECK "128K BIT ON 64K VRAM", 0
| dma source wraps inside its 128kb block (exodus TestDMATransferSourceAddressWrapping)
	move.w #0xABCD,0xFFFFFE
	move.w #0x1357,RES
	move.w #0x8114,(a6)
	move.l #0x93029400,(a6)
	move.l #0x95FF96FF,(a6)
	move.w #0x977F,(a6)
	move.l #0x40000082,(a6)
	clr.w RES
	VRD2 0x8000
	move.l #0xABCD1357,d1
	CHECK "DMA SOURCE WRAP 128K", 0
| fill at an odd address with increment 2: first word byte swapped, then the high byte at
| address ^ 1 for each of the length steps (exodus TestDMAFillToVRAMV2 hardware row 5)
	SETV VRAMW, 0x8000
	move.l #0xEEEEEEEE,d0
	moveq #7,d7
1:	move.l d0,(a5)
	dbf d7,1b
	move.l #0x93059400,(a6)
	move.w #0x9780,(a6)
	move.l #0x40030082,(a6)
	moveq #0x7F,d7			| exodus waits before the data write too
2:	dbf d7,2b
	move.w #0x68AC,(a5)
	bsr dmawait
	VRD2 0x8002
	move.l #0xAC6868EE,d1
	CHECK "FILL ODD INC 2 START", 0
	VRD2 0x800C
	move.l #0x68EEEEEE,d1
	CHECK "FILL ODD INC 2 END", 0
| active display dma started at a line boundary: 9 words per h40 line (genvdp dma table),
| the last 4 words still sit in the fifo when the 68k resumes
	DMALINES "DMA ACT 32W LINES", 32, 3
	DMALINES "DMA ACT 41W LINES", 41, 4
| length 0 means 0x10000 (railgun wiki dma: the length is decremented before the zero test)
	SETV VRAMW, 0x4000
	moveq #0,d0
	move.w d0,(a5)
	move.w #0x8114,(a6)
	move.l #0x93009400,(a6)
	move.w #0x9780,(a6)
	move.l #0x40000082,(a6)
	move.w #0x7788,(a5)
	bsr dmawait
	SETV VRAMR, 0x4000
	moveq #0,d0
	move.w (a5),d0
	moveq #0x77,d1
	CHECK "FILL LENGTH 0 = 64K", 0
	move.w #0x8104,(a6)
	rts

| hint with r10 = 3f and the next vint -> HINTHV, VINTHV; a stale pending interrupt fires first
| and gets overwritten
intpos:
	move.w #0x8144,(a6)
	WAITV 0xF0
	move.w #0x8A3F,(a6)
	move.w #0x8014,(a6)
	WAITV 0x3E
	move.w #0x2300,sr
	bsr sled
	move.w #0x2700,sr
	move.w #0x8004,(a6)
	move.w #0x8A00,(a6)
	move.w #0x8164,(a6)
	WAITV 0xDF
	move.w #0x2500,sr
	bsr sled
	move.w #0x2700,sr
	move.w #0x8104,(a6)
	rts
sled:	.rept 300
	nop
	.endr
	rts

fifow:	SETV VRAMW, 0x8000
	move.w #0x3FF,d7
1:	move.w d7,(a5)
	dbf d7,1b
	rts
fifor:	SETV VRAMR, 0x8000
	move.w #0x3FF,d7
1:	move.w (a5),d0
	dbf d7,1b
	rts

| shows the sprites for one frame -> d0 = status & 0x60 read after line 0x80
spritestatus:
	move.w #0x8144,(a6)
	WAITV 0xE2
	WAITV 0x20
	tst.w (a6)
	WAITV 0x80
	moveq #0x60,d0
	and.w (a6),d0
	move.w #0x8104,(a6)
	rts

| d0 = reg 10 write at vblank, d1 = reg 10 write at line 50 -> d0 = hints until line e2
hintrun:
	move.w #0x8144,(a6)
	WAITV 0xF0
	move.w d0,(a6)
	move.w #0x8014,(a6)
	move.w #0x2300,sr
	WAITV 0xF8
	clr.w HCNT
	WAITV 0x32
	move.w d1,(a6)
	WAITV 0xE2
	move.w #0x2700,sr
	move.w #0x8004,(a6)
	moveq #0,d0
	move.w HCNT,d0
	rts

dmarom:	move.l #0x95009600,(a6)		| source = rom 0
	move.w #0x9700,(a6)
	rts
dmav:	move.l #0x40000080,(a6)
	rts
dmac:	move.l #0xC0000080,(a6)
	rts
dmaf:	move.l #0x40000080,(a6)
	move.w #0,(a5)
	move.w (a6),FILLST
	bra.s dmawait
dmacp:	move.l #0x000000C2,(a6)
dmawait:
	btst #1,1(a6)
	bne.s dmawait
	move.w #0x8F02,(a6)
	rts

| d5 = source registers, d4 = copy command -> d0 = word 8000 << 16 | word 8008
copytest:
	SETV VRAMW, 0x8000
	move.w #0xF00D,d0
	moveq #7,d7
1:	move.w d0,(a5)
	dbf d7,1b
	SETV VRAMW, 0x9000
	lea copysrc(pc),a0
	moveq #7,d7
2:	move.w (a0)+,(a5)
	dbf d7,2b
	move.w #0x8114,(a6)
	move.w #0x8F01,(a6)
	move.l #0x93099400,(a6)
	move.l d5,(a6)
	move.w #0x97C0,(a6)
	move.l d4,(a6)
	bsr dmawait
	move.w #0x8104,(a6)
	SETV VRAMR, 0x8000
	move.w (a5),d0
	swap d0
	move.w (a5),d0
	move.w (a5),d0
	move.w (a5),d0
	move.w (a5),d0
	rts
copysrc:
	.word 0x1122, 0x3344, 0x5566, 0x7788, 0x99AA, 0xBBCC, 0xDDEE, 0xFF00

bustests:
| busack reads 1 while the z80 owns its bus, 0 once granted; word access semantics (gen-hw.txt)
	moveq #1,d0
	and.b BUSREQ,d0
	moveq #1,d1
	CHECK "Z80 BUSACK RUNNING", 0
	bsr zreq
	moveq #1,d0
	and.b BUSREQ,d0
	moveq #0,d1
	CHECK "Z80 BUSACK GRANTED", 0
	lea Z80RAM+0x100,a1
	move.b #0x5A,(a1)
	moveq #0,d0
	move.b (a1),d0
	moveq #0x5A,d1
	CHECK "Z80 RAM BYTE", 0
	move.b #0xAA,0x10(a1)
	move.b #0xBB,0x11(a1)
	move.w #0x1234,0x10(a1)
	moveq #0,d0
	move.b 0x10(a1),d0
	lsl.w #8,d0
	move.b 0x11(a1),d0
	move.l #0x12BB,d1
	CHECK "Z80 RAM WORD WRITE", 0
	move.b #0xAA,0x12(a1)
	move.b #0xBB,0x13(a1)
	moveq #0,d0
	move.w 0x12(a1),d0
	move.l #0xAAAA,d1
	CHECK "Z80 RAM WORD READ", 0
	bsr zrel
| version register bit 5 = no expansion unit (gen-hw.txt)
	moveq #0x20,d0
	and.b 0xA10001,d0
	moveq #0x20,d1
	CHECK "VERSION NO EXPANSION", 0
| z80 banked read of 68k rom and int pulse (~171 z80 cycles, blastem hardware measurement):
| ack 13 + handler 35 t-states retriggers 4 times per pulse
	lea z80prog(pc),a0
	move.w #z80prog_end-z80prog-1,d0
	bsr z80load
	WAITV 0x11
	WAITV 0x10
	bsr zreq
	moveq #0,d0
	move.b Z80RAM+0x1F00,d0
	lsl.w #8,d0
	move.b Z80RAM+0x1F01,d0
	move.b Z80RAM+0x1F02,d5
	bsr zrel
	move.l #0x5345,d1
	CHECK "Z80 BANK ROM READ", 0
	moveq #9,d7
1:	WAITV 0x11
	WAITV 0x10
	dbf d7,1b
	bsr zreq
	move.b Z80RAM+0x1F02,d0
	bsr zrel
	sub.b d5,d0
	andi.l #0xFF,d0
	moveq #40,d1
	CHECK "Z80 INTS 10 FRAMES", 2
| unused bus bits read the msb of the next opcode with the lsb zero (gen-hw.txt, memtest_68k
| hardware column: 4e00 at 400000, a00000 without the bus, a11200, a11100 + busack)
	OPENBUS "OPEN BUS 400000", 0x400000, 0x4E00
	OPENBUS "OPEN BUS Z80 NO BUSREQ", Z80RAM, 0x4E00
	OPENBUS "OPEN BUS A11200", Z80RST, 0x4E00
	OPENBUS "OPEN BUS A11100 RUN", BUSREQ, 0x4F00
	OPENBUS "OPEN BUS C00018", 0xC00018, 0x4E71
| the z80 grants the bus at the end of its current machine cycle, at most 5 t-states (75 mclk)
| for the halt loop (z80 user manual, busreq timing); busack rises right after the release
	lea BUSREQ,a1
	move.w #0x100,(a1)
	nop
	nop
	nop
	moveq #1,d0
	and.b (a1),d0
	moveq #0,d1
	CHECK "BUSACK 3 NOPS AFTER REQ", 0
	OPENBUS "OPEN BUS A11100 REQ", BUSREQ, 0x4E00
	move.w #0,(a1)
	moveq #1,d0
	and.b (a1),d0
	moveq #1,d1
	CHECK "BUSACK AT RELEASE", 0
| z80 ram is unreachable while the z80 is in reset and writes are ignored, busack reads 1
| even with busreq (gen-hw.txt 2.2)
	bsr zreq
	lea Z80RAM+0x1E00,a1
	move.b #0x11,(a1)
	move.w #0,Z80RST
	moveq #1,d0
	and.b BUSREQ,d0
	moveq #1,d1
	CHECK "BUSACK IN RESET", 0
	move.b #0x5A,(a1)
	move.w #0x100,Z80RST
	bsr zreq
	moveq #0,d0
	move.b (a1),d0
	moveq #0x11,d1
	CHECK "Z80 RAM IN RESET+REQ", 0
	move.w #0,Z80RST
	bsr zrel
	move.b #0x5A,(a1)
	move.w #0x100,Z80RST
	bsr zreq
	moveq #0,d0
	move.b (a1),d0
	moveq #0x11,d1
	CHECK "Z80 RAM IN RESET NO REQ", 0
	bsr zrel
| each z80 access to the 68k bus stalls the 68000 ~9.7 cycles (jgenesis timing.rs, measured
| with a test rom on hardware); in tenths of a cycle, ram loop as the baseline
	bsr h32
	lea zram(pc),a0
	bsr zcost
	move.l d0,d4
	lea zbank(pc),a0
	bsr zcost
	sub.l d4,d0
	mulu #200,d0
	mulu #7,d1
	divu d1,d0
	andi.l #0xFFFF,d0
	moveq #97,d1
	CHECK "Z80 BANK 68K STALL X10", 10
	lea z80halt(pc),a0
	moveq #1,d0
	bsr z80load
| ym2612: busy for 32 internal cycles = 192 68k cycles (blastem/nuked), timer a tick = 144 cycles,
| timer b tick = 16 timer a ticks (ym2612 datasheet); a load lands 0-2 ticks late and the
| free running timer b prescaler moves its first tick, so the windows are a: 100-102 ticks,
| b: 9-10 b ticks + 0-2 a ticks
	bsr h32
	bsr zreq
	lea YM,a0
	YMW 0x2B, 0
	moveq #0,d0
	move.b (a0),d0
	andi.b #0x80,d0
	move.l #0x80,d1
	CHECK "YM BUSY AFTER WRITE", 0
	lea ymbusy(pc),a0
	bsr timeit
	move.l d0,-(sp)
	lea ymbase(pc),a0
	bsr timeit
	move.l (sp)+,d1
	sub.l d1,d0
	neg.l d0
	bsr u2cyc
	move.l #192,d1
	CHECK "YM BUSY CYCLES", 30
	lea YM,a0
	YMW 0x27, 0x30
	YMW 0x24, 0xE7
	YMW 0x25, 0x00
	lea ymta(pc),a0
	bsr timeit
	bsr u2cyc
	move.l #14544,d1
	CHECK "YM TIMER A 100 TICKS", 180
	lea YM,a0
	YMW 0x27, 0x30
	YMW 0x26, 0xF6
	lea ymtb(pc),a0
	bsr timeit
	bsr u2cyc
	move.l #22032,d1
	CHECK "YM TIMER B 10 TICKS", 1300
| the status register answers on all four addresses (nemesis, ym2612 reference thread)
	lea YM,a0
	YMW 0x27, 0x30
	YMW 0x24, 0xFF
	YMW 0x25, 0x03
	YMW 0x27, 0x15
1:	btst #0,(a0)
	beq.s 1b
	moveq #1,d0
	and.b 2(a0),d0
	moveq #1,d1
	CHECK "YM STATUS AT A04002", 0
	moveq #1,d0
	and.b 3(a0),d0
	moveq #1,d1
	CHECK "YM STATUS AT A04003", 0
	YMW 0x27, 0x30
	bsr zrel
| pad: th=0 forces left/right low; the 3rd th low of a 6-button pad reads 0000;
| the counter resets after ~1.5 ms (sega 6-button pad notes, joystick.txt)
	move.b #0x40,PADC
	move.b #0x40,PAD
	bsr wait40
	lea PAD,a0
	move.b #0,(a0)
	nop
	nop
	moveq #0x0C,d0
	and.b (a0),d0
	moveq #0,d1
	CHECK "PAD TH=0 LEFT/RIGHT", 0
	move.b #0x40,(a0)
	nop
	nop
	move.b #0,(a0)
	nop
	nop
	move.b #0x40,(a0)
	nop
	nop
	move.b #0,(a0)
	nop
	nop
	moveq #0x0F,d0
	and.b (a0),d0
	moveq #0,d1
	CHECK "6BTN 3RD TH LOW ID", 0
	move.b #0x40,(a0)
	bsr wait40
	lea PAD,a0
	move.b #0,(a0)
	nop
	nop
	moveq #0x0F,d0
	and.b (a0),d0
	moveq #3,d1
	CHECK "6BTN TIMEOUT RESET", 0
	move.b #0x40,PAD
	rts

| a0 = z80 loop -> d0 = h32 units of rloop while it runs, d1 = its read count
zcost:	moveq #zram_end-zram-1,d0
	bsr z80load
	move.w #0,Z80RST		| held until the timed run
	lea zcrun(pc),a0
	bsr timeit
	move.l d0,-(sp)
	bsr zreq
	moveq #0,d1
	move.b Z80RAM+0x1F11,d1
	lsl.w #8,d1
	move.b Z80RAM+0x1F10,d1
	bsr zrel
	move.l (sp)+,d0
	rts
zcrun:	move.w #0x100,Z80RST
	bsr rloop
	move.w #0x100,BUSREQ
	rts

| a0 = address -> d0 = word read, the nop is the last prefetch before it
obus:	moveq #0,d0
	move.w (a0),d0
	nop
	rts

ymbusy:	lea YM,a0
	move.b #0x2B,(a0)
	move.b #0,1(a0)
1:	btst #7,(a0)
	bne.s 1b
	rts
ymbase:	lea YM,a0
	move.b #0x2B,(a0)
	move.b #0,1(a0)
	btst #7,(a0)
	rts
ymta:	lea YM,a0
	YMW 0x27, 0x15
2:	btst #0,(a0)
	beq.s 2b
	rts
ymtb:	lea YM,a0
	YMW 0x27, 0x2A
2:	btst #1,(a0)
	beq.s 2b
	rts

z80halt:
	.byte 0xF3, 0x76			| di, halt
| bank 0, copy 68k $100-$101 to $1f00, then count int acceptances at $1f02
z80prog:
	.byte 0xF3, 0x31, 0x00, 0x20		| di, ld sp,2000h
	.byte 0xED, 0x56			| im 1
	.byte 0x21, 0x00, 0x60, 0x06, 0x09, 0xAF	| ld hl,6000h, ld b,9, xor a
	.byte 0x77, 0x10, 0xFD			| ld (hl),a, djnz
	.byte 0x3A, 0x00, 0x81, 0x32, 0x00, 0x1F	| ld a,(8100h), ld (1f00h),a
	.byte 0x3A, 0x01, 0x81, 0x32, 0x01, 0x1F	| ld a,(8101h), ld (1f01h),a
	.byte 0xFB, 0x18, 0xFE			| ei, jr $
	.space 0x38-(.-z80prog)
	.byte 0x21, 0x02, 0x1F, 0x34, 0xFB, 0xC9	| ld hl,1f02h, inc (hl), ei, ret
z80prog_end:
| bank 0, then count reads of \addr in hl, stored at $1f10
	.macro ZLOOP addr
	.byte 0xF3, 0x21, 0x00, 0x60, 0x06, 0x09, 0xAF	| di, ld hl,6000h, ld b,9, xor a
	.byte 0x77, 0x10, 0xFD, 0x21, 0x00, 0x00	| ld (hl),a, djnz, ld hl,0
	.byte 0x3A, \addr&0xFF, \addr>>8, 0x23		| ld a,(addr), inc hl
	.byte 0x22, 0x10, 0x1F, 0x18, 0xF7		| ld (1f10h),hl, jr
	.endm
zram:	ZLOOP 0x1000
zram_end:
zbank:	ZLOOP 0x8000
	.even

| results screen: one line per test, pages flip every 3 seconds
results:
	bsr h40
	move.w #0x8104,(a6)
	move.w #0x8F02,(a6)
	SETV VRAMW, 0
	lea font(pc),a0
	move.w #64*8-1,d7
1:	move.b (a0)+,d0
	moveq #7,d6
2:	lsl.l #4,d1
	add.b d0,d0
	bcc.s 3f
	addq.l #1,d1
3:	dbf d6,2b
	move.l d1,(a5)
	dbf d7,1b
	SETV CRAMW, 0
	lea palette(pc),a0
	moveq #31,d7
4:	move.l (a0)+,(a5)
	dbf d7,4b
	SETV VRAMW, 0xF000
	moveq #0,d0
	move.l d0,(a5)
	SETV VRAMW, 0xE000
	move.w #0x7FF,d7
5:	move.w d0,(a5)
	dbf d7,5b
	moveq #0,d5
page:	bsr draw
	move.w #0x8144,(a6)
	move.w #179,d7
1:	WAITV 0xE0
2:	cmpi.b #0xE0,(a4)
	beq.s 2b
	dbf d7,1b
	addq.w #1,d5
	move.w d5,d0
	mulu #26,d0
	cmp.w RES+4,d0
	bcs.s page
	moveq #0,d5
	bra.s page

| draws page d5: a header and 26 result lines
draw:	SETV VRAMW, 0xC000
	moveq #0,d0
	move.w #64*28-1,d7
1:	move.w d0,(a5)
	dbf d7,1b
	moveq #0,d2
	move.w #0xC000,d0
	lea s_title(pc),a0
	moveq #40,d1
	bsr text
	move.w #0xC000+2*15,d0
	move.w RES+4,d3
	swap d3
	moveq #3,d1
	bsr hexn
	move.w #0xC000+2*25,d0
	move.w RES+6,d3
	swap d3
	moveq #3,d1
	bsr hexn
	move.w #0xC000+2*37,d0
	move.w d5,d3
	ror.l #4,d3
	moveq #0,d1
	bsr hexn
	move.w #0xC080,d0
	lea s_cols(pc),a0
	moveq #40,d1
	bsr text
	move.w d5,d4
	mulu #26,d4
	move.w #0xC100,a3
	moveq #25,d7
2:	cmp.w RES+4,d4
	bcc.s 4f
	move.w d4,d0
	lsl.w #4,d0
	lea RES+8,a1
	adda.w d0,a1
	moveq #0,d2
	move.l (a1),a0
	move.w a3,d0
	moveq #15,d1
	bsr text
	moveq #0,d0
	move.b 12(a1),d0
	move.w d0,d2
	ror.w #3,d2			| palette = status
	lsl.w #2,d0
	lea s_status-4(pc),a0
	adda.w d0,a0
	move.w a3,d0
	addi.w #2*16,d0
	moveq #4,d1
	bsr text
	move.l 4(a1),d3
	move.w a3,d0
	addi.w #2*21,d0
	moveq #7,d1
	bsr hexn
	move.l 8(a1),d3
	move.w a3,d0
	addi.w #2*30,d0
	moveq #7,d1
	bsr hexn
	adda.w #0x80,a3
	addq.w #1,d4
	dbf d7,2b
4:	rts

| d0.w = vram address -> sets a vram write
vwaddr:	andi.l #0xFFFF,d0
	lsl.l #2,d0			| a15-a14 move to the high word
	lsr.w #2,d0
	swap d0
	ori.l #0x40000000,d0
	move.l d0,(a6)
	rts

| d0 = vram address, a0 = string, d1 = max chars, d2 = attributes
text:	bsr vwaddr
	subq.w #1,d1
1:	moveq #0,d6
	move.b (a0)+,d6
	beq.s 2f
	subi.b #0x20,d6
	or.w d2,d6
	move.w d6,(a5)
	dbf d1,1b
2:	rts

| d0 = vram address, d3 = value (top digits first), d1 = digits - 1
hexn:	bsr vwaddr
1:	rol.l #4,d3
	moveq #15,d6
	and.b d3,d6
	move.b hexd(pc,d6.w),d6
	subi.w #0x20,d6
	move.w d6,(a5)
	dbf d1,1b
	rts
hexd:	.ascii "0123456789ABCDEF"

s_title:	.asciz "TINYMD HW TEST      FAIL        PAGE"
s_cols:	.asciz "TEST            RES  GOT      EXPECTED"
s_status:	.ascii "PASSFAILSKIP"
	.even
palette:
	.word 0x000, 0xEEE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
	.word 0x000, 0x0E0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
	.word 0x000, 0x00E, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
	.word 0x000, 0x0EE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
font:
	.include "font.s"
