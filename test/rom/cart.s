| cartridge hardware: sega ssf2 mapper and header sram (fix.zig pads the rom to 5 MB like ssf2,
| page p >= 1 starts with the word 0x5000 | p)
| mapper: emu-docs ssf2.txt, plutiedev beyond-4mb: a130f3-a130ff pick the 512 KB page of banks 1-7
| sram: plutiedev saving-sram, gen-hw.txt 4.3: a130f1 bit 0 maps sram over the rom at $200000,
| bit 1 write protects it (ssf2.txt); every value is set explicitly as power-on state is undocumented

	.equ SRAMCTL, 0xA130F1
	.equ SRAM, 0x200001

carttests:
	bsr ident
	bsr idmask
	move.l #0xFE,d1
	CHECK "SSF2 BANKS 1-7 IDENTITY", 0

	move.b #8,0xA130F3		| ssf2.txt: page 8 is outside the 4 MB the 68k sees
	moveq #0,d0
	move.w 0x080000,d0
	move.l #0x5008,d1
	CHECK "SSF2 BANK 1 PAGE 8", 0

	move.b #9,0xA130FF
	moveq #0,d0
	move.w 0x380000,d0
	move.l #0x5009,d1
	CHECK "SSF2 BANK 7 PAGE 9", 0

	move.b #0,0xA130F3		| page 0 seen twice: first word of the vector table
	moveq #0,d0
	move.w 0x080000,d0
	move.l #0x00FF,d1
	CHECK "SSF2 BANK 1 PAGE 0", 0

	bsr idmask			| a bank register only moves its own window
	move.l #0x7C,d1
	CHECK "SSF2 BANKS 2-6 KEPT", 0
	bsr ident

	move.b #0,SRAMCTL		| sram off: the rom page under it shows
	moveq #0,d0
	move.w SRAM-1,d0
	move.l #0x5004,d1
	CHECK "SRAM OFF SHOWS ROM", 0

	move.b #1,SRAMCTL		| header 'RA' f8 20: 8 bit sram on odd bytes
	move.b #0x5A,SRAM
	move.b #0xA5,SRAM+2
	moveq #0,d0
	move.b SRAM,d0
	lsl.w #8,d0
	move.b SRAM+2,d0
	move.l #0x5AA5,d1
	CHECK "SRAM ODD BYTES RW", 0

	move.b #0,SRAMCTL		| writes go to the rom while sram is off, sram keeps its data
	move.b #0x11,SRAM
	move.b #1,SRAMCTL
	moveq #0,d0
	move.b SRAM,d0
	move.l #0x5A,d1
	CHECK "SRAM OFF KEEPS DATA", 0

	move.b #3,SRAMCTL		| ssf2.txt bit 1: write protect
	move.b #0x22,SRAM
	moveq #0,d0
	move.b SRAM,d0
	move.l #0x5A,d1
	CHECK "SRAM WRITE PROTECT", 0
	move.b #0,SRAMCTL
	rts

| banks 1-7 -> pages 1-7
ident:	lea 0xA130F3,a1
	moveq #1,d3
1:	move.b d3,(a1)
	addq.l #2,a1
	addq.b #1,d3
	cmpi.b #8,d3
	bne.s 1b
	rts

| -> d0 bit b set for each bank 1-7 that shows its own page marker
idmask:	moveq #0,d0
	moveq #7,d3
	movea.l #0x380000,a1
1:	move.w (a1),d2
	subi.w #0x5000,d2
	cmp.w d3,d2
	bne.s 2f
	bset d3,d0
2:	suba.l #0x80000,a1
	subq.w #1,d3
	bne.s 1b
	rts
