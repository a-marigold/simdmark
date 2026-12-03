//! Utils for bit masks.

const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");

const native_arch = builtin.target.cpu.arch;

/// For each sequence of bits set to 1 in `mask`, leaves
/// only the rightmost (least significant) bit of the sequence.
pub inline fn getSequenceStarts(mask: u64) u64 {
    // 0110111100000000 M - Mask
    // 1101111000000000 S = M << 1
    // 0010000111111111 I = ~S
    // 0010000100000000 M & I
    return mask & ~(mask << 1);
}
test getSequenceStarts {
    {
        const expected =
            0b0010_0001;
        const mask =
            0b0110_0111;

        try testing.expectEqual(expected, getSequenceStarts(mask));
    }
    {
        const expected =
            0b0010_0001_0000_0000;
        const mask =
            0b0110_1111_0000_0000;

        try testing.expectEqual(expected, getSequenceStarts(mask));
    }

    try testing.expectEqual(0, getSequenceStarts(0));
}

/// For each sequence of bits set to 1 in `mask`, leaves
/// only the leftmost (most significant) bit of the sequence,
/// but **shifted to the left by 1**.
pub inline fn getSequenceEnds(mask: u64, starts: u64) u64 {
    // Addition carries `starts` bits to the left:
    // 00011100 +
    // 00000100 =
    // 00100000
    return mask + starts;
}
test getSequenceEnds {
    {
        const expected =
            0b1000_1000;
        const mask =
            0b0110_0111;
        const starts =
            0b0010_0001;

        try testing.expectEqual(expected, getSequenceEnds(mask, starts));
    }
    {
        const expected =
            0b1001_0000_0000_0000;
        const mask =
            0b0110_1111_0000_0000;
        const starts =
            0b0010_0001_0000_0000;

        try testing.expectEqual(expected, getSequenceEnds(mask, starts));
    }

    try testing.expectEqual(0, getSequenceEnds(0, 0));
}

// TODO: update docs:
/// Returns a mask only those of starts of mask sequences,
/// which end at ends of `filtered_ends`.
///
/// `all_ends` is a mask of all ends of sequences from `getMaskEnds`.
/// `starts` is a mask of all starts of sequences from `getMaskStarts`.
///
/// `filtered_ends` is a mask of ends, starts of which to find.
pub inline fn startsFromSequenceEnds(all_starts: u64, all_ends: u64, filtered_ends: u64) u64 {
    switch (native_arch) {
        .x86_64 => {
            // If a `filtered_ends` bit's set to 1 (i.e, bit of a filtered end),
            // extracts that 1. If the bit's set to 0 (i.e, end is filtered out), extracts 0.
            // Then `depositBits` lays out this 1 and 0 to an index of start,
            // and if it's 0, the bit of start also becomes filtered out
            const extracted_filtered_ends = x64.extractBits(filtered_ends, all_ends);

            const filtered_starts = x64.depositBits(all_starts, extracted_filtered_ends);
            return filtered_starts;
        },
        else => unreachable,
    }
}

/// Sets all bits to 1 from every bit of `starts`
/// to every bit `ends` that is set to 1 (doesn't include ends).
///
/// `ends` contains shifted ends like ones that `getSequenceEnds` returns.
///
/// Example:\
/// `00010001` - Starts\
/// `10000100` - Ends\
/// `01110011` - Result
pub inline fn sequencesFromPositions(starts: u64, ends: u64) u64 {
    return ends - starts;
}
test sequencesFromPositions {
    {
        const expected =
            0b0110_0111;
        const starts =
            0b0010_0001;
        const ends =
            0b1000_1000;

        try testing.expectEqual(expected, sequencesFromPositions(starts, ends));
    }
    {
        const expected =
            0b0110_1111_0000_0000;
        const starts =
            0b0010_0001_0000_0000;
        const ends =
            0b1001_0000_0000_0000;

        try testing.expectEqual(expected, sequencesFromPositions(starts, ends));
    }

    try testing.expectEqual(0, sequencesFromPositions(0, 0));
}

/// Deletes the rightmost (least significant) bit set to 1.
///
/// If `bits = 0`, returns 0.
pub inline fn omitTrailBit(bits: u64) u8 {
    return bits & (bits -% 1);
}
test omitTrailBit {
    try testing.expectEqual(0b1111_1110, omitTrailBit(0b1111_1111));
    try testing.expectEqual(0b0011_0000, omitTrailBit(0b0011_1000));
    try testing.expectEqual(0, omitTrailBit(0b0000_0100));

    try testing.expectEqual(0, omitTrailBit(0));
}

/// Returns the low nibble of `byte`.
pub inline fn getLowNibble(byte: u8) u8 {
    return byte & 0b00001111;
}
test getLowNibble {
    try testing.expectEqual(0b0001, getLowNibble(0b0000_0001));
    try testing.expectEqual(0b0101, getLowNibble(0b0000_0101));
    try testing.expectEqual(0b1001, getLowNibble(0b1100_1001));

    try testing.expectEqual(0, getLowNibble(0));
}

/// Returns the high nibble of `byte`.
pub inline fn getHighNibble(byte: u8) u8 {
    return byte >> 4;
}
test getHighNibble {
    try testing.expectEqual(0b0001, getHighNibble(0b0001_0000));
    try testing.expectEqual(0b0101, getHighNibble(0b0101_0000));
    try testing.expectEqual(0b1001, getHighNibble(0b1001_0111));

    try testing.expectEqual(0, getHighNibble(0));
}

const x64 = struct {
    /// Extracts bits from `src` where `mask` has 1
    /// and packs them to the least significant bits of result.
    ///
    /// Example:
    /// 1. src = 11011011, mask = 10010000
    /// 2. Extracts **1**10**1**1011
    /// 3. Result - 00000110
    inline fn extractBits(src: u64, mask: u64) u64 {
        return asm ("pext %[mask], %[src], %[result]"
            : [result] "=x" (-> u64),
            : [src] "x" (src),
              [mask] "x" (mask),
        );
    }

    /// Deposits values of bits from `extracted_bits`
    /// to bits of `dests` (destinations), where 1 is placed.
    ///
    /// Example:
    /// 1. dests = 01001001, extracted = 00000110
    /// 2. The first bit in `extracted` is 0, so the leftmost 1
    ///    of `dests` becomes 0. The next two `extracted` bits are 1,
    ///    so the next two 1 in `dests` remain unchanged.
    /// 3. Result - 01001000
    inline fn depositBits(dests: u64, extracted_bits: u64) u64 {
        return asm ("pdep %[dests], %[extracted_bits], %[result]"
            : [result] "=x" (-> u64),
            : [extracted_bits] "x" (extracted_bits),
              [dests] "x" (dests),
        );
    }
};
