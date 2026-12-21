	.equ PAD2, 0xA10005
	.equ PADC2, 0xA1000B

padtests:
| control pad protocol with no button held (gen-hw.txt 3.x, plutiedev controllers):
| th=1 ?1CBRLDU, th=0 ?0SA00DU; a 6-button pad answers the 3rd th low with ?0SA0000,
| the 4th th high with ?1CBMXYZ and the 4th low with ?0SA1111, then 3-button values again;
| the pad type is taken from the 3rd low (got 30 = 6-button, 33 = 3-button)
	lea PAD,a2
	lea PADC,a3
	move.b #0x40,(a3)
	bsr padrst
	bsr thlo
	move.l d0,d4
	bsr thhi
	move.l d0,d6
	bsr thlo
	bsr thhi
	bsr thlo
	moveq #0x0F,d5
	and.b d0,d5
	seq d5				| d5 = ff on a 6-button pad
	move.l d4,d1
	lsl.w #8,d1
	move.b d0,d1
	move.l d1,d4			| d4 = 1st low << 8 | 3rd low
	bsr thhi
	move.l d0,d7
	bsr thlo
	lsl.w #8,d7
	move.b d0,d7			| d7 = 4th high << 8 | 4th low
	bsr thhi
	bsr thlo
	move.l d0,d3			| 5th low
	move.l d6,d0
	move.l #0x7F,d1
	CHECK "PAD TH=1 ?1CBRLDU", 0
	move.l d4,d0
	move.l #0x3333,d1
	tst.b d5
	beq.s 1f
	move.l #0x3330,d1
1:	CHECK "PAD 1ST/3RD TH LOW ID", 0
	move.l d7,d0
	move.l #0x7F33,d1
	tst.b d5
	beq.s 1f
	move.l #0x7F3F,d1
1:	CHECK "PAD 3RD HIGH/4TH LOW", 0
	move.l d3,d0
	moveq #0x33,d1
	CHECK "PAD 5TH TH LOW 3BTN", 0
| the 6-button counter clears when th stays put: ~8192 68k cycles (gen-hw.txt, "probably
| less"), 1.04 ms in blastem, 1.5 ms in sega's pad notes; 0.35 ms must keep it, 2.5 ms not
	bsr padrst
	bsr thlo
	bsr thhi
	bsr thlo
	bsr thhi
	moveq #5,d7
	bsr wlines
	bsr thlo
	moveq #0x33,d1
	tst.b d5
	beq.s 1f
	moveq #0x30,d1
1:	CHECK "6BTN KEPT AFTER 0.35MS", 0
	bsr padrst
	bsr thlo
	bsr thhi
	bsr thlo
	bsr thhi
	bsr wait40
	bsr thlo
	moveq #0x33,d1
	CHECK "6BTN RESET AFTER 2.5MS", 0
| th made an input while low: the pad still sees th=0 for ~172 mclk (gpgx, measured on a
| mk-1650; blastem slow rise 30 cycles), then the pull-up gives th=1 (gen-hw.txt 2.x)
	bsr padrst
	bsr thlo
	moveq #0,d1
	moveq #0,d0
	move.b d1,(a3)
	move.b (a2),d0			| 8 cycles after the control write
	moveq #20,d1
1:	dbf d1,1b
	moveq #0x3F,d1
	and.l d1,d0
	moveq #0x33,d1
	CHECK "PAD TH INPUT LAG", 0
	moveq #0,d0
	move.b (a2),d0
	move.l #0x7F,d1
	CHECK "PAD TH INPUT PULLUP", 0
| the control register reads back as written (gen-hw.txt 2.x)
	moveq #0,d0
	move.b (a3),d0
	lsl.w #8,d0
	move.b #0x40,(a3)
	move.b (a3),d0
	move.l #0x0040,d1
	CHECK "PAD CTRL READBACK", 0
| data reads give output pins and bit 7 from the latch, input pins from the pad
| (gpgx io_ctrl.c: d7 returns what was written; blastem get_output_value)
	bsr padrst
	move.b #0xC0,(a2)
	nop
	nop
	moveq #0,d0
	move.b (a2),d0
	lsl.w #8,d0
	move.b #0x8C,(a2)
	nop
	nop
	move.b (a2),d0
	move.l #0xFFB3,d1
	CHECK "PAD DATA OUT READBACK", 0
	move.b #0x40,(a2)
| port 2 with th low: 33 with a pad, 3F when empty (pull-ups, plutiedev controllers);
| ours, blastem and gpgx all plug a pad in port 2 by default, so a pad is required
	move.b #0x40,PADC2
	move.b #0x40,PAD2
	bsr wait40
	move.b #0,PAD2
	nop
	nop
	moveq #0x3F,d0
	and.b PAD2,d0
	move.b #0x40,PAD2
	moveq #0x33,d1
	CHECK "PAD2 TH=0 WITH PAD", 0
	rts

| th high, then 5 ms so a 6-button pad starts its cycle over, even with a reset
| timeout too long for 6BTN RESET (2.5 ms) to see
padrst:	move.b #0x40,(a2)
	moveq #79,d7
	bra wlines

| th low/high on port 1 (a2), d0 = data read a few nops later
thlo:	move.b #0,(a2)
	bra.s 1f
thhi:	move.b #0x40,(a2)
1:	nop
	nop
	moveq #0,d0
	move.b (a2),d0
	rts
