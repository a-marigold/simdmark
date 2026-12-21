//! Vector and SIMD utils.

const std = @import("std");
const Target = std.Target;
const testing = std.testing;
const builtin = @import("builtin");

const native_cpu = builtin.target.cpu;

/// Repeats `vec` in `count` times.
pub fn repeat(comptime vec: anytype, comptime count: comptime_int) @Vector(len(@TypeOf(vec)) * count, u8) {
    return comptime blk: {
        const repeated: [count]@TypeOf(vec) = @splat(vec);
        break :blk @bitCast(repeated);
    };
}
test repeat {
    {
        const expected: @Vector(64, u8) = @splat('A');
        {
            const vec: @Vector(16, u8) = @splat('A');
            try testing.expectEqual(expected, repeat(vec, 4));
        }
        {
            const vec: @Vector(32, u8) = @splat('A');
            try testing.expectEqual(expected, repeat(vec, 2));
        }
    }
    {
        const expected: @Vector(48, u8) = @splat('B');

        const vec: @Vector(16, u8) = @splat('B');
        try testing.expectEqual(expected, repeat(vec, 3));
    }
    {
        const expected: @Vector(0, u8) = @splat(0);

        const vec: @Vector(16, u8) = @splat('C');
        try testing.expectEqual(expected, repeat(vec, 0));
    }
}

/// Returns a vector with only low nibbles of each `vec` byte.
pub fn getLowNibbles(vec: anytype) @TypeOf(vec) {
    return vec & @as(@TypeOf(vec), @splat(0b00001111));
}
test getLowNibbles {
    inline for (.{ 16, 32, 64 }) |vec_len| {
        {
            const expected: @Vector(vec_len, u8) =
                @splat(0b0000_0101);
            const vec: @Vector(vec_len, u8) =
                @splat(0b1111_0101);

            try testing.expectEqual(expected, getLowNibbles(vec));
        }
        {
            const expected: @Vector(vec_len, u8) = @splat(0);
            const vec: @Vector(vec_len, u8) = @splat(0);

            try testing.expectEqual(expected, getLowNibbles(vec));
        }
    }
}

/// Returns a vector with only high nibbles of each `vec` byte.
pub fn getHighNibbles(vec: anytype) @TypeOf(vec) {
    return vec >> @as(@TypeOf(vec), @splat(4));
}
test getHighNibbles {
    inline for (.{ 16, 32, 64 }) |vec_len| {
        {
            const expected: @Vector(16, u8) =
                @splat(0b0000_0101);
            const vec: @Vector(16, u8) =
                @splat(0b0101_1111);

            try testing.expectEqual(expected, getHighNibbles(vec));
        }
        {
            const expected: @Vector(vec_len, u8) = @splat(0);
            const vec: @Vector(vec_len, u8) = @splat(0);

            try testing.expectEqual(expected, getHighNibbles(vec));
        }
    }
}

/// Returns length of a vector.
pub fn len(comptime V: type) comptime_int {
    return @typeInfo(V).vector.len;
}

pub const x86 = struct {
    const hasFeature = Target.x86.featureSetHas;

    /// Maximum vector len of the target or `null` if it doesn't support SIMD.
    pub const vec_len: ?comptime_int =
        if (hasFeature(native_cpu.features, .avx512bw)) // `avx512bw` for instructions with bytes within 512-bit registers
            64
        else if (hasFeature(native_cpu.features, .avx2))
            32
        else if (hasFeature(native_cpu.features, .sse4_2))
            16
        else
            null;

    /// Compares each element of the two vectors producing a mask,
    /// where bit at the element index is set to 1 if the elements equal.
    pub inline fn eqlToBits128(a: @Vector(16, u8), b: @Vector(16, u8)) u64 {
        asm ("pcmpeqb %[a], %[b]"
            : [b] "+x" (b),
            : [a] "x" (a),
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
        const result = asm ("vpcmpeqb %[b], %[a], %[result]"
            : [result] "=x" (-> @Vector(32, u8)),
            : [a] "x" (a),
              [b] "x" (b),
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
            : [result] "=x" (-> @Vector(32, u8)),
            : [vec] "x" (vec),
              [mask] "x" (mask),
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

    /// Reads 64 bytes from aligned `ptr` into a vector.
    ///
    /// Zeroes bytes of the vector at indexes where `elem_mask` bits are zeros.
    pub fn loadMasked512(ptr: [*]align(64) const u8, elem_mask: u64) @Vector(64, u8) {
        return asm ("vmovdqu8 (%[ptr]), %[result] {%[elem_mask]}{z}"
            : [result] "=v" (-> @Vector(64, u8)),
            : [ptr] "r" (ptr),
              [elem_mask] "^Yk" (elem_mask),
        );
    }

    /// Returns a bit mask, where 1 is at bits,
    /// at which `vec` has bytes with the highest bit 1.
    inline fn vecToBits128(vec: @Vector(16, u8)) u64 {
        return asm ("pmovmskb %[vec], %[result]"
            : [result] "=r" (-> u64),
            : [vec] "x" (vec),
        );
    }

    /// Returns a bit mask, where 1 is at bits,
    /// at which `vec` has bytes with the highest bit 1.
    inline fn vecToBits256(vec: @Vector(16, u8)) u64 {
        return asm ("vpmovmskb %[vec], %[result]"
            : [result] "=r" (-> u64),
            : [vec] "x" (vec),
        );
    }
};
