SECTIONS
{
	. = 0;
	.text : { *(.text) *(.rodata) }
	/DISCARD/ : { *(*) }
}
