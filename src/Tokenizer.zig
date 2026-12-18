const Tokenizer = @This();

const std = @import("std");
const Io = std.Io;
const vec = @import("vec.zig");
const bits = @import("bits.zig");
const builtin = @import("builtin");

const native_arch = builtin.target.cpu.arch;

// TODO: classify 64 bytes even on architectures with smaller vectors

state: State,

/// State of the prev chunk.
const State = struct {
    /// `1` if the prev chunk ends with an unclosed line prefix mask,
    /// `0` if doesn't.
    is_prefix_unclosed: u64,

    /// `1` if the prev chunk contains a digit at the very end,
    /// no matter if it's in a line prefix or not,
    /// `0` if doesn't.
    is_ended_with_digit: u64,

    /// State to start parsing.
    const start: @This() = .{
        // Simulate that the first content in markdown input starts from a new line
        .is_prefix_unclosed = 1,

        .is_ended_with_digit = 0,
    };
};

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
/// - Whitespaces without new line (` `, `\t`, `\r`).\
///   `\n` isn't needed here for the algorithm.
const char_tables = block: {
    var low_nibbles: [16]u8 = @splat(0);
    var high_nibbles: [16]u8 = @splat(0);

    var group_index = 0;

    var control = 0;
    {
        const control_groups = .{
            // High nibble = 0x2
            .{ '!', '#', '&', '(', ')', '*' },

            // High nibble = 0x3, so it doesn't collide
            .{ '<', '>' },

            // High nibble = 0x5, so it doesn't collide
            .{ '[', ']', '_' },
        };

        for (control_groups) |group| {
            const group_flag = 1 << group_index;

            for (group) |char| {
                low_nibbles[bits.getLowNibble(char)] = group_flag;
                high_nibbles[bits.getHighNibble(char)] = group_flag;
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
            low_nibbles[bits.getLowNibble(char)] |= bullet;
            high_nibbles[bits.getHighNibble(char)] |= bullet;
        }
    }

    const delimiter = 1 << group_index;
    {
        group_index += 1;

        for (.{ '.', ')' }) |char| {
            // Bitwise OR `|=` to prevent collisions
            // between delimiter nibbles and some chars above
            low_nibbles[bits.getLowNibble(char)] |= delimiter;
            high_nibbles[bits.getHighNibble(char)] |= delimiter;
        }
    }

    const digit = 1 << group_index;
    {
        group_index += 1;

        for ('0'..('9' + 1)) |char| {
            // Bitwise OR `|=` to prevent collisions
            // between digit nibbles and some chars above
            low_nibbles[bits.getLowNibble(char)] |= digit;
            high_nibbles[bits.getHighNibble(char)] |= digit;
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
                low_nibbles[bits.getLowNibble(char)] |= group_flag;
                high_nibbles[bits.getHighNibble(char)] |= group_flag;
            }

            whitespace_no_newline |= group_flag;
            group_index += 1;
        }
    }

    break :block struct {
        // TODO: align is not necessary
        // Align for loading to vec registers (which have 16-, 32- or 64-byte size)
        const low_nibble_table: [16]u8 align(64) = low_nibbles;
        const high_nibble_table: [16]u8 align(64) = high_nibbles;

        const control_flag = control;
        const bullet_flag = bullet;
        const delimiter_flag = delimiter;
        const digit_flag = digit;

        /// ` `, `\t` and `\r`, but without `\n`.
        const whitespace_no_newline_flag = whitespace_no_newline;
    };
};

/// Line prefix is a mask of whitespaces and containers (`container_chars`)
/// between each new line and each first non-whitespace
/// and non-container char (`prefix_ends`) of the line.
///
/// Example:\
/// Two blockquotes -> Digit list (`1.`) ->
/// Bullet list (`-`) -> Digit list (`16.`) -> Heading.
///
/// `>> 1. - 16) # abc`. The mask is:\
/// `11011010111000000`
fn getLinePrefixMasks(
    chars: struct {
        new_lines: u64,
        /// ` `, `\t`, `\r`, but without `\n`.
        whitespaces_no_newline: u64,
        /// Chars followed by whitespaces.
        followed_by_whitespace: u64,
        bullets: u64,
        delimiters: u64,
        digits: u64,
        blockquotes: u64,
    },
    state: State,
) struct {
    prefix_ends: u64,
    container_chars: u64,
    new_state: State,
} {
    // Filter out the first start if `is_ended_with_digit` is set to `1`,
    // because start of that sequence is actually in the prev chunk
    const digit_starts = bits.getSequenceStarts(chars.digits) & ~state.is_ended_with_digit;

    // Bits in this filter are set at chars preceded by digits
    const delimiter_filter = (chars.digits << 1) | state.is_ended_with_digit;

    const digit_delimiters = chars.delimiters & delimiter_filter;
    const list_control_chars = (chars.bullets | digit_delimiters) & chars.followed_by_whitespace;

    // Unfiltered control container chars (may or may not be in a line prefix)
    const container_control_chars = chars.blockquotes | list_control_chars;

    // Sequences that may or may not be in a line prefix
    const prefix_candidates = container_control_chars | chars.digits | chars.whitespaces_no_newline;

    const line_starts = chars.new_lines << 1;

    // Bits in this filter are set at prefix ends and also at unfiltered prefix candidates
    const prefix_ends_filter, const is_prefix_unclosed =
        bits.getSequenceEnds(prefix_candidates, line_starts | state.is_prefix_unclosed);

    const prefix_ends = prefix_ends_filter & ~prefix_candidates;

    // Bits in this filter are set at chars of line prefixes,
    // but zeroed at undesired (unfiltered) prefix candidates
    const prefix_filter = ~prefix_ends_filter;

    const container_chars = (container_control_chars | digit_starts) & prefix_filter;

    // If the highest bit (bit 63 starting from 0) is set,
    // the shift moves it to the lowest bit, so the mask becomes `1`.
    // Otherwise, it becomes `0`
    const is_ended_with_digit = chars.digits >> 63;

    return .{
        .prefix_ends = prefix_ends,
        .container_chars = container_chars,
        .new_state = .{
            .is_prefix_unclosed = is_prefix_unclosed,
            .is_ended_with_digit = is_ended_with_digit,
        },
    };
}

/// Classifies Markdown chars (according to `char_tables`) of `input_vec` and returns bit masks of them.
///
/// `input_vec` is a 16-, 32-, or 64- byte vector.
///
/// Classified bits are in the lowest 16, 32, or 64 bytes
/// of the resulting masks, depending on `input_vec` length.
fn classifyChars(input_vec: anytype) struct {
    control: u64,
    bullets: u64,
    delimiters: u64,
    digits: u64,
    whitespaces_no_newline: u64,
} {
    const vec_len = vec.len(@TypeOf(input_vec));

    const vec_low_nibbles = vec.getLowNibbles(input_vec);
    const vec_high_nibbles = vec.getHighNibbles(input_vec);

    const char_low_nibble_table: @Vector(16, u8) = char_tables.low_nibble_table;
    const char_high_nibble_table: @Vector(16, u8) = char_tables.high_nibble_table;

    const control_flag_vec: @Vector(vec_len, u8) = @splat(char_tables.control_flag);
    const bullet_flag_vec: @Vector(vec_len, u8) = @splat(char_tables.bullet_flag);
    const delimiter_flag_vec: @Vector(vec_len, u8) = @splat(char_tables.delimiter_flag);
    const digits_flag_vec: @Vector(vec_len, u8) = @splat(char_tables.digit_flag);
    const whitespace_no_newline_flag_vec: @Vector(vec_len, u8) = @splat(char_tables.whitespace_no_newline_flag);

    switch (vec_len) {
        16 => {
            const low_nibble_flags = vec.x86.shuffle128(char_low_nibble_table, vec_low_nibbles);
            const high_nibble_flags = vec.x86.shuffle128(char_high_nibble_table, vec_high_nibbles);

            const char_flags = low_nibble_flags & high_nibble_flags;

            return .{
                .control = vec.x86.notEqlToBits128(char_flags & control_flag_vec, @splat(0)),
                .bullets = vec.x86.notEqlToBits128(char_flags & bullet_flag_vec, @splat(0)),
                .delimiters = vec.x86.notEqlToBits128(char_flags & delimiter_flag_vec, @splat(0)),
                .digits = vec.x86.notEqlToBits128(char_flags & digits_flag_vec, @splat(0)),
                .whitespaces_no_newline = vec.x86.notEqlToBits128(char_flags & whitespace_no_newline_flag_vec, @splat(0)),
            };
        },
        32 => {
            // Shuffle of AVX2 (32-byte vectors) does 2 parallel shuffles
            // for two 16-byte halves instead of a single 32-byte wide shuffle
            const low_nibble_flags = vec.x86.shuffle256(vec.repeat(char_low_nibble_table, 2), vec_low_nibbles);
            const high_nibble_flags = vec.x86.shuffle256(vec.repeat(char_high_nibble_table, 2), vec_high_nibbles);

            const char_flags = low_nibble_flags & high_nibble_flags;

            return .{
                .control = vec.x86.notEqlToBits256(char_flags & control_flag_vec, @splat(0)),
                .bullets = vec.x86.notEqlToBits256(char_flags & bullet_flag_vec, @splat(0)),
                .delimiters = vec.x86.notEqlToBits256(char_flags & delimiter_flag_vec, @splat(0)),
                .digits = vec.x86.notEqlToBits256(char_flags & digits_flag_vec, @splat(0)),
                .whitespaces_no_newline = vec.x86.notEqlToBits256(char_flags & whitespace_no_newline_flag_vec, @splat(0)),
            };
        },
        64 => {
            // Shuffle of AVX512 (64-byte vectors) does 4 parallel shuffles
            // for two 16-byte parts instead of a single 64-byte wide shuffle
            const low_nibble_flags = vec.x86.shuffle512(vec.repeat(char_low_nibble_table, 4), vec_low_nibbles);
            const high_nibble_flags = vec.x86.shuffle512(vec.repeat(char_high_nibble_table, 4), vec_high_nibbles);

            const char_flags = low_nibble_flags & high_nibble_flags;

            return .{
                .control = vec.x86.andToBits512(char_flags, control_flag_vec),
                .bullets = vec.x86.andToBits512(char_flags, bullet_flag_vec),
                .delimiters = vec.x86.andToBits512(char_flags, delimiter_flag_vec),
                .digits = vec.x86.andToBits512(char_flags, digits_flag_vec),
                .whitespaces_no_newline = vec.x86.andToBits512(char_flags, whitespace_no_newline_flag_vec),
            };
        },
        else => @compileError("Unsupported vector len"),
    }
}

// TODO:
// min3 = backticks & (backticks >> 1) & (backticks >> 2)
// starts = backticks & ~(backticks << 1)
// fence_candidates = m3 & starts & line_start_mask

// TODO: test the table
test "`mark_char_tables` has no false-positive chars" {
    return error.SkipZigTest;
}

// Leaf blocks:
// --- ___ ***
// #
// - =
// ``` ~~~
// < >

// Containers:
// >
// - * +

// Spans:
// * _
// ! () []
// < >
// \

// TODO: store indexes of chunks in a stack array - https://arxiv.org/html/1902.08318v7#S3.SS1.SSS4

// TODO:
// a) either all digits, even not filtered are handed to stage 2
// b) or lookup the next 1 chunk

// TODO: digits_starts << 9
