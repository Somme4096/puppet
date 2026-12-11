const std = @import("std");
const prop = @import("prop");
pub const zig_toml = @import("toml");

pub const Parser = zig_toml.Parser;
pub const Parsed = zig_toml.Parsed;
pub const Table = zig_toml.Table;
pub const Value = zig_toml.Value;
pub const ValueList = zig_toml.ValueList;
pub const Date = zig_toml.Date;
pub const Time = zig_toml.Time;
pub const DateTime = zig_toml.DateTime;
pub const Position = zig_toml.Position;
pub const ErrorInfo = zig_toml.ErrorInfo;
pub const Options = zig_toml.Options;

pub const Diagnostic = struct {
    line: usize = 0,
    message: []const u8 = "",
};

fn stripUtf8Bom(source: []const u8) []const u8 {
    if (std.mem.startsWith(u8, source, "\xEF\xBB\xBF")) {
        return source[3..];
    }
    return source;
}

fn findKeyLine(source: []const u8, key: []const u8) usize {
    if (key.len == 0) return 1;
    var line_no: usize = 1;
    var it = std.mem.splitScalar(u8, source, '\n');
    while (it.next()) |raw_line| : (line_no += 1) {
        const trimmed = std.mem.trim(u8, raw_line, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;
        if (std.mem.indexOf(u8, trimmed, key) != null) return line_no;
    }
    return 1;
}

pub fn parseStruct(
    comptime T: type,
    gpa: std.mem.Allocator,
    source: []const u8,
    disallow_unknown_fields: bool,
    diag: ?*Diagnostic,
) !Parsed(T) {
    if (diag) |d| d.* = .{};
    const input = stripUtf8Bom(source);

    var parser = Parser(T).init(gpa);
    defer parser.deinit();
    parser.options = .{ .disallow_unknown_fields = disallow_unknown_fields };

    return parser.parseString(input) catch |err| {
        if (diag) |d| {
            if (parser.error_info) |einfo| {
                switch (einfo) {
                    .parse => |pos| {
                        d.* = .{
                            .line = @max(@as(usize, 1), pos.line),
                            .message = "TOML syntax error",
                        };
                    },
                    .unknown_fields => |uf| {
                        const probe_key = if (uf.keys.len > 0)
                            uf.keys[0]
                        else if (uf.path.len > 0)
                            uf.path[uf.path.len - 1]
                        else
                            "";
                        d.* = .{
                            .line = findKeyLine(input, probe_key),
                            .message = "unknown configuration key or section",
                        };
                    },
                    .struct_mapping => |fp| {
                        const probe_key = if (fp.len > 0) fp[fp.len - 1] else "";
                        d.* = .{
                            .line = findKeyLine(input, probe_key),
                            .message = switch (err) {
                                error.IntegerOutOfRange => "integer value out of range",
                                else => "invalid configuration value type",
                            },
                        };
                    },
                }
            } else {
                d.* = .{ .line = 1, .message = "failed to parse TOML configuration" };
            }
        }
        return err;
    };
}

pub fn parseTable(
    gpa: std.mem.Allocator,
    source: []const u8,
    diag: ?*Diagnostic,
) !Parsed(Table) {
    return parseStruct(Table, gpa, source, false, diag);
}

pub fn writeEscapedString(writer: *std.Io.Writer, value: []const u8) !void {
    try writer.writeByte('"');
    for (value) |c| {
        switch (c) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            0x08 => try writer.writeAll("\\b"),
            0x0C => try writer.writeAll("\\f"),
            else => {
                if (c < 0x20 or c == 0x7F) {
                    try writer.print("\\u{X:0>4}", .{c});
                } else {
                    try writer.writeByte(c);
                }
            },
        }
    }
    try writer.writeByte('"');
}

pub fn writeSection(writer: *std.Io.Writer, name: []const u8) !void {
    try writer.print("[{s}]\n", .{name});
}

pub fn writeStringField(writer: *std.Io.Writer, key: []const u8, value: []const u8) !void {
    try writer.print("{s} = ", .{key});
    try writeEscapedString(writer, value);
    try writer.writeByte('\n');
}

pub fn writeBoolField(writer: *std.Io.Writer, key: []const u8, value: bool) !void {
    try writer.print("{s} = {s}\n", .{ key, if (value) "true" else "false" });
}

pub fn writeIntField(writer: *std.Io.Writer, key: []const u8, value: i64) !void {
    try writer.print("{s} = {d}\n", .{ key, value });
}

pub fn writeFloatField(writer: *std.Io.Writer, key: []const u8, value: f64) !void {
    const clean = if (std.math.isFinite(value)) value else 0.0;
    var buf: [64]u8 = undefined;
    const formatted = try std.fmt.bufPrint(&buf, "{d:.4}", .{clean});
    var trimmed = formatted;
    if (std.mem.indexOfScalar(u8, trimmed, '.')) |dot_pos| {
        while (trimmed.len > dot_pos + 2 and trimmed[trimmed.len - 1] == '0') {
            trimmed = trimmed[0 .. trimmed.len - 1];
        }
    }
    try writer.print("{s} = {s}\n", .{ key, trimmed });
}

pub fn writeStringArrayField(writer: *std.Io.Writer, key: []const u8, items: []const []const u8) !void {
    try writer.print("{s} = [", .{key});
    for (items, 0..) |item, i| {
        if (i > 0) try writer.writeAll(", ");
        try writeEscapedString(writer, item);
    }
    try writer.writeAll("]\n");
}

test "zig-toml parseStruct roundtrips formatted sections, escaped strings, arrays, ints, floats, and enums" {
    try prop.check({}, struct {
        const SampleMode = enum { alpha, beta };
        const SampleSection = struct {
            label: []const u8 = "",
            enabled: bool = false,
            count: i32 = 0,
            ratio: f64 = 0.0,
            mode: SampleMode = .alpha,
        };
        const SampleDoc = struct {
            includes: ?[]const []const u8 = null,
            sample: ?SampleSection = null,
        };

        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-./\"\\\n\t";
            var str_buf: [24]u8 = undefined;
            const str_len = smith.valueRangeAtMost(u8, 0, @intCast(str_buf.len));
            for (str_buf[0..str_len]) |*slot| {
                slot.* = alphabet[smith.valueRangeAtMost(u8, 0, @intCast(alphabet.len - 1))];
            }
            const sample_str = str_buf[0..str_len];
            const flag = smith.value(bool);
            const num = smith.valueRangeAtMost(i32, -100_000, 100_000);
            const ratio = @as(f64, @floatFromInt(smith.valueRangeAtMost(i16, -2000, 4000))) / 100.0;
            const mode = smith.value(SampleMode);

            var out: std.Io.Writer.Allocating = .init(gpa);
            defer out.deinit();
            try out.writer.writeAll("# generated header comment\n");
            try writeStringArrayField(&out.writer, "includes", &.{ "conf.d/a.toml", "local.toml" });
            try out.writer.writeByte('\n');
            try writeSection(&out.writer, "sample");
            try writeStringField(&out.writer, "label", sample_str);
            try writeBoolField(&out.writer, "enabled", flag);
            try writeIntField(&out.writer, "count", num);
            try writeFloatField(&out.writer, "ratio", ratio);
            try writeStringField(&out.writer, "mode", @tagName(mode));

            var diag: Diagnostic = .{};
            var parsed = try parseStruct(SampleDoc, gpa, out.writer.buffered(), true, &diag);
            defer parsed.deinit();

            const inc = parsed.value.includes orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(@as(usize, 2), inc.len);
            try std.testing.expectEqualStrings("conf.d/a.toml", inc[0]);
            try std.testing.expectEqualStrings("local.toml", inc[1]);

            const sec = parsed.value.sample orelse return error.TestUnexpectedResult;
            try std.testing.expectEqualStrings(sample_str, sec.label);
            try std.testing.expectEqual(flag, sec.enabled);
            try std.testing.expectEqual(num, sec.count);
            try std.testing.expectEqual(mode, sec.mode);
            try std.testing.expectApproxEqAbs(ratio, sec.ratio, 0.001);
        }
    }.property, .{});
}

test "zig-toml parseStruct supports dotted keys, inline tables, and reports diagnostics on invalid TOML" {
    try prop.check({}, struct {
        const WindowCfg = struct {
            width: ?u32 = null,
            opacity: ?f32 = null,
            title: ?[]const u8 = null,
        };
        const Doc = struct {
            includes: ?[]const []const u8 = null,
            window: ?WindowCfg = null,
        };

        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const valid_doc =
                \\includes = [
                \\  "first.toml", # inline comment
                \\  'second.toml',
                \\]
                \\window.width = 1_280
                \\window.opacity = 0.85
                \\window.title = 'literal\path'
            ;
            var diag: Diagnostic = .{};
            var parsed = try parseStruct(Doc, gpa, valid_doc, true, &diag);
            defer parsed.deinit();

            try std.testing.expectEqual(@as(u32, 1280), parsed.value.window.?.width.?);
            try std.testing.expectEqualStrings("literal\\path", parsed.value.window.?.title.?);

            const invalid_cases = [_][]const u8{
                "[unclosed\nx = 1\n",
                "[unknown_section]\nx = 1\n",
                "[window]\nwidth = \"wrong_type\"\n",
                "[window]\nwidth = -50\n",
                "[window]\ntitle = \"unterminated\n",
            };
            const idx: usize = smith.valueRangeAtMost(u8, 0, @intCast(invalid_cases.len - 1));
            var err_diag: Diagnostic = .{};
            try std.testing.expectError(
                switch (idx) {
                    0 => error.UnexpectedToken,
                    1 => error.UnknownField,
                    2 => error.InvalidValueType,
                    3 => error.IntegerOutOfRange,
                    else => error.InvalidCharacter,
                },
                parseStruct(Doc, gpa, invalid_cases[idx], true, &err_diag),
            );
            try std.testing.expect(err_diag.line >= 1);
            try std.testing.expect(err_diag.message.len > 0);
        }
    }.property, .{});
}
