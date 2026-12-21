| d0 = pad 1 buttons pressed since the last call: bits 0-5 up down left right b c, 6 a, 7 start
| PADL keeps the buttons of the last call, port 1 th must be an output
joy:	lea 0xA10003,a0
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
