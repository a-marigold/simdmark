//! Vector and SIMD utils.

const std = @import("std");
const meta = std.meta;

/// Expands `vec` so it has `new_len`, filling expanded bytes with zeros.
pub fn expand(
    vec: anytype,
    comptime new_len: comptime_int,
) @Vector(new_len, meta.Child(@TypeOf(vec))) {
    return vec ++ @as(@Vector(new_len - len(vec), u8), @splat(0));
}

/// Returns `vec` length.
pub fn len(vec: anytype) comptime_int {
    return @typeInfo(@TypeOf(vec)).vector.len;
}

pub const x64 = struct {
    /// Compares each element of the two vectors producing a mask,
    /// where bit at the element index is set to 1 if the elements equal.
    pub inline fn eqlToBits128(a: @Vector(16, u8), b: @Vector(16, u8)) u64 {
        asm ("pcmpeqb %[a], %[b]"
            : [b] "=v" (b),
            : [a] "v" (a),
        );
        return vecToBits128(b);
    }

    /// Compares each element of the two vectors producing a mask,
    /// where bit at elements' index is set to 1 if the elements don't equal.
    pub inline fn notEqlToBits128(a: @Vector(16, u8), b: @Vector(16, u8)) u64 {
        return ~eqlToBits128(a, b);
    }

    /// Compares each element of the two vectors producing a mask,
    /// where bit at elements' index is set to 1 if the elements equal.
    pub inline fn eqlToBits256(a: @Vector(32, u8), b: @Vector(32, u8)) u64 {
        const result = asm ("vpcmpeqb %[a], %[b], %[result]"
            : [result] "=v" (-> @Vector(32, u8)),
            : [a] "v" (a),
              [b] "v" (b),
        );
        return vecToBits256(result);
    }

    /// Compares each element of the two vectors producing a mask,
    /// where bit at the element index is set to 1 if the elements don't equal.
    pub inline fn notEqlToBits256(a: @Vector(32, u8), b: @Vector(32, u8)) u64 {
        return ~eqlToBits256(a, b);
    }

    /// Compares each element of the two vectors producing a mask,
    /// where bit at the element index is set to 1 if the elements equal.
    pub inline fn eqlToBits512(a: @Vector(64, u8), b: @Vector(64, u8)) u64 {
        var mask: u64 = undefined;
        return asm (
            \\ vpcmpequb %[a], %[b], %[mask]
            \\ kmovq %[mask], %[result]
            : [result] "=r" (-> u64),
              [mask] "=k" (mask),
            : [a] "v" (a),
              [b] "v" (b),
        );
    }

    /// Compares each element of the two vectors producing a mask,
    /// where bit at elements' index is set to 1 if the elements don't equal.
    pub inline fn notEqlToBits512(a: @Vector(64, u8), b: @Vector(64, u8)) u64 {
        var mask: u64 = undefined;
        return asm (
            \\ vpcmpnequb %[a], %[b], %[mask]
            \\ kmovq %[mask], %[result]
            : [result] "=r" (-> u64),
              [mask] "=k" (mask),
            : [a] "v" (a),
              [b] "v" (b),
        );
    }

    /// Does bitwise AND between `a` and `b` and returns a 64-bit mask,
    /// where 0 is at bit indexes where `a[index] & b[index] == 0`
    /// and 1 is at bit indexes where `a[index] & b[index] != 0`
    pub inline fn andToBits512(a: @Vector(64, u8), b: @Vector(64, u8)) u64 {
        var mask: u64 = undefined;
        return asm (
            \\ vptestmb %[b], %[a], %[mask]
            \\ kmovq %[mask], %[result]
            : [result] "=r" (-> u64),
              [mask] "=k" (mask),
            : [a] "v" (a),
              [b] "v" (b),
        );
    }

    /// Permutates elements in `vec` based on `mask` elements.
    ///
    /// Uses only 0..4 bits (low bits) of `mask` indexes,
    /// and if the 7 (the highest) bit equals `1`, the `result[index]` is set to `0`.
    ///
    /// Example:
    /// 1. First iteration - `result[0] = vec[mask[0]]`.
    /// 2. Second - `result[1] = vec[ mask[1] ]`.
    /// 3. ...
    ///
    /// Returns the resulting vector.
    pub inline fn shuffle128(vec: @Vector(16, u8), mask: @Vector(16, u8)) @Vector(16, u8) {
        return asm ("pshufb %[mask], %[vec]" // `vec` is mutated
            : [vec] "+v" (vec),
            : [mask] "v" (mask),
        );
    }

    /// 0..16 elements of `mask` index 0..16 elements of `vec`,
    /// and 16..32 elements of mask index 16..32 elements of `vec`.
    ///
    /// That is, it is like a parallel `shuffle128` for two masks and vectors.
    ///
    /// Returns the resulting vector.
    pub inline fn shuffle256(vec: @Vector(32, u8), mask: @Vector(32, u8)) @Vector(32, u8) {
        return asm ("vpshufb %[mask], %[vec], %[result]"
            : [result] "=v" (-> @Vector(32, u8)),
            : [vec] "v" (vec),
              [mask] "v" (mask),
        );
    }

    /// Like `shuffle256`, but does 4 shuffles in parallel
    /// for four 16-byte masks and vectors.
    ///
    /// Returns the resulting vector.
    pub inline fn shuffle512(vec: @Vector(64, u8), mask: @Vector(64, u8)) @Vector(64, u8) {
        return asm ("vpshufb %[mask], %[vec], %[result]"
            : [result] "=v" (-> @Vector(64, u8)),
            : [vec] "v" (vec),
              [mask] "v" (mask),
        );
    }

    /// Returns a bit mask, where 1 is at bits,
    /// at which `vec` has bytes with the highest bit 1.
    inline fn vecToBits128(vec: @Vector(16, u8)) u64 {
        return asm ("pmovmskb %[vec], %[result]"
            : [result] "=r" (-> u64),
            : [vec] "v" (vec),
        );
    }

    /// Returns a bit mask, where 1 is at bits,
    /// at which `vec` has bytes with the highest bit 1.
    inline fn vecToBits256(vec: @Vector(16, u8)) u64 {
        return asm ("vpmovmskb %[vec], %[result]"
            : [result] "=r" (-> u64),
            : [vec] "v" (vec),
        );
    }
};

/// Returns a vector with only low nibbles of each `vec` byte.
pub fn getLowNibbles(vec: anytype) @TypeOf(vec) {
    return vec & @as(@TypeOf(vec), @splat(0b00001111));
}

/// Returns a vector with only high nibbles of each `vec` byte.
pub fn getHighNibbles(vec: anytype) @TypeOf(vec) {
    // TODO: compiler explorer for AVX2
    return vec >> @as(@TypeOf(vec), @splat(4));
}
