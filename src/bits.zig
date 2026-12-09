//! Utils for bit masks.

const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");

const native_arch = builtin.target.cpu.arch;

// TODO: `inline for` in tests doesn't help with finding the failed case

/// For each sequence of bits set to 1 in `mask`, leaves
/// only the rightmost (least significant) bit of the sequence.
pub fn getSequenceStarts(mask: u64) u64 {
    // 01100111 M
    // 11001110 M1 = M << 1
    // 00100001 S = M & ~M1 (Starts)
    return mask & ~(mask << 1);
}
test getSequenceStarts {
    // Amount of bits by which to shift a byte
    // so it moves to the very high bits of `u64`
    const u64_high_byte_start = 64 - 8;

    const cases = .{
        .{
            .mask = 0b0110_1111,
            .starts = 0b0010_0001,
        },
        .{
            .mask = 0b1000_0111 << u64_high_byte_start,
            .starts = 0b1000_0001 << u64_high_byte_start,
        },
        .{
            .mask = ~@as(u64, 0), // All bits are 1
            .starts = 0b0000_0001,
        },
        .{ .mask = 0, .starts = 0 },
    };

    inline for (cases) |case| {
        const starts = getSequenceStarts(case.mask);
        try testing.expectEqual(case.starts, starts);
    }
}

/// For each sequence of bits set to 1 in `mask`, leaves
/// only the leftmost (most significant) bit of the sequence,
/// but **shifted to the left by 1**.
///
/// Returns a tuple with elements:
/// 1. `u64` - the resulting mask of ends
/// 2. `u1` - bit, which equals 1 if one of sequences ends beyond `u64`
pub fn getSequenceEnds(mask: u64, starts: u64) struct { u64, u1 } {
    // Addition carries `starts` bits to the left:
    //  11100011 +
    //  00100001 =
    // 100000100
    // ^-- overflow, so returned overflow bit is 1
    return @addWithOverflow(mask, starts);
}
test getSequenceEnds {
    // Amount of bits by which to shift a byte
    // so it moves to the very high bits of `u64`
    const u64_high_byte_start = 64 - 8;

    const cases = .{
        .{
            .is_ended_at_bound = 0,
            .mask = 0b0110_0111 << u64_high_byte_start,
            .starts = 0b0010_0001 << u64_high_byte_start,
            .ends = 0b1000_1000 << u64_high_byte_start,
        },
        .{
            .is_ended_at_bound = 1,
            .mask = 0b1110_0111 << u64_high_byte_start,
            .starts = 0b0010_0001 << u64_high_byte_start,
            .ends = 0b0000_1000 << u64_high_byte_start,
        },
        .{
            .is_ended_at_bound = 1,
            .mask = ~@as(u64, 0), // All bits are 1
            .starts = 0b0000_0001,
            .ends = 0b0000_0000,
        },
        .{ .is_ended_at_bound = 0, .mask = 0, .starts = 0, .ends = 0 },
    };

    inline for (cases) |case| {
        const ends, const is_ended_at_bound = getSequenceEnds(case.mask, case.starts);

        try testing.expectEqual(case.ends, ends);
        try testing.expectEqual(case.is_ended_at_bound, is_ended_at_bound);
    }
}

/// Sets all bits to 1 from every bit of `starts`
/// to every bit `ends` that is set to 1 (doesn't include ends).
///
/// - `starts` is a mask similar to what `getSequenceStarts` returns.
/// - `ends` is a mask similar to what `getSequenceEnds` returns.
pub inline fn sequencesFromPositions(starts: u64, ends: u64) u64 {
    return ends -% starts;
}
test sequencesFromPositions {
    // Amount of bits by which to shift a byte
    // so it moves to the very high bits of `u64`
    const u64_high_byte_start = 64 - 8;

    const cases = .{
        .{
            .mask = 0b0110_0111,
            .starts = 0b0010_0001,
            .ends = 0b1000_1000,
        },
        .{
            .mask = 0b1110_0111 << u64_high_byte_start,
            .starts = 0b0010_0001 << u64_high_byte_start,
            .ends = 0b0000_1000 << u64_high_byte_start,
        },
        .{
            .mask = ~@as(u64, 0), // All bits are 1
            .starts = 0b0000_0001,
            .ends = 0b0000_0000,
        },
        .{ .mask = 0, .starts = 0, .ends = 0 },
    };

    inline for (cases) |case| {
        const mask = sequencesFromPositions(case.starts, case.ends);
        try testing.expectEqual(case.mask, mask);
    }
}

// TODO: update docs:
/// Returns a mask only of those starts of mask sequences,
/// which end at ends of `filtered_ends`.
///
/// - `all_starts` is a mask that `getSequenceStarts` returns.
/// - `all_ends` is a mask that `getSequenceEnds` returns.
/// - `filtered_ends` is a mask of ends, starts of which to be found.
pub fn startsFromSequenceEnds(all_starts: u64, all_ends: u64, filtered_ends: u64) u64 {
    switch (native_arch) {
        .x86_64 => {
            // If a `filtered_ends` bit is set to 1 (bit of end isn't filtered out), extracts that 1.
            // If it's set to 0 (bit of end is filtered out), extracts 0.
            // Then `depositBits` moves this 1 or 0 to a bit of `filtered_starts`,
            // and if it's 0, the bit of start also becomes filtered out
            const extracted_filtered_ends = x64.extractBits(filtered_ends, all_ends);

            const filtered_starts = x64.depositBits(extracted_filtered_ends, all_starts);
            return filtered_starts;
        },
        else => comptime unreachable,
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

const x64 = struct {
    /// Extracts bits from `src` where `mask` has 1
    /// and moves them to the least significant bits of the result.
    ///
    /// Example:
    /// 1. src = `11011011`, mask = `10010100`
    /// 2. Extracts `(1)10(1)1(0)11`
    /// 3. Result - `00000110`
    inline fn extractBits(src: u64, mask: u64) u64 {
        // TODO: `pext` causes a fail in the self-hosted zig backend. Use LLVM to compile it

        return asm ("pext %[mask], %[src], %[result]"
            : [result] "=x" (-> u64),
            : [src] "x" (src),
              [mask] "x" (mask),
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
        // TODO: `pdep` causes a fail in the self-hosted zig backend. Use LLVM to compile it

        return asm ("pdep %[destinations], %[extracted_bits], %[result]"
            : [result] "=x" (-> u64),
            : [extracted_bits] "x" (extracted_bits),
              [destinations] "x" (destinations),
        );
    }
};
