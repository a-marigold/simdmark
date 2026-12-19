//! Utils for bit masks.

const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");

const native_arch = builtin.target.cpu.arch;

// TODO: `inline for` in tests doesn't help with finding the failed case

/// For each sequence of bits set to 1 in `sequences` bitmask, leaves
/// only the rightmost (least significant) bit of the sequence.
pub fn getSequenceStarts(sequences: u64) u64 {
    // 01100111 SQ
    // 11001110 SQ1 = SQ << 1
    // 00100001 S = SQ & ~SQ1 (Starts)
    return sequences & ~(sequences << 1);
}
test getSequenceStarts {
    // Amount of bits by which to shift a byte
    // so it moves to the very high bits of `u64`
    const u64_high_byte_start = 64 - 8;

    const cases = .{
        .{
            .sequences = 0b0110_1111,
            .starts = 0b0010_0001,
        },
        .{
            .sequences = 0b1000_0111 << u64_high_byte_start,
            .starts = 0b1000_0001 << u64_high_byte_start,
        },
        .{
            .sequences = ~@as(u64, 0), // All bits are 1
            .starts = 0b0000_0001,
        },
        .{ .sequences = 0, .starts = 0 },
    };

    inline for (cases) |case| {
        const starts = getSequenceStarts(case.sequences);
        try testing.expectEqual(case.starts, starts);
    }
}

/// For each sequence of bits set to 1 in `sequences`, leaves
/// only the leftmost (most significant) bit of the sequence,
/// but also **shifted to the left by 1**
/// (this is because of how carrying works in addition).
///
/// Sequences which don't have corresponding start bits in
/// `starts` remain unchanged in the resulting mask.
///
/// Returns a tuple with elements:
/// 1. `u64` - the resulting mask of ends
/// 2. `u1` - bit, which equals 1 if one of sequences ends beyond `u64`
pub fn getSequenceEnds(sequences: u64, starts: u64) struct { u64, u1 } {
    // Addition carries `starts` bits to the left:
    //  11100011 +
    //  00100001 =
    // 100000100
    // ^-- overflow, so returned overflow bit is 1
    return @addWithOverflow(sequences, starts);
}
test getSequenceEnds {
    // Amount of bits by which to shift a byte
    // so it moves to the very high bits of `u64`
    const u64_high_byte_start = 64 - 8;

    const cases = .{
        .{
            .is_ended_at_bound = 0,
            .sequences = 0b0110_0111 << u64_high_byte_start,
            .starts = 0b0010_0001 << u64_high_byte_start,
            .ends = 0b1000_1000 << u64_high_byte_start,
        },
        .{
            .is_ended_at_bound = 1,
            .sequences = 0b1110_0111 << u64_high_byte_start,
            .starts = 0b0010_0001 << u64_high_byte_start,
            .ends = 0b0000_1000 << u64_high_byte_start,
        },
        .{
            .is_ended_at_bound = 0,
            // The first sequence doesn't have a corresponding start bit
            .sequences = 0b0111_0011,
            .starts = 0b0001_0000,
            .ends = 0b1000_0011,
        },
        .{
            .is_ended_at_bound = 1,
            .sequences = ~@as(u64, 0), // All bits are 1
            .starts = 0b0000_0001,
            .ends = 0b0000_0000,
        },
        .{ .is_ended_at_bound = 0, .sequences = 0, .starts = 0, .ends = 0 },
    };

    inline for (cases) |case| {
        const ends, const is_ended_at_bound = getSequenceEnds(case.sequences, case.starts);

        try testing.expectEqual(case.ends, ends);
        try testing.expectEqual(case.is_ended_at_bound, is_ended_at_bound);
    }
}

/// Sets all bits to 1 from every bit of `starts` to every bit of `ends`
///
/// Ends don't remain in the result.
///
/// Every start in `starts` **must** have a corresponding end in `ends`,
/// only if it isn't the last sequence end of which is beyond the mask.
pub inline fn sequencesFromPositions(starts: u64, ends: u64) u64 {
    return ends -% starts;
}
test sequencesFromPositions {
    // Amount of bits by which to shift a byte
    // so it moves to the very high bits of `u64`
    const u64_high_byte_start = 64 - 8;

    const cases = .{
        .{
            .sequences = 0b0110_0111,
            .starts = 0b0010_0001,
            .ends = 0b1000_1000,
        },
        .{
            .sequences = 0b1110_0111 << u64_high_byte_start,
            .starts = 0b0010_0001 << u64_high_byte_start,
            .ends = 0b0000_1000 << u64_high_byte_start,
        },
        .{
            .sequences = ~@as(u64, 0), // All bits are 1
            .starts = 0b0000_0001,
            .ends = 0b0000_0000,
        },
        .{ .sequences = 0, .starts = 0, .ends = 0 },
    };

    inline for (cases) |case| {
        const sequences = sequencesFromPositions(case.starts, case.ends);
        try testing.expectEqual(case.sequences, sequences);
    }
}

/// Deletes the rightmost (least significant) bit set to 1.
///
/// If `bits = 0`, returns 0.
pub fn omitTrailBit(bits: u64) u64 {
    return bits & (bits -% 1);
}
test omitTrailBit {
    try testing.expectEqual(0b1111_1110, omitTrailBit(0b1111_1111));
    try testing.expectEqual(0b0011_0000, omitTrailBit(0b0011_1000));
    try testing.expectEqual(0, omitTrailBit(0b0000_0100));

    try testing.expectEqual(0, omitTrailBit(0));
}

/// Returns the low nibble of `byte`.
pub fn getLowNibble(byte: u8) u8 {
    return byte & 0b00001111;
}
test getLowNibble {
    try testing.expectEqual(0b0001, getLowNibble(0b0000_0001));
    try testing.expectEqual(0b0101, getLowNibble(0b0000_0101));
    try testing.expectEqual(0b1001, getLowNibble(0b1100_1001));

    try testing.expectEqual(0, getLowNibble(0));
}

/// Returns the high nibble of `byte`.
pub fn getHighNibble(byte: u8) u8 {
    return byte >> 4;
}
test getHighNibble {
    try testing.expectEqual(0b0001, getHighNibble(0b0001_0000));
    try testing.expectEqual(0b0101, getHighNibble(0b0101_0000));
    try testing.expectEqual(0b1001, getHighNibble(0b1001_0111));

    try testing.expectEqual(0, getHighNibble(0));
}

/// Returns `u64` with the first bit set to the highest bit of `bits`.
///
/// That is, if the highest bit is 1, returns 1,
/// if it is 0, returns 0.
pub fn getHighBit(bits: u64) u64 {
    // TODO: test

    // If the highest bit (bit 63 starting from 0) is set,
    // the shift moves it to the lowest bit, so the result becomes `1`.
    // Otherwise, it becomes `0`
    return bits >> 63;
}

pub const x86 = struct {
    /// Returns a mask only of those starts,
    /// sequences of which end at ends of `filtered_ends`.
    ///
    /// - `starts` and `ends` are masks of all unfiltered positions.
    /// - `filtered_ends` is a mask of ends, starts of which to be found.
    pub fn filterSequenceStarts(starts: u64, ends: u64, filtered_ends: u64) u64 {
        // If a `filtered_ends` bit is set to 1 (bit of end isn't filtered out), extracts that 1.
        // If it's set to 0 (bit of end is filtered out), extracts 0.
        // Then `depositBits` moves this 1 or 0 to a bit of `filtered_starts`,
        // and if it's 0, the bit of start also becomes filtered out
        const extracted_filtered_ends = x86.extractBits(filtered_ends, ends);

        const filtered_starts = x86.depositBits(extracted_filtered_ends, starts);
        return filtered_starts;
    }

    /// Extracts bits from `src` where `mask` has 1
    /// and moves them to the least significant bits of the result.
    ///
    /// Example:
    /// 1. src = `11011011`, mask = `10010100`
    /// 2. Extracts `(1)10(1)1(0)11`
    /// 3. Result - `00000110`
    inline fn extractBits(src: u64, mask: u64) u64 {
        return asm ("pext %[mask], %[src], %[result]"
            : [result] "=r" (-> u64),
            : [src] "r" (src),
              [mask] "r" (mask),
        );
    }

    /// Deposits values of contiguous low bits of `extracted_bits`
    /// to bits of `destinations`, where 1 is placed.
    ///
    /// Example:
    /// 1. extracted = `00000110`, destinations = `01001001`.
    /// 2. The first bit in `extracted` is 0, so the leftmost 1
    ///    of `destinations` becomes 0. The next two `extracted` bits are 1,
    ///    so the next two 1 in `destinations` remain unchanged.
    /// 3. Result - `01001000`.
    inline fn depositBits(extracted_bits: u64, destinations: u64) u64 {
        return asm ("pdep %[destinations], %[extracted_bits], %[result]"
            : [result] "=r" (-> u64),
            : [extracted_bits] "r" (extracted_bits),
              [destinations] "r" (destinations),
        );
    }
};

pub const aarch64 = struct {
    /// Returns a mask containing only sequences which end at `filtered_ends`.
    pub fn filterSequences(sequences: u64, filtered_ends: u64) u64 {
        // `@bitReverse` is a single `rbit` on aarch64

        const reversed_sequences = @bitReverse(sequences);

        // Contains starts of now reversed `mask` sequences.
        // Shift by 1 is needed because reversed `filtered_ends`
        // are shifted by 1 to the right of sequences
        const reversed_sequence_starts = @bitReverse(filtered_ends) << 1;

        // Contains filtered ends of now reversed `mask` sequences,
        // but unfiltered sequences remain unchanged
        const reversed_sequence_ends = getSequenceEnds(reversed_sequences, reversed_sequence_starts);

        // Since `reversed_mask_ends` has 0 at filtered sequences
        // and 1 at unfiltered sequences, its inversion produces
        // a filter, where 1 is set at filtered sequences
        // and 0 is at unfiltered sequences
        const reversed_sequences_filter = ~reversed_sequence_ends;

        return @bitReverse(reversed_sequences & reversed_sequences_filter);
    }
};
