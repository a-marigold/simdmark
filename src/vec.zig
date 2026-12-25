//! Vector and SIMD

const std = @import("std");
const Target = std.Target;
const x86 = Target.x86;
const testing = std.testing;
const builtin = @import("builtin");

const native_cpu = builtin.target.cpu;

// TODO: update simd functions' docs

/// The maximum vector len of the `x86` target or `null` if it doesn't support SIMD.
pub const x86_vec_len: ?comptime_int =
    if (x86.featureSetHas(native_cpu.features, .avx512bw)) // At least `avx512bw` for byte shuffles
        64
    else if (x86.featureSetHas(native_cpu.features, .avx2))
        32
    else if (x86.featureSetHas(native_cpu.features, .sse4_2))
        16
    else
        null;

/// Returns the vector length of a vector type.
pub fn len(comptime V: type) comptime_int {
    return @typeInfo(V).vector.len;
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

pub const sse = struct {
    /// Returns a bitmask, where 1 is at bits,
    /// at which `a` and `b` vector elements are equal.
    pub inline fn eqlToBits(a: @Vector(16, u8), b: @Vector(16, u8)) u64 {
        // The instruction requires a mutable vector
        var b_copy = b;
        asm ("pcmpeqb %[a], %[b_copy]"
            : [b_copy] "+x" (b_copy),
            : [a] "x" (a),
        );
        return bitsFromVec(b_copy);
    }

    /// Returns a bitmask, where 1 is at bits,
    /// at which `a` and `b` vector elements are not equal.
    pub inline fn notEqlToBits(a: @Vector(16, u8), b: @Vector(16, u8)) u64 {
        return ~eqlToBits(a, b);
    }

    /// Permutes elements in `vec` based on `indexes` elements.
    ///
    /// Uses only 0..4 bits of indexes, but if
    /// the highest bit equals 1, `result[index]` is set to 0.
    ///
    /// Example:
    /// 1. `result[0] = vec[indexes[0]]`.
    /// 2. `result[1] = vec[indexes[1]]`.
    /// 3. ...
    pub inline fn shuffle(vec: @Vector(16, u8), indexes: @Vector(16, u8)) @Vector(16, u8) {
        // Copy because the instruction requires a mutable vector
        var vec_copy = vec;
        return asm ("pshufb %[indexes], %[vec_copy]"
            : [vec_copy] "+x" (vec_copy),
            : [indexes] "x" (indexes),
        );
    }

    /// Returns a bitmask, where 1 is at bits, at which
    /// `vec` has bytes with the highest bit set.
    inline fn bitsFromVec(vec: @Vector(16, u8)) u64 {
        return asm ("pmovmskb %[vec], %[result]"
            : [result] "=r" (-> u64),
            : [vec] "x" (vec),
        );
    }
};

pub const avx2 = struct {
    /// Returns a bitmask, where 1 is at bits,
    /// at which `a` and `b` vector elements are equal.
    pub inline fn eqlToBits(a: @Vector(32, u8), b: @Vector(32, u8)) u64 {
        const compared_vec = asm ("vpcmpeqb %[b], %[a], %[result]"
            : [result] "=x" (-> @Vector(32, u8)),
            : [a] "x" (a),
              [b] "x" (b),
        );
        return bitsFromVec(compared_vec);
    }

    /// Returns a bitmask, where 1 is at bits,
    /// at which `a` and `b` vector elements are not equal.
    pub inline fn notEqlToBits(a: @Vector(32, u8), b: @Vector(32, u8)) u64 {
        return ~eqlToBits(a, b);
    }

    /// If `a` element is greater than `b` element, writes
    /// a `11111111` byte to the resulting vector element.
    pub inline fn greaterThan(a: @Vector(32, u8), b: @Vector(32, u8)) @Vector(32, u8) {
        return asm ("vpcmpgtb %[b], %[a], %[result]"
            : [result] "=x" (-> @Vector(32, u8)),
            : [a] "x" (a),
              [b] "x" (b),
        );
    }

    /// A parallel `sse.shuffle` for 2 couples of `vec` and `indexes`.
    pub inline fn shuffle(vec: @Vector(32, u8), indexes: @Vector(32, u8)) @Vector(32, u8) {
        return asm ("vpshufb %[indexes], %[vec], %[result]"
            : [result] "=x" (-> @Vector(32, u8)),
            : [vec] "x" (vec),
              [indexes] "x" (indexes),
        );
    }

    /// Returns a bitmask, where 1 is at bits, at which
    /// `vec` has bytes with the highest bit set.
    inline fn bitsFromVec(vec: @Vector(32, u8)) u64 {
        return asm ("vpmovmskb %[vec], %[result]"
            : [result] "=r" (-> u64),
            : [vec] "x" (vec),
        );
    }
};

pub const avx512 = struct {
    /// Returns a bitmask, where 1 is at bits,
    /// at which `a` and `b` vector elements are equal.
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

    /// Returns a bitmask, where 1 is at bits,
    /// at which `a` and `b` vector elements are not equal.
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
    /// where 0 is at bits where `a[index] & b[index] == 0`
    /// and 1 is at bits where `a[index] & b[index] != 0`.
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

    /// Like a parallel `sse.shuffle` for 4 couples of `vec` and `indexes`.
    pub inline fn shuffle(vec: @Vector(64, u8), indexes: @Vector(64, u8)) @Vector(64, u8) {
        return asm ("vpshufb %[indexes], %[vec], %[result]"
            : [result] "=v" (-> @Vector(64, u8)),
            : [vec] "v" (vec),
              [indexes] "v" (indexes),
        );
    }

    /// Reads 64 bytes from aligned `ptr` into a vector.
    ///
    /// Zeroes bytes of the vector at indexes where `elem_mask` bits are zeros.
    ///
    /// It cannot cause a page fault:
    /// - `ptr` is aligned by 64, and the page size is a multiple of 64
    /// - elements that are unset in `elem_mask` don't cause
    ///   page fault according to the instruction spec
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
    /// res[0] = a[0] + a[1]     res[8] = b[0] + b[1]
    /// res[1] = a[2] + a[3]     res[9] = b[2] + b[3]
    /// // ...
    /// res[7] = a[14] + a[15]  res[15] = b[14] + b[15]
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
