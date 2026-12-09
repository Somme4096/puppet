const builtin = @import("builtin");
const std = @import("std");

pub const Options = struct {
    trials: u32 = 256,
    seed: u64 = 0x9e3779b97f4a7c15,
    max_bytes: usize = 512,
    corpus: []const []const u8 = &.{},
};

pub inline fn check(
    context: anytype,
    comptime property: fn (@TypeOf(context), *std.testing.Smith) anyerror!void,
    comptime options: Options,
) anyerror!void {
    comptime {
        if (options.trials == 0) @compileError("property tests require at least one trial");
        if (options.max_bytes == 0) @compileError("property tests require a non-empty input buffer");
    }

    if (builtin.fuzz) {
        return std.testing.fuzz(context, property, .{ .corpus = options.corpus });
    }

    var prng = std.Random.DefaultPrng.init(options.seed);
    const random = prng.random();
    var buf: [options.max_bytes]u8 = undefined;

    for (0..options.trials) |_| {
        const len = random.uintAtMost(usize, options.max_bytes);
        random.bytes(buf[0..len]);
        var smith: std.testing.Smith = .{ .in = buf[0..len] };
        try property(context, &smith);
    }

    try std.testing.fuzz(context, property, .{ .corpus = options.corpus });
}

test "smith generates bounded integers within requested range" {
    try check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const lo = smith.value(i16);
            const hi = smith.valueRangeAtMost(i16, lo, std.math.maxInt(i16));
            const value = smith.valueRangeAtMost(i16, lo, hi);
            try std.testing.expect(value >= lo);
            try std.testing.expect(value <= hi);
        }
    }.property, .{});
}
