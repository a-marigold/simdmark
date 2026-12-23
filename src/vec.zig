//! Vector and SIMD

const std = @import("std");
const Target = std.Target;
const x86 = Target.x86;
const testing = std.testing;
const builtin = @import("builtin");

const native_cpu = builtin.target.cpu;

// TODO: update simd functions' docs

/// Maximum vector len of the `x86` target or `null` if it doesn't support SIMD.
pub const x86_vec_len: ?comptime_int =
    if (x86.featureSetHas(native_cpu.features, .avx512bw)) // At least `avx512bw` for byte shuffles
        64
    else if (x86.featureSetHas(native_cpu.features, .avx2))
        32
    else if (x86.featureSetHas(native_cpu.features, .sse4_2))
        16
    else
        null;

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

pub const sse = struct {
    /// Compares each element of the two vectors producing a mask,
    /// where bit at the element index is set to 1 if the elements equal.
    pub inline fn eqlToBits(a: @Vector(16, u8), b: @Vector(16, u8)) u64 {
        // The instruction requires a mutable vector
        var b_copy = b;
        asm ("pcmpeqb %[a], %[b_copy]"
            : [b_copy] "+x" (b_copy),
            : [a] "x" (a),
        );

        return bitsFromVec(b_copy);
    }

    /// Compares each element of the two vectors producing a mask,
    /// where bit at elements' index is set to 1 if the elements don't equal.
    pub inline fn notEqlToBits(a: @Vector(16, u8), b: @Vector(16, u8)) u64 {
        return ~eqlToBits(a, b);
    }

    /// Permutes elements in `vec` based on `mask` elements.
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
    pub inline fn shuffle(vec: @Vector(16, u8), mask: @Vector(16, u8)) @Vector(16, u8) {
        // The instruction requires a mutable vector

        var vec_copy = vec;

        return asm ("pshufb %[mask], %[vec_copy]"
            : [vec_copy] "+v" (vec_copy),
            : [mask] "v" (mask),
        );
    }

    /// Returns a bitmask, where 1 is at bits,
    /// at which `vec` has bytes with the highest bit 1.
    inline fn bitsFromVec(vec: @Vector(16, u8)) u64 {
        return asm ("pmovmskb %[vec], %[result]"
            : [result] "=r" (-> u64),
            : [vec] "x" (vec),
        );
    }
};

pub const avx2 = struct {
    /// Compares each element of the two vectors producing a mask,
    /// where bit at elements' index is set to 1 if the elements equal.
    pub inline fn eqlToBits(a: @Vector(32, u8), b: @Vector(32, u8)) u64 {
        const result = asm ("vpcmpeqb %[b], %[a], %[result]"
            : [result] "=x" (-> @Vector(32, u8)),
            : [a] "x" (a),
              [b] "x" (b),
        );
        return bitsFromVec(result);
    }

    /// Compares each element of the two vectors producing a mask,
    /// where bit at the element index is set to 1 if the elements don't equal.
    pub inline fn notEqlToBits(a: @Vector(32, u8), b: @Vector(32, u8)) u64 {
        return ~eqlToBits(a, b);
    }

    /// 0..16 elements of `mask` index 0..16 elements of `vec`,
    /// and 16..32 elements of mask index 16..32 elements of `vec`.
    ///
    /// That is, it is like a parallel `shuffle128` for two masks and vectors.
    ///
    /// Returns the resulting vector.
    pub inline fn shuffle(vec: @Vector(32, u8), mask: @Vector(32, u8)) @Vector(32, u8) {
        return asm ("vpshufb %[mask], %[vec], %[result]"
            : [result] "=x" (-> @Vector(32, u8)),
            : [vec] "x" (vec),
              [mask] "x" (mask),
        );
    }

    /// Returns a bitmask, where 1 is at bits,
    /// at which `vec` has bytes with the highest bit 1.
    inline fn bitsFromVec(vec: @Vector(32, u8)) u64 {
        return asm ("vpmovmskb %[vec], %[result]"
            : [result] "=r" (-> u64),
            : [vec] "x" (vec),
        );
    }
};

pub const avx512 = struct {
    /// Compares each element of the two vectors producing a mask,
    /// where bit at the element index is set to 1 if the elements equal.
    pub inline fn eqlToBits(a: @Vector(64, u8), b: @Vector(64, u8)) u64 {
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
    pub inline fn notEqlToBits(a: @Vector(64, u8), b: @Vector(64, u8)) u64 {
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
    pub inline fn andToBits(a: @Vector(64, u8), b: @Vector(64, u8)) u64 {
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

    /// Does 4 shuffles in parallel for four 16-byte masks and vectors.
    ///
    /// Returns the resulting vector.
    pub inline fn shuffle(vec: @Vector(64, u8), mask: @Vector(64, u8)) @Vector(64, u8) {
        return asm ("vpshufb %[mask], %[vec], %[result]"
            : [result] "=v" (-> @Vector(64, u8)),
            : [vec] "v" (vec),
              [mask] "v" (mask),
        );
    }

    /// Reads 64 bytes from aligned `ptr` into a vector.
    ///
    /// Zeroes bytes of the vector at indexes where `elem_mask` bits are zeros.
    pub inline fn loadMasked(ptr: [*]align(64) const u8, elem_mask: u64) @Vector(64, u8) {
        return asm ("vmovdqu8 (%[ptr]), %[result] {%[elem_mask]}{z}"
            : [result] "=v" (-> @Vector(64, u8)),
            : [ptr] "r" (ptr),
              [elem_mask] "^Yk" (elem_mask),
        );
    }
};

pub const neon = struct {
    /// Adds two-byte pairs of vectors and writes it to the resulting vector:
    /// ```
    /// res[0] = a[0] + a[1]
    /// res[1] = a[2] + a[3]
    /// // ...
    /// res[15] = a[14] + a[15]
    ///
    /// res[16] = b[0] + b[1]
    /// res[17] = b[2] + b[3]
    /// // ...
    /// res[31] = b[14] + b[15]
    /// ```
    pub inline fn addPairwise(a: @Vector(16, u8), b: @Vector(16, u8)) @Vector(16, u8) {
        return asm ("addp %[result].16b, %[a].16b, %[b].16b"
            : [result] "=w" (-> @Vector(16, u8)),
            : [a] "w" (a),
              [b] "w" (b),
        );
    }

    /// Moves a 8-byte half of `vec` into `u64`.
    pub inline fn moveHalf(comptime half: enum(u8) { first = 0, second = 1 }, vec: @Vector(16, u8)) u64 {
        return asm ("umov %[result], %[vec].d[%[half]]"
            : [result] "=r" (-> u64),
            : [vec] "w" (vec),
              [half] "i" (half),
        );
    }
};
