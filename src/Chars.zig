//! Bitmasks of Markdown chars used by `Tokenizer`.
//!
//! This struct merely classifies chars, but doesn't apply any other logic.
const Chars = @This();

const std = @import("std");
const simd = std.simd;
const bits = @import("bits.zig");
const vec = @import("vec.zig");

control: u64,
bullets: u64,
delimiters: u64,
blockquotes: u64,
hashes: u64,
/// `-` of horizontal rules and setext headings.
dashes: u64,
/// `=` of setext headings.
equal_signs: u64,
digits: u64,
new_lines: u64,
whitespaces_no_newline: u64,

// TODO: sync the docs
/// Used to classify Markdown chars with vector shuffle instruction.
///
/// Indexes of tables are low or high nibbles of Markdown chars,
/// and values at indexes are unique flags of char groups.
///
/// To isolate classified chars of a specific group,
/// the unique flag of that group is used (e.g, `chars_vec & CONTROL_FLAG`).
/// Some chars belong to multiple different groups purposely.
///
/// Char groups:
/// - Control chars of Markdown and raw HTML (`!`, `#`, `(`, `)`, `[`, `]`, `<`, `>`, `*`, `_`, `&`).
/// - List bullets (`-`, `+`, `*`).
/// - List delimiters (`.`, `)`)
/// - Digits (`0`..`9`).
/// - Whitespaces without new line (` `, `\t`, `\r`).
///   `\n` isn't needed here for the algorithm.
const tables = blk: {
    var low_nibble_table: [16]u8 = @splat(0);
    var high_nibble_table: [16]u8 = @splat(0);

    var group_index = 0;

    var control = 0;
    {
        const control_groups = .{
            // High nibble = 0x2
            .{ '!', '&', '(', ')', '*' },

            // High nibble = 0x3, so it doesn't collide
            .{ '<', '>' },

            // High nibble = 0x5, so it doesn't collide
            .{ '[', ']', '_' },
        };

        for (control_groups) |group| {
            const group_flag = 1 << group_index;

            for (group) |char| {
                low_nibble_table[bits.lowNibble(char)] = group_flag;
                high_nibble_table[bits.highNibble(char)] = group_flag;
            }

            control |= group_flag;
            group_index += 1;
        }
    }

    const bullet = 1 << group_index;
    {
        group_index += 1;

        for (.{ '-', '+', '*' }) |char| {
            // Bitwise OR `|=` to prevent collisions
            // between bullet nibbles and some control chars
            low_nibble_table[bits.lowNibble(char)] |= bullet;
            high_nibble_table[bits.highNibble(char)] |= bullet;
        }
    }

    const delimiter = 1 << group_index;
    {
        group_index += 1;

        for (.{ '.', ')' }) |char| {
            // Bitwise OR `|=` to prevent collisions
            // between delimiter nibbles and some chars above
            low_nibble_table[bits.lowNibble(char)] |= delimiter;
            high_nibble_table[bits.highNibble(char)] |= delimiter;
        }
    }

    const digit = 1 << group_index;
    {
        group_index += 1;

        for ('0'..('9' + 1)) |char| {
            // Bitwise OR `|=` to prevent collisions
            // between digit nibbles and some chars above
            low_nibble_table[bits.lowNibble(char)] |= digit;
            high_nibble_table[bits.highNibble(char)] |= digit;
        }
    }

    var whitespace_no_newline = 1 << group_index;
    {
        const whitespace_no_newline_groups = .{
            .{ '\t', '\r' },
            .{' '},
        };

        for (whitespace_no_newline_groups) |group| {
            const group_flag = 1 << group_index;

            for (group) |char| {
                // Bitwise OR `|=` to prevent collisions
                // between whitespace nibbles and some chars above
                low_nibble_table[bits.lowNibble(char)] |= group_flag;
                high_nibble_table[bits.highNibble(char)] |= group_flag;
            }

            whitespace_no_newline |= group_flag;
            group_index += 1;
        }
    }

    break :blk struct {
        // TODO: align is not necessary
        // Align for loading into vec registers (which have 16-, 32- or 64-byte size)
        const low_nibbles: [16]u8 align(64) = low_nibble_table;
        const high_nibbles: [16]u8 align(64) = high_nibble_table;

        const control_flag = control;
        const bullet_flag = bullet;
        const delimiter_flag = delimiter;
        const digit_flag = digit;

        /// ` `, `\t`, `\r`, but without `\n`.
        const whitespace_no_newline_flag = whitespace_no_newline;
    };
};

pub const sse = struct {
    /// Classifies chars within 1-4 parts (sse vectors) of a 64-byte chunk.
    ///
    /// Resulting masks are 64-bit, but classified chars
    /// are the lowest 16-64 bits of the resulting masks.
    ///
    /// That is, if `parts` only has 2 vectors, classified
    /// chars are in the lowest 32 bits of the resulting masks.
    pub fn classify(comptime n: comptime_int, parts: [n]@Vector(16, u8)) Chars {
        switch (n) {
            1...4 => {
                var chars = classifyPart(parts[0]);
                inline for (parts[1..], 1..) |part, index| {
                    const part_chars = classifyPart(part);
                    const part_mask_offset = comptime 16 * index;

                    chars.control |= part_chars.control << part_mask_offset;
                    chars.bullets |= part_chars.bullets << part_mask_offset;
                    chars.delimiters |= part_chars.delimiters << part_mask_offset;
                    chars.blockquotes |= part_chars.blockquotes << part_mask_offset;
                    chars.hashes |= part_chars.hashes << part_mask_offset;
                    chars.dashes |= part_chars.dashes << part_mask_offset;
                    chars.equal_signs |= part_chars.equal_signs << part_mask_offset;
                    chars.digits |= part_chars.digits << part_mask_offset;
                    chars.new_lines |= part_chars.new_lines << part_mask_offset;
                    chars.whitespaces_no_newline |= part_chars.whitespaces_no_newline << part_mask_offset;
                }

                return chars;
            },
            0 => @compileError("At least one part expected"),
            else => @compileError("Too many parts for a 64-byte chunk"),
        }
    }

    /// Classifies chars within a chunk part.
    ///
    /// Resulting masks are 64-bit though the vector is 16 bytes, so
    /// classified chars are the lowest 16 bits of the resulting masks.
    inline fn classifyPart(part: @Vector(16, u8)) Chars {
        const part_low_nibbles = vec.getLowNibbles(part);
        const part_high_nibbles = vec.getHighNibbles(part);

        const low_nibble_table: @Vector(16, u8) = tables.low_nibbles;
        const high_nibble_table: @Vector(16, u8) = tables.high_nibbles;

        const control_flag_vec: @Vector(16, u8) = @splat(tables.control_flag);
        const bullet_flag_vec: @Vector(16, u8) = @splat(tables.bullet_flag);
        const delimiter_flag_vec: @Vector(16, u8) = @splat(tables.delimiter_flag);
        const digits_flag_vec: @Vector(16, u8) = @splat(tables.digit_flag);
        const whitespace_no_newline_flag_vec: @Vector(16, u8) = @splat(tables.whitespace_no_newline_flag);

        const low_nibble_flags = vec.sse.shuffle(low_nibble_table, part_low_nibbles);
        const high_nibble_flags = vec.sse.shuffle(high_nibble_table, part_high_nibbles);

        const char_flags = low_nibble_flags & high_nibble_flags;

        return .{
            .control = vec.sse.eqlToBits(char_flags & control_flag_vec, control_flag_vec),
            .bullets = vec.sse.eqlToBits(char_flags & bullet_flag_vec, bullet_flag_vec),
            .delimiters = vec.sse.eqlToBits(char_flags & delimiter_flag_vec, delimiter_flag_vec),
            .blockquotes = vec.sse.eqlToBits(part, @splat('>')),
            .hashes = vec.sse.eqlToBits(part, @splat('#')),
            .dashes = vec.sse.eqlToBits(part, @splat('-')),
            .equal_signs = vec.sse.eqlToBits(part, @splat('=')),
            .digits = vec.sse.eqlToBits(char_flags & digits_flag_vec, digits_flag_vec),
            .new_lines = vec.sse.eqlToBits(part, @splat('\n')),
            .whitespaces_no_newline = vec.sse.eqlToBits(char_flags & whitespace_no_newline_flag_vec, whitespace_no_newline_flag_vec),
        };
    }
};

pub const avx2 = struct {
    /// Classifies chars within 1-2 parts (sse vectors) of a 64-byte chunk.
    ///
    /// Resulting masks are 64-bit, but classified chars
    /// are the lowest 16-64 bits of the resulting masks.
    ///
    /// That is, if `parts` only has 2 vectors, classified
    /// chars are in the lowest 32 bits of the resulting masks.
    pub fn classify(comptime n: comptime_int, parts: [n]@Vector(32, u8)) Chars {
        switch (n) {
            1 => return classifyPart(parts[0]),
            2 => {
                const chars1 = classifyPart(parts[0]);
                const chars2 = classifyPart(parts[1]);
                return .{
                    .control = chars1 | (chars2.control << 32),
                    .bullets = chars1 | (chars2.bullets << 32),
                    .delimiters = chars1 | (chars2.delimiters << 32),
                    .blockquotes = chars1 | (chars2.blockquotes << 32),
                    .hashes = chars1 | (chars2.hashes << 32),
                    .dashes = chars1 | (chars2.dashes << 32),
                    .equal_signs = chars1 | (chars2.equal_signs << 32),
                    .digits = chars1 | (chars2.digits << 32),
                    .new_lines = chars1 | (chars2.new_lines << 32),
                    .whitespaces_no_newline = chars1 | (chars2.whitespaces_no_newline << 32),
                };
            },
            0 => @compileError("At least one part expected"),
            else => @compileError("Too many parts for a 64-byte chunk"),
        }
    }

    /// Classifies chars within a chunk part.
    ///
    /// Resulting masks are 64-bit though the vector is 32 bytes, so
    /// classified chars are the lowest 32 bits of the resulting masks.
    inline fn classifyPart(part: @Vector(32, u8)) Chars {
        const part_low_nibbles = vec.getLowNibbles(part);
        const part_high_nibbles = vec.getHighNibbles(part);

        const low_nibble_table: @Vector(16, u8) = tables.low_nibbles;
        const high_nibble_table: @Vector(16, u8) = tables.high_nibbles;

        const control_flag_vec: @Vector(32, u8) = @splat(tables.control_flag);
        const bullet_flag_vec: @Vector(32, u8) = @splat(tables.bullet_flag);
        const delimiter_flag_vec: @Vector(32, u8) = @splat(tables.delimiter_flag);
        const digits_flag_vec: @Vector(32, u8) = @splat(tables.digit_flag);
        const whitespace_no_newline_flag_vec: @Vector(32, u8) = @splat(tables.whitespace_no_newline_flag);

        const low_nibble_flags = vec.avx2.shuffle(comptime simd.repeat(32, low_nibble_table), part_low_nibbles);
        const high_nibble_flags = vec.avx2.shuffle(comptime simd.repeat(32, high_nibble_table), part_high_nibbles);

        const char_flags = low_nibble_flags & high_nibble_flags;

        return .{
            .control = vec.avx2.eqlToBits(char_flags & control_flag_vec, control_flag_vec),
            .bullets = vec.avx2.eqlToBits(char_flags & bullet_flag_vec, bullet_flag_vec),
            .delimiters = vec.avx2.eqlToBits(char_flags & delimiter_flag_vec, delimiter_flag_vec),
            .blockquotes = vec.avx2.eqlToBits(part, @splat('>')),
            .hashes = vec.avx2.eqlToBits(part, @splat('#')),
            .dashes = vec.avx2.eqlToBits(part, @splat('-')),
            .equal_signs = vec.avx2.eqlToBits(part, @splat('=')),
            .digits = vec.avx2.eqlToBits(char_flags & digits_flag_vec, digits_flag_vec),
            .new_lines = vec.avx2.eqlToBits(part, @splat('\n')),
            .whitespaces_no_newline = vec.avx2.eqlToBits(char_flags & whitespace_no_newline_flag_vec, whitespace_no_newline_flag_vec),
        };
    }
};

pub const avx512 = struct {
    pub fn classify(chunk: @Vector(64, u8)) Chars {
        const chunk_low_nibbles = vec.getLowNibbles(chunk);
        const chunk_high_nibbles = vec.getHighNibbles(chunk);

        const low_nibble_table: @Vector(16, u8) = tables.low_nibbles;
        const high_nibble_table: @Vector(16, u8) = tables.high_nibbles;

        // Shuffle of AVX512 (64-byte vectors) does 4 parallel shuffles
        // for two 16-byte parts instead of a single 64-byte wide shuffle
        const low_nibble_flags = vec.avx512.shuffle(comptime simd.repeat(64, low_nibble_table), chunk_low_nibbles);
        const high_nibble_flags = vec.avx512.shuffle(comptime simd.repeat(64, high_nibble_table), chunk_high_nibbles);

        const char_flags = low_nibble_flags & high_nibble_flags;

        return .{
            .control = vec.avx512.andToBits(char_flags, @splat(tables.control_flag)),
            .bullets = vec.avx512.andToBits(char_flags, @splat(tables.bullet_flag)),
            .delimiters = vec.avx512.andToBits(char_flags, @splat(tables.delimiter_flag)),
            .blockquotes = vec.avx512.eqlToBits(chunk, @splat('>')),
            .hashes = vec.avx512.eqlToBits(chunk, @splat('#')),
            .dashes = vec.avx512.eqlToBits(chunk, @splat('-')),
            .equal_signs = vec.avx512.eqlToBits(chunk, @splat('=')),
            .digits = vec.avx512.andToBits(char_flags, @splat(tables.digit_flag)),
            .new_lines = vec.avx512.eqlToBits(chunk, @splat('\n')),
            .whitespaces_no_newline = vec.avx512.andToBits(char_flags, @splat(tables.whitespace_no_newline_flag)),
        };
    }
};

pub const neon = struct {
    // TODO: cycle, instruction per byte

    // TODO: this implementation is a mess

    /// Classifies chars within 1-4 parts (16-byte neon vectors) of a 64-byte chunk.
    ///
    /// Resulting masks are 64-bit, but classified chars
    /// are the lowest 16-64 bits of the resulting masks.
    ///
    /// That is, if `parts` only has 1 vector, classified
    /// chars are in the lowest 16 bits of the resulting masks.
    pub fn classify(comptime n: comptime_int, parts: [n]@Vector(16, u8)) Chars {
        switch (n) {
            1...4 => {
                const vecs = classifyVecs(n, parts);
                return .{
                    .control = bitsFromVecs(n, vecs.control),
                    .bullets = bitsFromVecs(n, vecs.bullets),
                    .delimiters = bitsFromVecs(n, vecs.delimiters),
                    .blockquotes = bitsFromVecs(n, vecs.blockquotes),
                    .hashes = bitsFromVecs(n, vecs.hashes),
                    .dashes = bitsFromVecs(n, vecs.dashes),
                    .equal_signs = bitsFromVecs(n, vecs.equal_signs),
                    .digits = bitsFromVecs(n, vecs.digits),
                    .new_lines = bitsFromVecs(n, vecs.new_lines),
                    .whitespaces_no_newline = bitsFromVecs(n, vecs.whitespaces_no_newline),
                };
            },
            else => @compileError("Expected from 1 to 4 parts of 64-byte chunk"),
        }
    }

    /// Classifies chars within 1-4 parts of a 64-byte chunk,
    /// without moving them into bitmasks.
    ///
    /// Classified chars are `11111111` bytes in vectors.
    inline fn classifyVecs(comptime n: comptime_int, parts: [n]@Vector(16, u8)) struct {
        control: [n]@Vector(16, u8),
        bullets: [n]@Vector(16, u8),
        delimiters: [n]@Vector(16, u8),
        blockquotes: [n]@Vector(16, u8),
        hashes: [n]@Vector(16, u8),
        dashes: [n]@Vector(16, u8),
        equal_signs: [n]@Vector(16, u8),
        digits: [n]@Vector(16, u8),
        new_lines: [n]@Vector(16, u8),
        whitespaces_no_newline: [n]@Vector(16, u8),
    } {
        var control: [n]@Vector(16, u8) = undefined;
        var bullets: [n]@Vector(16, u8) = undefined;
        var delimiters: [n]@Vector(16, u8) = undefined;
        var blockquotes: [n]@Vector(16, u8) = undefined;
        var hashes: [n]@Vector(16, u8) = undefined;
        var dashes: [n]@Vector(16, u8) = undefined;
        var equal_signs: [n]@Vector(16, u8) = undefined;
        var digits: [n]@Vector(16, u8) = undefined;
        var new_lines: [n]@Vector(16, u8) = undefined;
        var whitespace_no_newline: [n]@Vector(16, u8) = undefined;

        inline for (parts, 0..) |part, index| {
            const part_low_nibbles = vec.getLowNibbles(part);
            const part_high_nibbles = vec.getHighNibbles(part);

            const low_nibble_flags = vec.neon.shuffle(tables.low_nibbles, part_low_nibbles);
            const high_nibble_flags = vec.neon.shuffle(tables.high_nibbles, part_high_nibbles);

            const char_flags = low_nibble_flags & high_nibble_flags;

            control[index] = vec.neon.andWithEql(char_flags, @splat(tables.control_flag));
            bullets[index] = vec.neon.andWithEql(char_flags, @splat(tables.bullet_flag));
            delimiters[index] = vec.neon.andWithEql(char_flags, @splat(tables.delimiter_flag));
            blockquotes[index] = vec.neon.eql(part, @splat('>'));
            hashes[index] = vec.neon.eql(part, @splat('#'));
            dashes[index] = vec.neon.eql(part, @splat('-'));
            equal_signs[index] = vec.neon.eql(part, @splat('='));
            digits[index] = vec.neon.andWithEql(char_flags, @splat(tables.digit_flag));
            new_lines[index] = vec.neon.eql(part, @splat('\n'));
            whitespace_no_newline[index] = vec.neon.andWithEql(char_flags, @splat(tables.whitespace_no_newline_flag));
        }

        return .{
            .control = control,
            .bullets = bullets,
            .delimiters = delimiters,
            .blockquotes = blockquotes,
            .hashes = hashes,
            .dashes = dashes,
            .equal_signs = equal_signs,
            .digits = digits,
            .new_lines = new_lines,
            .whitespaces_no_newline = whitespace_no_newline,
        };
    }

    /// Turns from 1 to 4 part vectors of a 64-byte chunk into a bitmask.
    /// Classified chars in vectors must be `11111111`.
    ///
    /// Used because NEON doesn't have hardware movemask.
    inline fn bitsFromVecs(comptime n: comptime_int, vecs: [n]@Vector(16, u8)) u64 {
        const single_bit_vec: @Vector(16, u8) = .{
            0b1, 0b10, 0b100, 0b1000, 0b10000, 0b100000, 0b1000000, 0b10000000,
            0b1, 0b10, 0b100, 0b1000, 0b10000, 0b100000, 0b1000000, 0b10000000,
        };

        const vec1_bits = vecs[0] & single_bit_vec;

        // TODO: remove `@splat(0)` constant loading
        const vec2_bits: @Vector(16, u8) = switch (n) {
            1 => @splat(0),
            2...4 => vecs[1] & single_bit_vec,
            else => comptime unreachable,
        };

        const vec3_bits: @Vector(16, u8) = switch (n) {
            1, 2 => @splat(0),
            3, 4 => vecs[2] & single_bit_vec,
            else => comptime unreachable,
        };

        const vec4_bits: @Vector(16, u8) = switch (n) {
            1...3 => @splat(0),
            4 => vecs[3] & single_bit_vec,
            else => comptime unreachable,
        };

        // `addPairwise` between bytes of the vectors is the same
        // as bitwise OR, because the vectors' bytes only have 1 unique bit set

        // 0..7 bytes: each byte is OR of every 2 bytes in part1
        // 8..15: each byte is OR of every 2 bytes in part2
        const first_half_two_byte_sum = vec.neon.addPairwise(vec1_bits, vec2_bits);

        // 0..7: each byte is OR of every 2 bytes in part3
        // 8..15: each byte is OR of every 2 bytes in part4
        const second_half_two_byte_sum = vec.neon.addPairwise(vec3_bits, vec4_bits);

        // 0..3: each byte is OR of every 4 bytes in part1
        // 4..7: each byte is OR of every 4 bytes in part2
        // 8..11: each byte is OR of every 4 bytes in part3
        // 12..15: each byte is OR of every 4 bytes in part4
        const four_byte_sum = vec.neon.addPairwise(first_half_two_byte_sum, second_half_two_byte_sum);

        // 0..1: each byte is OR of every 8 bytes in part1
        // 2..3: each byte is OR of every 8 bytes in part2
        // 4..5: each byte is OR of every 8 bytes in part3
        // 6..7: each byte is OR of every 8 bytes in part4
        // 8..15: duplicated bytes (the reason is below)
        const eight_byte_sum = vec.neon.addPairwise(
            four_byte_sum,
            four_byte_sum, // `@splat(0)` would have the same logic here, but use
            // `four_byte_sum` not to spend a register on `@splat(0)` constant
        );

        return vec.neon.moveHalf(.first, eight_byte_sum);
    }
};

// TODO: test the table
test "`mark_char_tables` has no false-positive chars" {
    return error.SkipZigTest;
}
