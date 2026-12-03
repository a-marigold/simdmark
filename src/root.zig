const std = @import("std");
const testing = std.testing;

const Tokenizer = @import("Tokenizer.zig");
const bits = @import("bits.zig");
const vec = @import("vec.zig");

test {
    testing.refAllDecls(Tokenizer);
    testing.refAllDecls(bits);
    testing.refAllDecls(vec);
}
