const std = @import("std");
const prop = @import("prop");

pub const font5x7 = @import("font5x7.zig");

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,
};

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn contains(self: Rect, px: f32, py: f32) bool {
        if (!std.math.isFinite(px) or !std.math.isFinite(py)) return false;
        return px >= self.x and px <= self.x + self.w and py >= self.y and py <= self.y + self.h;
    }

    pub fn isValid(self: Rect) bool {
        return std.math.isFinite(self.x) and
            std.math.isFinite(self.y) and
            std.math.isFinite(self.w) and
            std.math.isFinite(self.h) and
            self.w >= 0.0 and
            self.h >= 0.0;
    }
};

test "gui Rect, Color, and font5x7 preserve validity and containment invariants" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            comptime {
                std.testing.refAllDecls(font5x7);
            }
            const x: f32 = @floatFromInt(smith.valueRangeAtMost(i16, -200, 400));
            const y: f32 = @floatFromInt(smith.valueRangeAtMost(i16, -200, 400));
            const w: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 0, 500));
            const h: f32 = @floatFromInt(smith.valueRangeAtMost(u16, 0, 500));
            const rect: Rect = .{ .x = x, .y = y, .w = w, .h = h };
            try std.testing.expect(rect.isValid());
            try std.testing.expect(rect.contains(x + w * 0.5, y + h * 0.5));
            try std.testing.expect(!rect.contains(std.math.nan(f32), y));
            try std.testing.expect(!rect.contains(x - 1.0, y));

            const neg_rect: Rect = .{ .x = x, .y = y, .w = -1.0, .h = h };
            try std.testing.expect(!neg_rect.isValid());

            const col: Color = .{
                .r = smith.value(u8),
                .g = smith.value(u8),
                .b = smith.value(u8),
            };
            try std.testing.expectEqual(@as(u8, 255), col.a);

            const scale: f32 = @floatFromInt(smith.valueRangeAtMost(u8, 1, 4));
            try std.testing.expect(font5x7.measureTextWidth("Puppet", scale) > 0.0);
            try std.testing.expect(font5x7.measureTextHeight(scale) > 0.0);
        }
    }.property, .{});
}
