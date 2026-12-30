const Tokenizer = @This();

const std = @import("std");
const Io = std.Io;
const math = std.math;
const simd = std.simd;
const testing = std.testing;
const bits = @import("Tokenizer/bits.zig");
const vec = @import("Tokenizer/vec.zig");
const Chars = @import("Tokenizer/Chars.zig");
const builtin = @import("builtin");

const native_arch = builtin.target.cpu.arch;
const assert = std.debug.assert;

input: []align(64) const u8,
prev_chunk_state: PrevChunkState,

token_mask: u64,
chunk_start_index: usize,

pub fn init(input: []align(64) const u8) Tokenizer {
    return .{
        .input = input,
        .prev_chunk_state = .start,
        .token_mask = 0,
        .chunk_start_index = 0,
    };
}

/// Sentinel value that `next` returns when there is no more tokens in `input`.
pub const end: usize = math.maxInt(usize);

/// Returns index of the next Markdown token in `input`.
///
/// Possible tokens:
/// - `\n`
/// - `\t` that is placed before the first non-whitespace char
/// - Inline and leaf control chars:
///   `` ` ``, `~`, `!`, `(`, `)`, `[`, `]`, `<`, `>`, `*`, `_`, `&`, `|`
///
/// Instead of returning optional or error union, may return a sentinel value:
/// - `end` - when there is no more tokens to return.
pub fn next(self: *Tokenizer) usize {
    // TODO: store indexes of chunks in a stack array - https://arxiv.org/html/1902.08318v7#S3.SS1.SSS4

    const chunk_start_index = self.chunk_start_index;

    switch (self.token_mask) {
        0 => {},
        1 << 63 => {
            self.token_mask = 0;
            self.chunk_start_index += 64;

            return chunk_start_index + 63;
        },
        else => |prev_token_mask| {
            const token_index = self.chunk_start_index + @ctz(prev_token_mask);
            self.token_mask = bits.omitTrailBit(prev_token_mask);

            return @ctz(token_index);
        },
    }

    if (self.input.len == 0) return end;

    const token_mask = switch (native_arch) {
        .x86_64 => switch (comptime vec.x86_vec_len orelse unreachable) {
            16 => sse.nextTokenMask(self),
            32 => avx2.nextTokenMask(self),
            64 => avx512.nextTokenMask(self),
            else => comptime unreachable,
        },
        .aarch64 => neon.nextTokenMask(self),
        // TODO: algorithm implementation within predicate registers (SVE2, RVV)

        // TODO: scalar fallback
        else => comptime unreachable,
    };

    const token_index = chunk_start_index + @ctz(token_mask);
    self.token_mask = bits.omitTrailBit(token_mask);

    return token_index;
}

const sse = struct {
    fn nextTokenMask(self: *Tokenizer) u64 {
        const input = self.input;

        // It is checked in `next`
        assert(input.len != 0);

        // TODO: consider unconditional loads of 64-byte chunk without switch over every possible len

        const chars, const loaded_bytes = switch (input.len) {
            1...16 => blk: {
                const tail = loadTail(input);
                const chars = Chars.sse.classify(1, .{tail.vec});

                break :blk .{ chars, tail.loaded_bytes };
            },
            17...32 => blk: {
                const part1: vec.sse.Vec = input[0..16].*;
                const tail = loadTail(input[16..]);

                const chars = Chars.sse.classify(2, .{ part1, tail.vec });

                break :blk .{ chars, 16 + tail.loaded_bytes };
            },
            33...48 => blk: {
                const part1: vec.sse.Vec = input[0..16].*;
                const part2: vec.sse.Vec = input[16..32].*;
                const tail = loadTail(input[32..]);

                const chars = Chars.sse.classify(3, .{ part1, part2, tail.vec });

                break :blk .{ chars, 32 + tail.loaded_bytes };
            },
            else => blk: {
                const part1: vec.sse.Vec = input[0..16].*;
                const part2: vec.sse.Vec = input[16..32].*;
                const part3: vec.sse.Vec = input[32..48].*;
                const tail = loadTail(input[48..]);

                const chars = Chars.sse.classify(4, .{ part1, part2, part3, tail.vec });

                break :blk .{ chars, 48 + tail.loaded_bytes };
            },
        };
        const next_chunk_state: NextChunkState = switch (input.len) {
            1...64 => .empty,
            else => .fromFirstChunkChar(input[65]),
        };

        // TODO: the cast below is fragile
        self.input = @alignCast(input[loaded_bytes..]);

        return getTokenMask(chars, self.prev_chunk_state, next_chunk_state);
    }

    /// Reads a 16-byte part of a chunk from `input` and zeroes
    /// undefined bytes if `input.len` is less than 16.
    ///
    /// Used only at the end of input.
    inline fn loadTail(input: []align(16) const u8) struct { vec: vec.sse.Vec, loaded_bytes: usize } {
        // Reading `input.ptr` out-of-bounds cannot cause a page fault
        // because `input` is aligned by 16, and the page size is a multiple of 16
        const part: vec.sse.Vec = input.ptr[0..16].*;

        const iota = comptime simd.iota(u8, 16);

        const filtered_part_len: u8 = @min(16, input.len);

        // TODO: unaligned load of filter from a constant instead of iota
        const filter = vec.sse.greaterThan(@splat(filtered_part_len), iota);

        return .{ .vec = part & filter, .loaded_bytes = filtered_part_len };
    }
};

const avx2 = struct {
    fn nextTokenMask(self: *Tokenizer) u64 {
        const input = self.input;

        // It is checked in `next`
        assert(input.len != 0);

        // TODO: consider unconditional load of 64-byte chunk without switch over every possible len

        const chars, const loaded_bytes = switch (input.len) {
            1...32 => blk: {
                const tail = loadTail(input);
                const chars = Chars.avx2.classifyPart(tail.vec);

                break :blk .{ chars, tail.loaded_bytes };
            },
            else => blk: {
                const part1: vec.avx2.Vec = input[0..32].*;
                const tail = loadTail(input[32..]);

                const chars = Chars.avx2.classify(2, .{ part1, tail.vec });

                break :blk .{ chars, 32 + tail.loaded_bytes };
            },
        };
        const next_chunk_state: NextChunkState = switch (input.len) {
            1...64 => .empty,
            else => .fromFirstChunkChar(input[65]),
        };

        self.input = input[loaded_bytes..];

        return getTokenMask(chars, self.prev_chunk_state, next_chunk_state);
    }

    /// Reads a 32-byte part of a chunk from `input` and zeroes
    /// undefined bytes if `input.len` is less than 32.
    ///
    /// Used only at the end of input.
    inline fn loadTail(input: []align(32) const u8) struct { vec: vec.avx2.Vec, loaded_bytes: usize } {
        // Reading `input.ptr` out-of-bounds cannot cause a page fault
        // because `input` is aligned by 32, and the page size is a multiple of 32
        const part: vec.avx2.Vec = input.ptr[0..32].*;

        const iota = comptime simd.iota(u8, 32);

        const filtered_part_len: u8 = @min(32, input.len);

        // TODO: unaligned load of filter from a constant instead of iota
        const filter = vec.avx2.greaterThan(@splat(filtered_part_len), iota);

        return .{ .vec = part & filter, .loaded_bytes = filtered_part_len };
    }
};

const avx512 = struct {
    fn nextTokenMask(self: *Tokenizer) u64 {
        const input = self.input;

        // It is checked in `next`
        assert(input.len != 0);

        // Handle underflow via saturating sub
        const undefined_bytes = 64 -| input.len;

        const all_ones = ~@as(u64, 0);

        // Mask where bits are unset at undefined `input` positions.
        // `>> @truncate` is safe because `undefined_bytes` cannot be 64:
        // `input.len == 0` is checked before
        const filter = all_ones >> @truncate(undefined_bytes);

        const chunk = vec.avx512.load(input.ptr, filter);
        const loaded_bytes = 64 - undefined_bytes;

        const chars = Chars.avx512.classify(chunk);
        const next_chunk_state: NextChunkState = switch (input.len) {
            1...64 => .empty,
            else => .fromFirstChunkChar(input[65]),
        };

        // TODO: cast below is fragile
        self.input = @alignCast(input[loaded_bytes..]);

        return getTokenMask(chars, self.prev_chunk_state, next_chunk_state);
    }
};

const neon = struct {
    fn nextTokenMask(self: *Tokenizer) u64 {
        const input = self.input;

        // It is checked in `next`
        assert(input.len != 0);

        // TODO: consider unconditional loads of 64-byte chunk without switch over every possible len

        const chars, const loaded_bytes = switch (input.len) {
            1...16 => blk: {
                const tail = loadTail(input);
                const chars = Chars.neon.classify(1, .{tail.vec});

                break :blk .{ chars, tail.loaded_bytes };
            },
            17...32 => blk: {
                const part1: vec.neon.Vec = input[0..16].*;
                const tail = loadTail(input[16..]);

                const chars = Chars.sse.classify(2, .{ part1, tail.vec });

                break :blk .{ chars, 16 + tail.loaded_Bytes };
            },
            33...48 => blk: {
                const part1: vec.neon.Vec = input[0..16].*;
                const part2: vec.neon.Vec = input[16..32].*;
                const tail = loadTail(input[32..]);

                const chars = Chars.neon.classify(3, .{ part1, part2, tail.vec });

                break :blk .{ chars, 32 + tail.loaded_bytes };
            },
            else => blk: {
                const part1: vec.neon.Vec = input[0..16].*;
                const part2: vec.neon.Vec = input[16..32].*;
                const part3: vec.neon.Vec = input[32..48].*;
                const tail = loadTail(input[48..]);

                const chars = Chars.neon.classify(4, .{ part1, part2, part3, tail.vec });

                break :blk .{ chars, 48 + tail.loaded_bytes };
            },
        };
        const next_chunk_state: NextChunkState = switch (input.len) {
            1...64 => .empty,
            else => .fromFirstChunkChar(input[65]),
        };

        self.input = input[loaded_bytes..];

        return getTokenMask(chars, self.prev_chunk_state, next_chunk_state);
    }

    /// Reads a 16-byte part of a chunk from `input` and zeroes
    /// undefined bytes if `input.len` is less than 16.
    ///
    /// Used only at the end of input.
    inline fn loadTail(input: []align(16) const u8) struct { vec: vec.neon.Vec, loaded_bytes: usize } {
        // Reading `input.ptr` out-of-bounds cannot cause a page fault
        // because `input` is aligned by 16, and the page size is a multiple of 16
        const part: vec.neon.Vec = input.ptr[0..16].*;

        // It cannot underflow because `input.len < 16`
        const undefined_bytes = 16 - input.len;

        const filter_array = &struct {
            const array: [32]u8 align(32) = @as([16]u8, @splat(0b11111111)) ++ @as([16]u8, @splat(0));
        }.array;

        const filter: vec.neon.Vec = filter_array[undefined_bytes..].ptr[0..16].*;

        const tail_vec = part & filter;
        const loaded_bytes = input.len - undefined_bytes;

        return .{ .vec = tail_vec, .loaded_bytes = loaded_bytes };
    }
};

/// Produces a bitmask of Markdown tokens based on `chars` of an input chunk.
fn getTokenMask(chars: Chars, prev_chunk_state: PrevChunkState, next_chunk_state: NextChunkState) u64 {
    // TODO: `is_fenced_code` flag from stage 2

    const all_whitespaces = chars.whitespaces_no_newline | chars.new_lines;
    // TODO: receive `undefined_bytes_filter` here
    const followed_by_whitespace = (all_whitespaces >> 1) | next_chunk_state.is_started_with_whitespace;

    // TODO: Filter out horizontal rules from prefix

    const line_prefix = getLinePrefix(
        .{
            .new_lines = chars.new_lines,
            .whitespaces_no_newline = chars.whitespaces_no_newline,
            .followed_by_whitespace = followed_by_whitespace,
            .bullets = chars.bullets,
            .delimiters = chars.delimiters,
            .digits = chars.digits,
            .blockquotes = chars.blockquotes,
        },
        prev_chunk_state,
    );

    const prefix_chars = line_prefix.chars;

    const hash_starts = chars.hashes & prefix_chars.prefix_ends;
    const dash_starts = bits.getSequenceStarts(chars.dashes);
    const equal_sign_starts = chars.equal_signs & prefix_chars.prefix_ends;

    const continious_sequence_ends = ((chars.hashes | chars.dashes | chars.equal_signs) << 1) & followed_by_whitespace;

    return prefix_chars.containers | hash_starts | equal_sign_starts | dash_starts | continious_sequence_ends;
}

const LinePrefixChars = struct {
    /// Mask of the first chars at lines that don't belong to `containers`.
    prefix_ends: u64,

    /// Includes chars that are placed between a new line and `prefix_ends`:
    /// + `>` of blockquotes
    /// + `-`, `*`, `+` that are followed by whitespaces
    /// + Starts of `0`..`9` sequences
    /// + `.`, `)` preceded by digits and followed by whitespaces
    containers: u64,
};

fn getLinePrefix(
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
    prev_chunk_state: PrevChunkState,
) struct { chars: LinePrefixChars, new_state: PrevChunkState } {
    // Filter out the first start if `is_ended_with_digit` is set to `1`,
    // because start of that sequence is actually in the prev chunk
    const digit_starts = bits.getSequenceStarts(chars.digits) & ~prev_chunk_state.is_ended_with_digit;

    // Bits in this filter are set at chars preceded by digits
    const delimiter_filter = (chars.digits << 1) | prev_chunk_state.is_ended_with_digit;

    const digit_delimiters = chars.delimiters & delimiter_filter;
    const list_control_chars = (chars.bullets | digit_delimiters) & chars.followed_by_whitespace;

    // Unfiltered control container chars (may or may not be in a line prefix)
    const container_control_chars = chars.blockquotes | list_control_chars;

    // Sequences that may or may not be in a line prefix
    const prefix_candidates = container_control_chars | chars.digits | chars.whitespaces_no_newline;

    const line_starts = chars.new_lines << 1;

    // Bits in this filter are set at prefix ends and also at unfiltered prefix candidates
    const prefix_ends_filter, const is_prefix_unclosed =
        bits.getSequenceEnds(prefix_candidates, line_starts | prev_chunk_state.is_prefix_unclosed);

    const prefix_ends = prefix_ends_filter & ~prefix_candidates;

    // Bits in this filter are set at chars of line prefixes,
    // but zeroed at undesired (unfiltered) prefix candidates
    const prefix_filter = ~prefix_ends_filter;

    const containers = (container_control_chars | digit_starts) & prefix_filter;

    const is_ended_with_digit = bits.isLastSequenceUnclosed(chars.digits);

    return .{
        .chars = .{ .prefix_ends = prefix_ends, .containers = containers },
        .new_state = .{
            .is_prefix_unclosed = is_prefix_unclosed,
            .is_ended_with_digit = is_ended_with_digit,
        },
    };
}

const PrevChunkState = struct {
    /// 1 if the prev chunk ends with an unclosed line prefix mask,
    /// 0 if doesn't.
    is_prefix_unclosed: u64,

    /// 1 if the prev chunk contains a digit at the very end,
    /// no matter if it's in a line prefix or not,
    /// 0 if doesn't.
    is_ended_with_digit: u64,

    /// State to start parsing.
    const start: @This() = .{
        // Simulate that the first content in markdown input starts from a new line
        .is_prefix_unclosed = 1,

        .is_ended_with_digit = 0,
    };
};

const NextChunkState = struct {
    /// The highest bit set to 1 (`10000000...`) if the first char of next chunk is a whitespace.
    /// Otherwise, the mask is `0`.
    is_started_with_whitespace: u64,

    /// Used when there isn't a next chunk.
    const empty: @This() = .{ .is_started_with_whitespace = 0 };

    fn fromFirstChunkChar(char: u8) @This() {
        const is_whitespace_table = comptime blk: {
            var table: [256]u8 = @splat(0);

            for (.{ ' ', '\t', '\r', '\n' }) |whitespace| table[whitespace] = 1;

            break :blk table;
        };

        const is_whitespace: u64 = @intCast(is_whitespace_table[char]);

        // Shift to the highest bit
        const is_started_with_whitespace = is_whitespace << 63;

        return .{ .is_started_with_whitespace = is_started_with_whitespace };

        // TODO: these implementations may be faster:
        //     const high_bit = comptime 1 << 63;
        //     const whitespace_mask: u64 = comptime (high_bit >> ' ') | (high_bit >> '\t') | (high_bit >> '\r') | (high_bit >> '\n');
        //     return (whitespace_mask << @min(63, char)) & high_bit;

        //     const high_bit = comptime 1 << 63;
        //     const whitespace_mask: u64 = comptime (high_bit >> ' ') | (high_bit >> '\t') | (high_bit >> '\r') | (high_bit >> '\n');
        //     const is_in_range: u64 = @intFromBool(char < 64);
        //     return (whitespace_mask << @truncate(char)) & -%is_in_range & high_bit;
    }
};

test {
    testing.refAllDecls(bits);
    testing.refAllDecls(vec);
    testing.refAllDecls(Chars);
}
