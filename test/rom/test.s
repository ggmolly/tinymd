| tinymd hardware accuracy test rom (gnu as, -m68000 --register-prefix-optional)
| results: 'TMDT' at $ff0000 (written last), u16 count, u16 failures, then 16 byte entries
| { u32 name ptr, u32 got, u32 expected, u8 status 1 pass 2 fail 3 skip, 3 pad }
| timing tests run on ntsc and pal, expected values come from hardware docs (cited inline)

	.equ VDATA, 0xC00000
	.equ VCTRL, 0xC00004
	.equ HVC, 0xC00008
	.equ RES, 0xFF0000
	.equ LJ, 0xFF1F00		| hv linearisation: first h after the jump
	.equ LS, 0xFF1F02		| amount removed from h after the jump
	.equ LV, 0xFF1F04		| h where the v counter increments
	.equ LM, 0xFF1F06		| h values per line
	.equ HCNT, 0xFF1F08
	.equ VINTHV, 0xFF1F0A
	.equ AECONT, 0xFF1F0C
	.equ AEF, 0xFF1F10
	.equ FILLST, 0xFF1F20
	.equ PALF, 0xFF1F30		| nonzero on a pal console
	.equ HINTHV, 0xFF1F32
	.equ PADL, 0xFF1F34		| pad 1 buttons of the last read on the results screen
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

| d0 = got, d1 = expected, passes when |got - expected| <= tol; keeps every register
	.macro CHECK name, tol=0
	.pushsection .rodata
str\@:	.asciz "\name"
	.popsection
	move.l #\tol,-(sp)
	pea str\@
	bsr report
	addq.l #8,sp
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
	.long 0x00FFFF00, start, hang, aerr, skip2, trap0, trap0, trap0
	.rept 20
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
	.ascii "RA"			| sram: odd bytes of $200001-$20ffff, plutiedev saving-sram
	.byte 0xF8, 0x20
	.long 0x200001, 0x20FFFF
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
	bsr vdpreset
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
	bsr ymtests
	bsr padtests
	bsr carttests
	move.l #0x544D4454,RES		| 'TMDT' last: the table is complete
	bra results

| all registers to vdpinit, vram/cram/vsram cleared: the results screen starts from here too,
| since the tests leave scroll tables, vsram and registers changed
vdpreset:
	tst.w (a6)
	lea vdpinit(pc),a0
	moveq #(vdpinit_end-vdpinit)/2-1,d0
1:	move.w (a0)+,(a6)
	dbf d0,1b
	moveq #0,d1
	SETV VRAMW, 0
	move.w #0x7FFF,d0
2:	move.w d1,(a5)
	dbf d0,2b
	SETV CRAMW, 0
	moveq #63,d0
3:	move.w d1,(a5)
	dbf d0,3b
	SETV VSRAMW, 0
	moveq #39,d0
4:	move.w d1,(a5)
	dbf d0,4b
	rts

vdpinit:
	.word 0x8004, 0x8104, 0x8230, 0x832C, 0x8407, 0x8578, 0x8700, 0x8A00
	.word 0x8B00, 0x8C81, 0x8D3F, 0x8F02, 0x9001, 0x9100, 0x9200
vdpinit_end:

hang:	bra.s hang
| illegal: the stacked pc points at the faulting opcode, so skip it
skip2:	addq.l #2,2(sp)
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
	addq.l #8,sp			| drop ssw, address, ir: leaves a normal sr/pc frame
	move.l AECONT,2(sp)
	rte

| d0 = got, d1 = expected, stack: name, tolerance -> appends an entry, keeps every register
report:
	movem.l d2-d3/a1,-(sp)
	lea RES+4,a1
	move.w (a1),d3
	addq.w #1,(a1)
	lsl.w #4,d3
	lea RES+8,a1
	adda.w d3,a1
	move.l 16(sp),(a1)+		| name
	move.l 20(sp),d2		| tolerance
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
3:	movem.l (sp)+,d2-d3/a1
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
| refresh is removed: 2 of every 128 cycles go to dram refresh (REFRESH PER 10000)
cyc64:
	move.l a1,-(sp)
	bsr timeit
	move.l (sp),a0
	move.l d0,(sp)
	bsr timeit
	move.l (sp)+,d1
	sub.l d0,d1
	mulu #315,d1			| 20 mclk per unit * 126/128 / (7 mclk * 64) = 315/7168
	addi.l #3584,d1
	divu #7168,d1
	moveq #0,d0
	move.w d1,d0
	rts

| d0 = hv units -> d0 = 68000 cycles (h32)
u2cyc:	mulu #20,d0
	addq.l #3,d0
	divu #7,d0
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
	.include "cpu.s"
	.include "vdp.s"
	.include "bus.s"
	.include "ym.s"
	.include "pad.s"
	.include "cart.s"
	.even

| results screen: one line per test, right/down and left/up flip pages, start or a runs the tests again
results:
	bsr vdpreset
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
	move.b #0x40,PADC
	bsr joy				| buttons still held from before are not presses
	moveq #0,d5
page:	bsr draw
	move.w #0x8144,(a6)
1:	WAITV 0xE0
2:	cmpi.b #0xE0,(a4)
	beq.s 2b
	bsr joy
	move.b d0,d1
	andi.b #0xC0,d1			| start or a
	beq.s 3f
	jmp start
3:	move.b d0,d1
	andi.b #0x0A,d1			| right or down
	bne.s 4f
	andi.b #0x05,d0			| left or up
	beq.s 1b
	subq.w #1,d5
	bpl.s page
	moveq #0,d0			| before the first page: the last one
	move.w RES+4,d0
	subq.l #1,d0
	divu #26,d0
	move.w d0,d5
	bra.s page
4:	addq.w #1,d5
	move.w d5,d0
	mulu #26,d0
	cmp.w RES+4,d0
	bcs.s page
	moveq #0,d5
	bra.s page

	.include "joy.s"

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
