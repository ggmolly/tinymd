// evaluates "d0 == $10 && [player_x].w > 3" for conditions, watches and address boxes
// numbers are decimal, or hex after $ or 0x; names are registers then symbols; [a].b .w .l read the 68000 bus

pub fn eval(text: []const u8) ?u32 {
    _ = text;
    return null;
}
