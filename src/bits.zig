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
    // TODO: aarch64 bic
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

/// If the last sequence ends outside of `sequences` mask, returns `1`.
/// Otherwise, returns `0`.
pub fn isLastSequenceUnclosed(sequences: u64) u64 {
    // TODO: test

    // If the highest bit (bit 63 starting from 0) is set,
    // the shift moves it to the lowest bit, so the result becomes `1`.
    // Otherwise, it becomes `0`
    return sequences >> 63;
}
