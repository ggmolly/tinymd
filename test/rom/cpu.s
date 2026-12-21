cputests:
	bsr h32
	move.w #0x8104,(a6)
| cycle counts: m68000 user manual section 8, mulu/muls 38+2n (yacht.txt); refresh is removed at
| 2/128, but on hardware it may hide in internal cycles: tol = exp*2/128 for long internal ops
	TIMED "MULU #0", 38, 1, "moveq #0,d1", "mulu d1,d0", ""
	TIMED "MULU #FFFF", 70, 1, "move.w #0xFFFF,d1", "mulu d1,d0", ""
	TIMED "MULS #0", 38, 1, "moveq #0,d1", "muls d1,d0", ""
	TIMED "MULS #5555", 70, 1, "move.w #0x5555,d1", "muls d1,d0", ""
| divide timings: jorge cwik, exact cycle counts for divu/divs (verified on hardware)
	TIMED "DIVU 0/1", 136, 2, "moveq #0,d3; moveq #1,d1", "move.l d3,d0; divu d1,d0", "move.l d3,d0"
	TIMED "DIVU 100000/7", 118, 2, "move.l #100000,d3; moveq #7,d1", "move.l d3,d0; divu d1,d0", "move.l d3,d0"
	TIMED "DIVU FFFE0000/FFFF", 76, 1, "move.l #0xFFFE0000,d3; move.w #0xFFFF,d1", "move.l d3,d0; divu d1,d0", "move.l d3,d0"
	TIMED "DIVU OVERFLOW", 10, 0, "move.l #0xFFFF0000,d3; moveq #1,d1", "move.l d3,d0; divu d1,d0", "move.l d3,d0"
	TIMED "DIVS 100000/7", 132, 2, "move.l #100000,d3; moveq #7,d1", "move.l d3,d0; divs d1,d0", "move.l d3,d0"
	TIMED "DIVS -100000/7", 138, 2, "move.l #-100000,d3; moveq #7,d1", "move.l d3,d0; divs d1,d0", "move.l d3,d0"
	TIMED "DIVS OVERFLOW", 16, 0, "move.l #0x7FFFFFFF,d3; moveq #1,d1", "move.l d3,d0; divs d1,d0", "move.l d3,d0"
| branches, dbcc, scc: m68000 user manual table 8-11/8-12
	TIMED "DBF TAKEN", 10, 0, "", "moveq #1,d1; dbf d1,.+4", "moveq #1,d1"
	TIMED "DBF EXPIRED", 14, 0, "", "moveq #0,d1; dbf d1,.+4", "moveq #0,d1"
	TIMED "BRA.S", 10, 0, "", "bra.s .+4; nop", ""
	TIMED "BNE.S NOT TAKEN", 8, 0, "cmp.w d0,d0", "bne.s .+4; nop", "nop"
	TIMED "BNE.W NOT TAKEN", 12, 0, "cmp.w d0,d0", "bne.w .+6; nop", "nop"
	TIMED "ST D0", 6, 0, "", "st d0", ""
	TIMED "SF D0", 4, 0, "", "sf d0", ""
| movem 12+8n / 8+8n, shifts 8+2n (count mod 64), trap 34 + rte 20
	TIMED "MOVEM.L (A0),8R", 76, 0, "lea 0xFF2000,a0", "movem.l (a0),d0-d7", ""
	TIMED "MOVEM.L 8R,-(A0)", 72, 0, "lea 0xFF2100,a2", "move.l a2,a0; movem.l d0-d7,-(a0)", "move.l a2,a0"
	TIMED "LSL.L #8", 24, 0, "", "lsl.l #8,d0", ""
	TIMED "ASL.L D1=63", 134, 2, "moveq #63,d1", "asl.l d1,d0", ""
	TIMED "TRAP+RTE", 54, 0, "", "trap #0", ""
	TIMED "MOVE.L (A0)+,(A1)+", 20, 0, "lea 0xFF2000,a0; lea 0xFF3000,a1", "move.l (a0)+,(a1)+", ""
	TIMED "ABCD -(A0),-(A1)", 18, 0, "lea 0xFF2100,a0; lea 0xFF3100,a1", "abcd -(a0),-(a1)", ""
	TIMED "MOVE.W ABS.L,D0", 16, 0, "", "move.w 0xFF2000,d0", ""
	TIMED "EXG D0,D1", 6, 0, "", "exg d0,d1", ""
	TIMED "CLR.L D0", 6, 0, "", "clr.l d0", ""
| exceptions + rte 20 (m68000 user manual table 8-14, yacht.txt exception section)
	TIMED "CHK TRAP+RTE", 60, 0, "moveq #-1,d0; moveq #5,d1", "chk d1,d0", ""
	TIMED "CHK NO TRAP", 10, 0, "moveq #3,d0; moveq #5,d1", "chk d1,d0", ""
	TIMED "DIV BY 0+RTE", 58, 0, "moveq #0,d1", "divu d1,d0", ""
	TIMED "TRAPV+RTE", 54, 0, "move #2,ccr", "trapv", ""
	TIMED "TRAPV NO TRAP", 4, 0, "move #0,ccr", "trapv", ""
| illegal 34 + addq.l #2,2(sp) 12+12 (ea d16 long) + rte 20
	TIMED "ILLEGAL+SKIP+RTE", 78, 0, "", "illegal", ""
| dram refresh steals 2 of every 128 cycles (railgun wiki Mega_Drive, blastem genesis.c):
| 128/126 = 10159 per 10000; tol 1 = one hv unit of jitter, 2/120 or 2/130 fail
	lea rloop(pc),a0
	bsr timeit
	move.l d0,-(sp)
	lea rnone(pc),a0
	bsr timeit
	move.l (sp)+,d1
	sub.l d0,d1
	mulu #10000,d1
	addi.l #14492,d1
	divu #28984,d1			| 82812 nominal cycles in h32 units
	moveq #0,d0
	move.w d1,d0
	move.l #10159,d1
	CHECK "REFRESH PER 10000", 1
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
| 2-word prefetch: move.w d1,(a0) is "nw np" (yacht.txt), so the next word is already
| queued when the write lands but the one after it is fetched later
	lea BUF,a0
	lea smc(pc),a1
	moveq #3,d0
1:	move.w (a1)+,(a0)+
	dbf d0,1b
	lea BUF+2,a0
	move.w #0x7001,d1		| moveq #1,d0 over the queued word
	jsr BUF
	moveq #0,d1
	CHECK "PREFETCH SMC QUEUED", 0
	lea BUF+4,a0
	move.w #0x7401,d1		| moveq #1,d2 over the word not yet fetched
	jsr BUF
	move.l d2,d0
	moveq #1,d1
	CHECK "PREFETCH SMC AFTER", 0
	rts
smc:	move.w d1,(a0)
	moveq #0,d0
	moveq #0,d2
	rts
rloop:	move.w #599,d7
1:	.rept 32
	nop
	.endr
	dbf d7,1b
rnone:	rts
