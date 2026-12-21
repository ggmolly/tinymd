| tinymd rendering test rom: deterministic scenes picked with pad 1, right/a/c next, left/b previous
| headless `scenes` mode hashes every scene once READY is set, compares it to render.ref, presses right
| ram: 'TMDR' at $ff0000, u16 scene index, u32 name ptr, u8 ready

	.equ VDATA, 0xC00000
	.equ VCTRL, 0xC00004
	.equ HVC, 0xC00008
	.equ MAGIC, 0xFF0000
	.equ SCENE, 0xFF0004
	.equ NAME, 0xFF0006
	.equ READY, 0xFF000A
	.equ VFLAG, 0xFF0010
	.equ PADL, 0xFF0012		| pad 1 buttons of the last read
	.equ HLIST, 0xFF0018		| hint list of the scene, a4 restarts from it every vblank
	.equ R1, 0xFF001C		| reg 1 value shown by the scene
	.equ PALF, 0xFF001E
	.equ VRAMW, 0x40000000
	.equ CRAMW, 0xC0000000
	.equ VSRAMW, 0x40000010

	.macro SETV base, a
	move.l #(\base+((\a&0x3fff)<<16)+(\a>>14)),(a6)
	.endm

| scene command stream, run by `cmds` after the baseline setup
	.equ VWA, VRAMW+3		| vram write commands: plane a $c000, b $e000, window $b000
	.equ VWB, VRAMW+0x20000003
	.equ VWW, VRAMW+0x30000002
	.equ VWS, VRAMW+0x38000003	| sprites $f800
	.equ VWH, VRAMW+0x3C000003	| hscroll $fc00
	.macro REG v			| register write
	.word \v
	.endm
	.macro COPY cmd, src, words	| words from rom to a vdp address
	.word 1
	.long \cmd
	.long \src
	.word \words-1
	.endm
	.macro RAND cmd, seed, base	| 64x32 nametable of pseudo random cells: tile base+0..15, all attribute bits
	.word 2
	.long \cmd
	.word \seed, \base
	.endm
	.macro RAMP2 cmd, n, a, da, b, db	| n pairs of words: a+i*da, b+i*db
	.word 3
	.long \cmd
	.word \n-1, \a, \da, \b, \db
	.endm
	.macro HINTS list		| hint handler writes one list entry per hint
	.word 4
	.long \list
	.endm
	.macro PALONLY			| skips the scene on ntsc
	.word 5
	.endm
	.macro SHOW v			| reg 1 value once the scene is set up
	.word 6, \v
	.endm
	.macro END
	.word 0
	.endm
	.macro PLANES base=0x40
	RAND VWA, 0x1234, \base
	RAND VWB, 0x9876, \base
	.endm
| sprite: screen x/y, size (w-1)<<2+(h-1), link, attribute word
	.macro SPR x, y, size, link, attr
	.word (\y+128)&0x3FF, (\size<<8)+\link, \attr, (\x+128)&0x1FF
	.endm

	.text
	.long 0x00FFFF00, start, hang, hang
	.rept 24
	.long hang
	.endr
	.long hint, hang, vint, hang
	.rept 32
	.long hang
	.endr

	.ascii "SEGA MEGA DRIVE (C)TMD  2026.DEC"
	.ascii "TINYMD RENDERING TEST"
	.org 0x150, 0x20
	.ascii "TINYMD RENDERING TEST"
	.org 0x180, 0x20
	.ascii "GM 00000000-01"
	.word 0
	.ascii "J"
	.org 0x1A0, 0x20
	.long 0, 0x3FFFF, 0xFF0000, 0xFFFFFF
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
	tst.w (a6)
	lea MAGIC,a0
	moveq #15,d0
2:	clr.l (a0)+
	dbf d0,2b
	btst #6,0xA10001
	sne PALF
	move.l #0x9FBFDFFF,d0		| mute the psg
	moveq #3,d1
3:	rol.l #8,d0
	move.b d0,0xC00011
	dbf d1,3b
	move.b #0x40,0xA10009		| pad 1 th as output
	lea base(pc),a0
	bsr regs
	SETV VRAMW, 0			| font as tiles $00-$3f (ascii - $20), colour 15
	lea font(pc),a0
	move.w #64*8-1,d7
4:	move.b (a0)+,d0
	moveq #7,d6
5:	lsl.l #4,d1
	add.b d0,d0
	bcc.s 6f
	addi.l #15,d1
6:	dbf d6,5b
	move.l d1,(a5)
	dbf d7,4b
	lea tiles(pc),a0		| pattern, solid and operator tiles from $40
	move.w #(tiles_end-tiles)/4-1,d7
7:	move.l (a0)+,(a5)
	dbf d7,7b
	move.l #0x544D4452,MAGIC	| 'TMDR'
	move.w #0x2300,sr

	lea scenelist(pc),a2
	moveq #8,d6			| list step: 8 next, -8 previous
show:	movea.l (a2),a3			| name
	movea.l 4(a2),a1		| commands
	bsr vblank
	sf READY
	lea base(pc),a0
	bsr regs
	clr.l HLIST
	move.w #0x54,R1
	bsr clear
	bsr cmds
	tst.w d0
	bne.w step			| pal only scene on ntsc
	move.l a2,d0
	lea scenelist(pc),a0
	sub.l a0,d0
	lsr.w #3,d0
	move.w d0,SCENE
	move.l a3,NAME
	move.l a3,a0			| name at the top left of planes a and window
	SETV VRAMW, 0xC000
	bsr text
	move.l a3,a0
	SETV VRAMW, 0xB000
	bsr text
	bsr vblank
	tst.l HLIST
	beq.s 4f
	move.w #0x8014,(a6)		| hints on only once a4 points at the list
4:	move.w R1,d0
	ori.w #0x8120,d0		| vint stays on
	move.w d0,(a6)
	moveq #4,d7
hold:	bsr vblank
	subq.w #1,d7
	bne.s 1f
	st READY			| 3 full frames shown
1:	bsr pad
	moveq #8,d6
	moveq #0x68,d1			| right, c or a: next scene
	and.b d0,d1
	bne.s step
	moveq #-8,d6
	andi.b #0x14,d0			| left or b: previous scene
	beq.s hold
step:	adda.w d6,a2
	tst.l (a2)
	bne.w show
	lea scenelist(pc),a2		| past either end of the list: wrap around
	tst.w d6
	bpl.w show
	lea scenes_end-8(pc),a2
	bra.w show

| d0 = pad 1 buttons pressed since the last call: bits 0-5 up down left right b c, 6 a, 7 start
pad:	lea 0xA10003,a0
	move.b #0,(a0)			| th low: a and start in bits 4-5
	nop
	nop
	move.b (a0),d0
	move.b #0x40,(a0)
	nop
	nop
	move.b (a0),d1
	lsl.b #2,d0
	andi.b #0xC0,d0
	andi.b #0x3F,d1
	or.b d1,d0
	not.b d0			| buttons are active low
	move.b PADL,d1
	move.b d0,PADL
	not.b d1
	and.b d1,d0
	rts

| waits for the next vint, then restarts the hint list
vblank:	sf VFLAG
1:	stop #0x2300
	tst.b VFLAG
	beq.s 1b
	movea.l HLIST,a4
	rts

vint:	st VFLAG
hang:	rte

| one register write per hint: a single instruction lands it in the same hblank on every frame
hint:	move.w (a4)+,(a6)
	rte

| register words from a0 up to 0
regs:	move.w (a0)+,d0
	beq.s 1f
	move.w d0,(a6)
	bra.s regs
1:	rts

| clears vram $a000-$ffff (tables), vsram and cram, then loads the baseline palette
clear:	moveq #0,d0
	SETV VRAMW, 0xA000
	move.w #0x6000/4-1,d7
1:	move.l d0,(a5)
	dbf d7,1b
	SETV VSRAMW, 0
	moveq #19,d7
2:	move.l d0,(a5)
	dbf d7,2b
	SETV CRAMW, 0
	lea palette(pc),a0
	moveq #31,d7
3:	move.l (a0)+,(a5)
	dbf d7,3b
	rts

| a0 = string -> plane cells at the current vram address
text:	moveq #0,d0
	move.b (a0)+,d0
	beq.s 1f
	subi.b #0x20,d0
	ori.w #0x8000,d0		| high priority, palette 0
	move.w d0,(a5)
	bra.s text
1:	rts

| runs the command stream at a1, d0 = 1 when the scene must be skipped
cmds:	move.w (a1)+,d0
	bpl.s 1f
	move.w d0,(a6)			| register write
	bra.s cmds
1:	add.w d0,d0
	move.w ctab(pc,d0.w),d0
	jmp ctab(pc,d0.w)
ctab:	.word c_end-ctab, c_copy-ctab, c_rand-ctab, c_ramp-ctab, c_hints-ctab, c_pal-ctab, c_show-ctab
c_end:	moveq #0,d0
	rts
c_copy:	move.l (a1)+,(a6)
	movea.l (a1)+,a0
	move.w (a1)+,d7
1:	move.w (a0)+,(a5)
	dbf d7,1b
	bra.s cmds
| xorshift16 (7, 9, 8) per cell: bits 15-11 become priority/palette/flips, bits 7-4 pick the
| tile, bit 3 leaves half of the cells empty
c_rand:	move.l (a1)+,(a6)
	move.w (a1)+,d1
	move.w (a1)+,d2
	move.w #64*32-1,d7
1:	move.w d1,d0
	lsl.w #7,d0
	eor.w d0,d1
	move.w d1,d0
	lsr.w #8,d0
	lsr.w #1,d0
	eor.w d0,d1
	move.w d1,d0
	lsl.w #8,d0
	eor.w d0,d1
	moveq #0,d0
	btst #3,d1
	bne.s 2f
	move.w d1,d0
	lsr.w #4,d0
	andi.w #15,d0
	add.w d2,d0
	move.w d1,d3
	andi.w #0xF800,d3
	or.w d3,d0
2:	move.w d0,(a5)
	dbf d7,1b
	bra.s cmds
c_ramp:	move.l (a1)+,(a6)
	move.w (a1)+,d7
	movem.w (a1)+,d1-d4		| d1 = a, d2 = da, d3 = b, d4 = db
1:	move.w d1,(a5)
	move.w d3,(a5)
	add.w d2,d1
	add.w d4,d3
	dbf d7,1b
	bra cmds
c_hints: move.l (a1)+,HLIST
	bra cmds
c_pal:	tst.b PALF
	bne cmds
	moveq #1,d0
	rts
c_show:	move.w (a1)+,R1
	bra cmds

| baseline: h40 v28, a $c000, window $b000, b $e000, sprites $f800, hscroll $fc00, 64x32 planes
base:	.word 0x8004, 0x8134, 0x8230, 0x832C, 0x8407, 0x857C, 0x8700, 0x8AFF
	.word 0x8B00, 0x8C81, 0x8D3F, 0x8F02, 0x9001, 0x9100, 0x9200, 0

| scene table: name, commands; zero on both ends so stepping past either end is seen
	.macro SCENE name, label
	.pushsection .rodata
n\@:	.asciz "\name"
	.popsection
	.long n\@, \label
	.endm
	.long 0, 0
scenelist:
	SCENE "PLANES", s_planes
	SCENE "PLANES H32", s_planes32
	SCENE "HSCROLL FULL", s_hsfull
	SCENE "HSCROLL CELL", s_hscell
	SCENE "HSCROLL LINE", s_hsline
	SCENE "HSCROLL 8 LINES", s_hs8
	SCENE "VSCROLL 2CELL", s_vs2
	SCENE "VSCROLL COLUMN -1", s_vsm1
	SCENE "VSCROLL COLUMN -1 H32", s_vsm1h32
	SCENE "WINDOW LEFT", s_wleft
	SCENE "WINDOW RIGHT", s_wright
	SCENE "WINDOW TOP", s_wtop
	SCENE "WINDOW BOTTOM", s_wbottom
	SCENE "WINDOW H32", s_wh32
	SCENE "LEFT COLUMN BLANK", s_lcb
	SCENE "SPRITE PRIORITY", s_sprio
	SCENE "SPRITE ORDER", s_sorder
	SCENE "SPRITE SIZES", s_ssizes
	SCENE "SPRITE MASK", s_smask
	SCENE "SPRITE LIMITS", s_slimit
	SCENE "SPRITE LIMITS H32", s_slimit32
	SCENE "SHADOW HIGHLIGHT", s_sh
	SCENE "INTERLACE 2", s_im2
	SCENE "V30", s_v30
	SCENE "RASTER", s_raster
scenes_end:
	.long 0

| content: planes a and b hold pseudo random cells (every tile attribute), the window its own
| hscroll entries are (a, b) word pairs, vsram entries (a, b) pairs per 2-cell column
s_planes:
	PLANES
	REG 0x8725
	END
s_planes32:
	PLANES
	REG 0x8725
	REG 0x8C00
	END
s_hsfull:
	PLANES
	RAMP2 VWH, 1, 13, 0, -37, 0
	RAMP2 VSRAMW, 1, 5, 0, -9, 0
	END
s_hscell:
	PLANES
	REG 0x8B02
	RAMP2 VWH, 224, 0, 3, 0, -5
	END
s_hsline:
	PLANES
	REG 0x8B03
	RAMP2 VWH, 224, 0, 3, 0, -5
	END
| mode 1 ("first eight lines", genvdp hscroll modes): entries of lines 0-7 repeat every 8 lines
s_hs8:
	PLANES
	REG 0x8B01
	RAMP2 VWH, 224, 0, 3, 0, -5
	END
| 2-cell columns each get their own vsram pair; hscroll 16 keeps column -1 hidden
s_vs2:
	PLANES
	REG 0x8B04
	RAMP2 VWH, 1, 16, 0, -32, 0
	RAMP2 VSRAMW, 20, 9, 7, -4, -11
	END
| a fine hscroll shows the partial column -1: early models scroll it by vsram 19 & 39 (h40) or 0
| (h32) (gpgx, verified on a pal md2), model 2 va4+ copy column 0 (plutiedev hardware-issues)
	.macro VSM1
	PLANES
	REG 0x8B04
	RAMP2 VWH, 1, 5, 0, -3, 0
	RAMP2 VSRAMW, 20, 9, 7, -4, -11
	.endm
s_vsm1:
	VSM1
	END
s_vsm1h32:
	VSM1
	REG 0x8C00
	END
| plane a scrolled by 13 (not a multiple of 16): the 2-cell column right after a left window
| shows the next column's tiles (genvdp window bug, spritesmind emulator questions thread)
	.macro WINDOW r11, r12
	PLANES
	RAND VWW, 0x5555, 0x40
	RAMP2 VWH, 1, 13, 0, -6, 0
	REG \r11
	REG \r12
	.endm
s_wleft:
	WINDOW 0x9105, 0x9200
	END
s_wright:
	WINDOW 0x9185, 0x9200
	END
s_wtop:
	WINDOW 0x9100, 0x9206
	END
s_wbottom:
	WINDOW 0x9100, 0x928A
	END
| h32: 32 cell wide window table, left 6 cells and top 3 rows together
s_wh32:
	WINDOW 0x9103, 0x9203
	REG 0x8C00
	END
| reg 0 bit 5 blanks the leftmost 8 pixels with the backdrop
s_lcb:
	PLANES
	REG 0x8024
	REG 0x8713
	RAMP2 VWH, 1, 3, 0, 5, 0
	END
s_sprio:
	PLANES
	COPY VWS, sp_prio, (sp_prio_end-sp_prio)/2
	END
s_sorder:
	COPY VWS, sp_order, (sp_order_end-sp_order)/2
	END
s_ssizes:
	COPY VWS, sp_sizes, (sp_sizes_end-sp_sizes)/2
	END
s_smask:
	COPY VWS, sp_mask, (sp_mask_end-sp_mask)/2
	END
s_slimit:
	COPY VWS, sp_limit, (sp_limit_end-sp_limit)/2
	END
s_slimit32:
	REG 0x8C00
	COPY VWS, sp_limit, (sp_limit_end-sp_limit)/2
	END
| palette 3 colours 14/15 of sprites highlight/shadow what is under them, priority cells are
| normal, others shadowed, sprite colour 14 never darkens (plutiedev shadow-highlight)
s_sh:
	PLANES
	REG 0x8C89
	COPY CRAMW, shpal, 64
	COPY VWS, sp_sh, (sp_sh_end-sp_sh)/2
	END
| interlace 2: 8x16 cells (genvdp), tile n at n*64 (blastem, gpgx), sprite y in half lines
s_im2:
	PLANES 0x20
	REG 0x8C87
	COPY VWS, sp_im2, (sp_im2_end-sp_im2)/2
	END
s_v30:
	PALONLY
	PLANES
	SHOW 0x5C
	END
| hints every 32 lines: backdrop and display enable change mid frame (writes land in hblank)
| left out: cram dots (the 68k/vdp phase drifts every frame) and scroll/table registers
| (the race with the next line's hblank fetches is undocumented)
s_raster:
	PLANES
	REG 0x8A1F
	HINTS hl_raster
	END
hl_raster:
	.word 0x8701, 0x8711, 0x8134, 0x8174, 0x8733, 0x8F02, 0x8725, 0x8F02, 0x8F02

| sprites: a 4x4 sprite uses tiles $40-$4f, operators are 2x2 at $60 (colour 14) and $64 (colour 15)
| first sprite in the list wins a pixel, then its priority bit is compared to the planes
sp_prio:
	SPR 20, 20, 15, 1, 0x0040
	SPR 36, 36, 15, 2, 0x8040+0x2000
	SPR 100, 20, 15, 3, 0x8040+0x4000
	SPR 116, 36, 15, 4, 0x0040+0x6000
	SPR 180, 100, 15, 5, 0x8040
	SPR 200, 100, 15, 6, 0x0040+0x2000
	SPR 260, 150, 10, 7, 0x0040+0x1800
	SPR 270, 160, 10, 0, 0x8040+0x0800
sp_prio_end:
| link order 0 3 1 5 2 4, each overlaps the next in x
sp_order:
	SPR 40, 60, 15, 3, 0x0040
	SPR 56, 64, 15, 5, 0x2040
	SPR 72, 68, 15, 4, 0x4040
	SPR 88, 72, 15, 1, 0x6040
	SPR 104, 76, 15, 0, 0x0840
	SPR 120, 80, 15, 2, 0x1040
sp_order_end:
| every size, flips and palettes cycle
	.macro SIZES tile
	.set s, 0
	.rept 16
	SPR 8+(s%8)*38, 24+(s/8)*48, s, (s+1)%16, \tile+((s&3)<<13)+((s&3)<<11)
	.set s, s+1
	.endr
	.endm
sp_sizes:
	SIZES 0x40
sp_sizes_end:
sp_im2:
	SIZES 0x20
sp_im2_end:
| x = 0 masks later sprites on its lines (genvdp masking mode 1), only once a sprite with x != 0
| came before it on the line or the previous line hit the dot limit (gpgx render_obj)
| band 1 (y 16-31): mask first on the line, band 2 (y 48-63): mask after a sprite,
| band 3 (y 80-95): mask first, but lines 72-79 overflow (11 32-pixel sprites = 352 dots)
sp_mask:
	SPR -128, 16, 5, 1, 0x0040
	SPR 40, 16, 5, 2, 0x0044
	SPR 80, 48, 5, 3, 0x2040
	SPR -128, 48, 5, 4, 0x0040
	SPR 120, 48, 5, 5, 0x0044
	.set s, 0
	.rept 11
	SPR s*24, 72, 12, 6+s, 0x4040
	.set s, s+1
	.endr
	SPR -128, 80, 5, 17, 0x0040
	SPR 160, 80, 5, 0, 0x0044
sp_mask_end:
| h40: 20 sprites and 320 dots per line, h32: 16 and 256 (genvdp, plutiedev sprites)
| band 1 (y 16-23): 22 8x8 sprites, the last ones drop; band 2 (y 40-47): a 16 pixel sprite then
| 32 pixel ones, the dot limit cuts one mid sprite; band 3 (y 64-71): off screen sprites still count
sp_limit:
	.set s, 0
	.rept 22
	SPR 10+s*12, 16, 0, s+1, 0x0040+s%16
	.set s, s+1
	.endr
	SPR 4, 40, 4, 23, 0x2040
	.set s, 0
	.rept 10
	SPR 20+s*28, 40, 12, 24+s, 0x2040+s%4*4
	.set s, s+1
	.endr
	.set s, 0
	.rept 18
	SPR -100, 64, 0, 34+s, 0x4040
	.set s, s+1
	.endr
	.set s, 0
	.rept 4
	SPR 40+s*40, 64, 0, 52+s, 0x6041+s
	.set s, s+1
	.endr
	SPR 0, 300, 0, 0, 0
sp_limit_end:
sp_sh:
	SPR 40, 40, 5, 1, 0x6060
	SPR 80, 40, 5, 2, 0xE060
	SPR 40, 80, 5, 3, 0x6064
	SPR 80, 80, 5, 4, 0xE064
	SPR 120, 40, 15, 5, 0x6040
	SPR 160, 40, 15, 6, 0xE040
	SPR 200, 40, 15, 7, 0x2040
	SPR 240, 40, 15, 8, 0xA040
	SPR 120, 100, 5, 9, 0x6060
	SPR 124, 104, 15, 10, 0x2040
	SPR 200, 110, 5, 11, 0x6064
	SPR 196, 106, 15, 0, 0xA040
sp_sh_end:

| colours are unique per entry so a palette independent hash still sees every palette choice
palette:
	.set i, 0
	.rept 64
	.word (((i*3)&7)<<9)+((i>>3)<<5)+((i&7)<<1)
	.set i, i+1
	.endr
| shadow/highlight scene: r odd, b 0 or 1 keeps normal, shadow and highlight colours all distinct
shpal:
	.set i, 0
	.rept 64
	.word ((i>>5)<<9)+(((i>>2)&7)<<5)+(((i&3)*2+1)<<1)
	.set i, i+1
	.endr

| tiles $40-$4f: pixel (x, y) = c ? c + 3*(k%5) : 0 with c = (x+2y+k)%4, asymmetric for flips
| $51-$5f solid colour 1-15, $60-$63 colour 14, $64-$67 colour 15
tiles:
	.set k, 0
	.rept 16
	.set y, 0
	.rept 8
	.set row, 0
	.set x, 0
	.rept 8
	.set c, (x+2*y+k)%4
	.set row, (row<<4)+(((c+3)/4)*(c+3*(k%5)))
	.set x, x+1
	.endr
	.long row
	.set y, y+1
	.endr
	.set k, k+1
	.endr
	.set k, 0
	.rept 16
	.rept 8
	.long k*0x11111111
	.endr
	.set k, k+1
	.endr
	.rept 32
	.long 0xEEEEEEEE
	.endr
	.rept 32
	.long 0xFFFFFFFF
	.endr
tiles_end:

font:
	.include "font.s"
	.even
