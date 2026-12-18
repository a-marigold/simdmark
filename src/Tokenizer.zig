const Tokenizer = @This();

const std = @import("std");
const Io = std.Io;
const bits = @import("bits.zig");
const Chars = @import("Chars.zig");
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

// TODO:
// min3 = backticks & (backticks >> 1) & (backticks >> 2)
// starts = backticks & ~(backticks << 1)
// fence_candidates = m3 & starts & line_start_mask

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
