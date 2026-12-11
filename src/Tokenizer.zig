const Tokenizer = @This();

const std = @import("std");
const Io = std.Io;
const vec = @import("vec.zig");
const bits = @import("bits.zig");
const builtin = @import("builtin");

const native_arch = builtin.target.cpu.arch;

// TODO: one more shuffle for the next byte to see if list delimiters and list bullets are followed by a whitespace

state: State,

const State = struct {
    /// `1` if the prev chunk ends with an unclosed line prefix mask,
    /// `0` if doesn't.
    is_prefix_unclosed: u64,

    /// State to start parsing.
    const start: @This() = .{
        // Simulate that the first content in markdown input starts from a new line
        .is_prefix_unclosed = 1,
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

    const list_bullet = 1 << group_index;
    {
        group_index += 1;

        for (.{ '-', '+', '*' }) |char| {
            // Bitwise OR `|=` to prevent collisions
            // between bullet nibbles and some control chars
            low_nibbles[bits.getLowNibble(char)] |= list_bullet;
            high_nibbles[bits.getHighNibble(char)] |= list_bullet;
        }
    }

    const list_delimiter = 1 << group_index;
    {
        group_index += 1;

        for (.{ '.', ')' }) |char| {
            // Bitwise OR `|=` to prevent collisions
            // between delimiter nibbles and some chars above
            low_nibbles[bits.getLowNibble(char)] |= list_delimiter;
            high_nibbles[bits.getHighNibble(char)] |= list_delimiter;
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
        const list_bullet_flag = list_bullet;
        const list_delimiter_flag = list_delimiter;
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
    /// Masks of Markdown chars.
    chars: struct {
        new_lines: u64,
        /// ` `, `\t` and `\r`, but without `\n`.
        whitespaces_no_newline: u64,
        list_bullets: u64,
        list_delimiters: u64,
        digits: u64,
        blockquotes: u64,
    },
    state: State,
) struct {
    container_chars: u64,
    prefix_ends: u64,
    new_state: State,
} {
    // Used to check if a list delimiter or
    // a bullet is followed by a whitespace
    const chars_followed_by_whitespace = (chars.whitespaces_no_newline | chars.new_lines) >> 1;

    // Starts of digit sequences that are followed by `list_delimiters`

    // TODO: move to another function:
    const list_digits, const list_digit_starts, const list_delimiters = block: switch (native_arch) {
        .x86_64 => {
            const digit_starts = bits.getSequenceStarts(chars.digits) | state.is_ended_with_digit;
            const digit_ends = bits.getSequenceEnds(chars.digits, digit_starts)[0];

            // Bitwise AND with `digit_ends` to filter out undesired
            // delimiters to call `sequencesFromPositions` correctly
            const list_delimiters = chars.list_delimiters & digit_ends & chars_followed_by_whitespace;

            const list_digit_starts = bits.x86.filterSequenceStarts(digit_starts, digit_ends, list_delimiters);
            const list_digits = bits.sequencesFromPositions(list_digit_starts, list_delimiters);

            break :block .{ list_digits, list_digit_starts, list_delimiters };
        },
        .aarch64 => {
            const list_delimiters = chars.list_delimiters & chars_followed_by_whitespace;

            const list_digits = bits.aarch64.filterSequences(chars.digits, list_delimiters);
            const list_digit_starts = bits.getSequenceStarts(list_digits);

            const list_digit_ends = bits.getSequenceEnds(list_digits, list_digit_starts)[0];

            return .{ list_digits, list_digit_starts, list_delimiters & list_digit_ends };
        },
        else => comptime unreachable,
    };
    // List bullets followed by whitespaces
    const list_bullets = chars.list_bullets & chars_followed_by_whitespace;

    // Unfiltered control container chars (may or may not be in a line prefix)
    const control_container_chars = list_delimiters | list_bullets | chars.blockquotes;

    // Sequences that may or may not be in a line prefix
    const prefix_candidates = control_container_chars | list_digits | chars.whitespaces_no_newline;

    const line_starts = chars.new_lines << 1;

    const prefix_ends, const is_prefix_unclosed =
        bits.getSequenceEnds(prefix_candidates, line_starts | state.is_prefix_unclosed) & ~prefix_candidates;

    const prefix = bits.sequencesFromPositions(line_starts, prefix_ends);

    const container_chars = prefix & (control_container_chars | list_digit_starts);

    return .{
        .container_chars = container_chars,
        .prefix_ends = prefix_ends,
        .new_state = .{
            .is_prefix_unclosed = is_prefix_unclosed,
        },
    };
}

/// Classifies Markdown chars (that are in `char_tables`)
/// of the chunk and returns bit masks of them.
fn getCharMasks(
    comptime chunk_len: comptime_int,
    chunk_low_nibbles: @Vector(chunk_len, u8),
    chunk_high_nibbles: @Vector(chunk_len, u8),
) struct {
    control: u64,
    list_bullets: u64,
    list_delimiters: u64,
    digits: u64,
    whitespaces_no_newline: u64,
} {
    const char_low_nibble_table: @Vector(16, u8) = char_tables.low_nibble_table;
    const char_high_nibble_table: @Vector(16, u8) = char_tables.high_nibble_table;

    const control_flag_vec: @Vector(chunk_len, u8) = @splat(char_tables.control_flag);
    const list_bullet_flag_vec: @Vector(chunk_len, u8) = @splat(char_tables.list_bullet_flag);
    const list_delimiter_flag_vec: @Vector(chunk_len, u8) = @splat(char_tables.list_delimiter_flag);
    const digits_flag_vec: @Vector(chunk_len, u8) = @splat(char_tables.digit_flag);
    const whitespace_no_newline_flag_vec: @Vector(chunk_len, u8) = @splat(char_tables.whitespace_no_newline_flag);

    switch (comptime chunk_len) {
        16 => {
            const low_nibbles_match = vec.x86.shuffle128(char_low_nibble_table, chunk_low_nibbles);
            const high_nibbles_match = vec.x86.shuffle128(char_high_nibble_table, chunk_high_nibbles);

            const chars_match = low_nibbles_match & high_nibbles_match;

            return .{
                .control = vec.x86.notEqlToBits128(chars_match & control_flag_vec, @splat(0)),
                .list_bullets = vec.x86.notEqlToBits128(chars_match & list_bullet_flag_vec, @splat(0)),
                .list_delimiters = vec.x86.notEqlToBits128(chars_match & list_delimiter_flag_vec, @splat(0)),
                .digits = vec.x86.notEqlToBits128(chars_match & digits_flag_vec, @splat(0)),
                .whitespaces_no_newline = vec.x86.notEqlToBits128(chars_match & whitespace_no_newline_flag_vec, @splat(0)),
            };
        },
        32 => {
            // Shuffle of AVX2 (32-byte vectors) does two parallel shuffles
            // for two 16-byte halves instead of a single 32-byte wide shuffle
            const low_nibbles_match = vec.x86.shuffle256(vec.repeat(char_low_nibble_table, 2), chunk_low_nibbles);
            const high_nibbles_match = vec.x86.shuffle256(vec.repeat(char_high_nibble_table, 2), chunk_high_nibbles);

            const chars_match = low_nibbles_match & high_nibbles_match;

            return .{
                .control = vec.x86.notEqlToBits256(chars_match & control_flag_vec, @splat(0)),
                .list_bullets = vec.x86.notEqlToBits256(chars_match & list_bullet_flag_vec, @splat(0)),
                .list_delimiters = vec.x86.notEqlToBits256(chars_match & list_delimiter_flag_vec, @splat(0)),
                .digits = vec.x86.notEqlToBits256(chars_match & digits_flag_vec, @splat(0)),
                .whitespaces_no_newline = vec.x86.notEqlToBits256(chars_match & whitespace_no_newline_flag_vec, @splat(0)),
            };
        },
        64 => {
            const low_nibbles_match = vec.x86.shuffle512(vec.repeat(char_low_nibble_table, 4), chunk_low_nibbles);
            const high_nibbles_match = vec.x86.shuffle512(vec.repeat(char_high_nibble_table, 4), chunk_high_nibbles);

            const chars_match = low_nibbles_match & high_nibbles_match;

            return .{
                .control = vec.x86.andToBits512(chars_match, control_flag_vec),
                .list_bullets = vec.x86.andToBits512(chars_match, list_bullet_flag_vec),
                .list_delimiters = vec.x86.andToBits(chars_match, list_delimiter_flag_vec),
                .digits = vec.x86.andToBits512(chars_match, digits_flag_vec),
                .whitespaces_no_newline = vec.x86.andToBits512(chars_match, whitespace_no_newline_flag_vec),
            };
        },
    }
}

// TODO:
// min3 = backticks & (backticks >> 1) & (backticks >> 2)
// starts = backticks & ~(backticks << 1)
// fence_candidates = m3 & starts & line_start_mask

// TODO: test the table
test "`mark_char_tables` has no false-positive chars" {
    _ = &char_tables;
    _ = &getCharMasks;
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

// TODO: classify 64 bytes even on architectures with smaller vectors
