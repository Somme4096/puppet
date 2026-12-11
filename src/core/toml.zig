const std = @import("std");
const prop = @import("prop");

pub const ParseError = error{
    OutOfMemory,
    UnexpectedEndOfInput,
    ExpectedSectionClose,
    InvalidSectionName,
    ExpectedEquals,
    InvalidKey,
    DuplicateKey,
    UnterminatedString,
    InvalidEscapeSequence,
    ControlCharacterInString,
    InvalidArraySyntax,
    HeterogeneousArray,
    InvalidValue,
    NonFiniteFloat,
    TrailingCharacters,
};

pub const Diagnostic = struct {
    line: usize = 0,
    message: []const u8 = "",
};

pub const Value = union(enum) {
    string: []const u8,
    boolean: bool,
    integer: i64,
    float: f64,
    string_array: []const []const u8,
};

pub const Entry = struct {
    section: []const u8,
    key: []const u8,
    value: Value,
    line: usize,
};

pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    entries: []const Entry,

    pub fn deinit(self: *Document) void {
        self.arena.deinit();
    }

    pub fn get(self: *const Document, section: []const u8, key: []const u8) ?Value {
        for (self.entries) |entry| {
            if (std.mem.eql(u8, entry.section, section) and std.mem.eql(u8, entry.key, key)) {
                return entry.value;
            }
        }
        return null;
    }
};

fn isBareChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
}

fn isHorizontalSpace(c: u8) bool {
    return c == ' ' or c == '\t';
}

const Scanner = struct {
    source: []const u8,
    index: usize = 0,
    line: usize = 1,
    diag: ?*Diagnostic = null,

    fn init(source: []const u8, diag: ?*Diagnostic) Scanner {
        var idx: usize = 0;
        if (std.mem.startsWith(u8, source, "\xEF\xBB\xBF")) {
            idx = 3;
        }
        return .{
            .source = source,
            .index = idx,
            .line = 1,
            .diag = diag,
        };
    }

    fn fail(self: *Scanner, err: ParseError, msg: []const u8) ParseError {
        if (self.diag) |d| {
            d.* = .{ .line = self.line, .message = msg };
        }
        return err;
    }

    fn failAt(self: *Scanner, at_line: usize, err: ParseError, msg: []const u8) ParseError {
        if (self.diag) |d| {
            d.* = .{ .line = at_line, .message = msg };
        }
        return err;
    }

    fn peek(self: *const Scanner) ?u8 {
        if (self.index >= self.source.len) return null;
        return self.source[self.index];
    }

    fn advance(self: *Scanner) ?u8 {
        if (self.index >= self.source.len) return null;
        const c = self.source[self.index];
        self.index += 1;
        if (c == '\n') self.line += 1;
        return c;
    }

    fn skipHorizontalSpace(self: *Scanner) void {
        while (self.peek()) |c| {
            if (!isHorizontalSpace(c)) break;
            self.index += 1;
        }
    }

    fn skipCommentToLineEnd(self: *Scanner) ParseError!void {
        while (self.peek()) |c| {
            if (c == '\n') break;
            if (c == '\r') {
                if (self.index + 1 < self.source.len and self.source[self.index + 1] == '\n') {
                    break;
                }
                return self.fail(error.ControlCharacterInString, "bare carriage return in comment");
            }
            if (c < 0x20 and c != '\t') {
                return self.fail(error.ControlCharacterInString, "control character in comment");
            }
            self.index += 1;
        }
    }

    fn skipSpaceAndComments(self: *Scanner) ParseError!void {
        while (self.peek()) |c| {
            if (isHorizontalSpace(c) or c == '\n') {
                _ = self.advance();
                continue;
            }
            if (c == '\r') {
                if (self.index + 1 < self.source.len and self.source[self.index + 1] == '\n') {
                    self.index += 2;
                    self.line += 1;
                    continue;
                }
                return self.fail(error.TrailingCharacters, "bare carriage return");
            }
            if (c == '#') {
                self.index += 1;
                try self.skipCommentToLineEnd();
                continue;
            }
            break;
        }
    }

    fn expectLineEndOrEof(self: *Scanner) ParseError!void {
        self.skipHorizontalSpace();
        if (self.peek()) |c| {
            if (c == '#') {
                self.index += 1;
                try self.skipCommentToLineEnd();
            }
        }
        const next = self.peek() orelse return;
        if (next == '\n') {
            _ = self.advance();
            return;
        }
        if (next == '\r') {
            if (self.index + 1 < self.source.len and self.source[self.index + 1] == '\n') {
                self.index += 2;
                self.line += 1;
                return;
            }
        }
        return self.fail(error.TrailingCharacters, "unexpected trailing characters on line");
    }

    fn parseBasicString(self: *Scanner, alloc: std.mem.Allocator) ParseError![]const u8 {
        const start_line = self.line;
        _ = self.advance();
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(alloc);

        while (self.peek()) |c| {
            if (c == '"') {
                _ = self.advance();
                return try buf.toOwnedSlice(alloc);
            }
            if (c == '\n' or c == '\r') {
                return self.failAt(start_line, error.UnterminatedString, "unterminated basic string");
            }
            if (c < 0x20 and c != '\t') {
                return self.fail(error.ControlCharacterInString, "unescaped control character in string");
            }
            if (c != '\\') {
                self.index += 1;
                try buf.append(alloc, c);
                continue;
            }

            self.index += 1;
            const esc = self.peek() orelse return self.failAt(start_line, error.UnterminatedString, "unterminated string escape");
            self.index += 1;
            switch (esc) {
                '"' => try buf.append(alloc, '"'),
                '\\' => try buf.append(alloc, '\\'),
                'n' => try buf.append(alloc, '\n'),
                'r' => try buf.append(alloc, '\r'),
                't' => try buf.append(alloc, '\t'),
                'b' => try buf.append(alloc, 0x08),
                'f' => try buf.append(alloc, 0x0C),
                'u', 'U' => {
                    const count: usize = if (esc == 'u') 4 else 8;
                    if (self.index + count > self.source.len) {
                        return self.fail(error.InvalidEscapeSequence, "incomplete unicode escape");
                    }
                    const hex = self.source[self.index .. self.index + count];
                    for (hex) |hc| {
                        if (!std.ascii.isHex(hc)) {
                            return self.fail(error.InvalidEscapeSequence, "invalid hex digit in unicode escape");
                        }
                    }
                    const codepoint = std.fmt.parseInt(u21, hex, 16) catch {
                        return self.fail(error.InvalidEscapeSequence, "unicode codepoint out of range");
                    };
                    if (!std.unicode.utf8ValidCodepoint(codepoint)) {
                        return self.fail(error.InvalidEscapeSequence, "invalid unicode scalar value");
                    }
                    var utf8_buf: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(codepoint, &utf8_buf) catch {
                        return self.fail(error.InvalidEscapeSequence, "failed encoding unicode scalar");
                    };
                    try buf.appendSlice(alloc, utf8_buf[0..len]);
                    self.index += count;
                },
                else => return self.fail(error.InvalidEscapeSequence, "unsupported string escape sequence"),
            }
        }
        return self.failAt(start_line, error.UnterminatedString, "unterminated basic string");
    }

    fn parseLiteralString(self: *Scanner, alloc: std.mem.Allocator) ParseError![]const u8 {
        const start_line = self.line;
        _ = self.advance();
        const start = self.index;
        while (self.peek()) |c| {
            if (c == '\'') {
                const slice = self.source[start..self.index];
                self.index += 1;
                return try alloc.dupe(u8, slice);
            }
            if (c == '\n' or c == '\r') {
                return self.failAt(start_line, error.UnterminatedString, "unterminated literal string");
            }
            if (c < 0x20 and c != '\t') {
                return self.fail(error.ControlCharacterInString, "control character in literal string");
            }
            self.index += 1;
        }
        return self.failAt(start_line, error.UnterminatedString, "unterminated literal string");
    }

    fn parseKeySegment(self: *Scanner, alloc: std.mem.Allocator) ParseError![]const u8 {
        const c = self.peek() orelse return self.fail(error.InvalidKey, "expected key");
        if (c == '"') return self.parseBasicString(alloc);
        if (c == '\'') return self.parseLiteralString(alloc);
        const start = self.index;
        while (self.peek()) |ch| {
            if (!isBareChar(ch)) break;
            self.index += 1;
        }
        if (self.index == start) {
            return self.fail(error.InvalidKey, "invalid or empty key");
        }
        return try alloc.dupe(u8, self.source[start..self.index]);
    }

    fn parseSectionHeader(self: *Scanner, alloc: std.mem.Allocator) ParseError![]const u8 {
        _ = self.advance();
        if (self.peek() == '[') {
            return self.fail(error.InvalidSectionName, "array-of-tables headers are not supported");
        }

        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(alloc);

        var first = true;
        while (true) {
            self.skipHorizontalSpace();
            const seg = self.parseKeySegment(alloc) catch {
                return self.fail(error.InvalidSectionName, "invalid section header name");
            };
            if (seg.len == 0) {
                return self.fail(error.InvalidSectionName, "empty section segment");
            }
            if (!first) {
                try out.append(alloc, '.');
            }
            first = false;
            try out.appendSlice(alloc, seg);

            self.skipHorizontalSpace();
            const next = self.peek() orelse return self.fail(error.ExpectedSectionClose, "unterminated section header");
            if (next == '.') {
                self.index += 1;
                continue;
            }
            if (next == ']') {
                self.index += 1;
                break;
            }
            return self.fail(error.ExpectedSectionClose, "expected closing bracket in section header");
        }

        try self.expectLineEndOrEof();
        return try out.toOwnedSlice(alloc);
    }

    fn parseStringArray(self: *Scanner, alloc: std.mem.Allocator) ParseError!Value {
        _ = self.advance();
        var items: std.ArrayList([]const u8) = .empty;
        errdefer items.deinit(alloc);

        while (true) {
            try self.skipSpaceAndComments();
            const c = self.peek() orelse return self.fail(error.UnexpectedEndOfInput, "unterminated array");
            if (c == ']') {
                self.index += 1;
                return .{ .string_array = try items.toOwnedSlice(alloc) };
            }

            const elem = switch (c) {
                '"' => try self.parseBasicString(alloc),
                '\'' => try self.parseLiteralString(alloc),
                else => return self.fail(error.HeterogeneousArray, "arrays must contain string elements"),
            };
            try items.append(alloc, elem);

            try self.skipSpaceAndComments();
            const sep = self.peek() orelse return self.fail(error.UnexpectedEndOfInput, "unterminated array");
            if (sep == ',') {
                self.index += 1;
                continue;
            }
            if (sep == ']') {
                self.index += 1;
                return .{ .string_array = try items.toOwnedSlice(alloc) };
            }
            return self.fail(error.InvalidArraySyntax, "expected comma or closing bracket in array");
        }
    }

    fn parseScalarToken(self: *Scanner, alloc: std.mem.Allocator) ParseError!Value {
        const start = self.index;
        while (self.peek()) |c| {
            if (isHorizontalSpace(c) or c == '#' or c == '\r' or c == '\n' or c == ',' or c == ']') break;
            self.index += 1;
        }
        const raw = self.source[start..self.index];
        if (raw.len == 0) {
            return self.fail(error.InvalidValue, "expected value after '='");
        }
        if (std.mem.eql(u8, raw, "true")) return .{ .boolean = true };
        if (std.mem.eql(u8, raw, "false")) return .{ .boolean = false };

        if (std.ascii.eqlIgnoreCase(raw, "inf") or
            std.ascii.eqlIgnoreCase(raw, "+inf") or
            std.ascii.eqlIgnoreCase(raw, "-inf") or
            std.ascii.eqlIgnoreCase(raw, "nan") or
            std.ascii.eqlIgnoreCase(raw, "+nan") or
            std.ascii.eqlIgnoreCase(raw, "-nan"))
        {
            return self.fail(error.NonFiniteFloat, "non-finite float literals are not allowed");
        }

        var clean: std.ArrayList(u8) = .empty;
        defer clean.deinit(alloc);

        const is_prefixed = raw.len >= 3 and raw[0] == '0' and
            (raw[1] == 'x' or raw[1] == 'o' or raw[1] == 'b');

        for (raw, 0..) |ch, i| {
            if (ch == '_') {
                if (i == 0 or i + 1 >= raw.len) {
                    return self.fail(error.InvalidValue, "invalid underscore placement in number");
                }
                const prev = raw[i - 1];
                const next = raw[i + 1];
                const valid_neighbors = if (is_prefixed)
                    std.ascii.isHex(prev) and std.ascii.isHex(next)
                else
                    std.ascii.isDigit(prev) and std.ascii.isDigit(next);
                if (!valid_neighbors) {
                    return self.fail(error.InvalidValue, "underscores in numbers must appear between digits");
                }
                continue;
            }
            try clean.append(alloc, ch);
        }

        const num_str = clean.items;
        if (is_prefixed) {
            const parsed_int = std.fmt.parseInt(i64, num_str, 0) catch {
                return self.fail(error.InvalidValue, "invalid prefixed integer literal");
            };
            return .{ .integer = parsed_int };
        }

        const has_dot = std.mem.indexOfScalar(u8, num_str, '.') != null;
        const has_exp = std.mem.indexOfAny(u8, num_str, "eE") != null;
        if (has_dot or has_exp) {
            if (std.mem.indexOfScalar(u8, num_str, '.')) |dot_idx| {
                if (dot_idx == 0 or dot_idx + 1 >= num_str.len) {
                    return self.fail(error.InvalidValue, "float decimal point requires digits on both sides");
                }
                if (!std.ascii.isDigit(num_str[dot_idx - 1]) or !std.ascii.isDigit(num_str[dot_idx + 1])) {
                    return self.fail(error.InvalidValue, "float decimal point requires digits on both sides");
                }
            }
            const digits_start: usize = if (num_str[0] == '+' or num_str[0] == '-') 1 else 0;
            const int_end = std.mem.indexOfAnyPos(u8, num_str, digits_start, ".eE") orelse num_str.len;
            const int_part = num_str[digits_start..int_end];
            if (int_part.len > 1 and int_part[0] == '0') {
                return self.fail(error.InvalidValue, "leading zeros are not allowed in float literals");
            }
            const parsed_float = std.fmt.parseFloat(f64, num_str) catch {
                return self.fail(error.InvalidValue, "invalid float literal");
            };
            if (!std.math.isFinite(parsed_float)) {
                return self.fail(error.NonFiniteFloat, "float literal overflowed to non-finite value");
            }
            return .{ .float = parsed_float };
        }

        const digits_start: usize = if (num_str[0] == '+' or num_str[0] == '-') 1 else 0;
        if (digits_start >= num_str.len) {
            return self.fail(error.InvalidValue, "invalid integer literal");
        }
        const digits = num_str[digits_start..];
        if (digits.len > 1 and digits[0] == '0') {
            return self.fail(error.InvalidValue, "leading zeros are not allowed in integer literals");
        }
        const parsed_int = std.fmt.parseInt(i64, num_str, 10) catch {
            return self.fail(error.InvalidValue, "invalid integer literal");
        };
        return .{ .integer = parsed_int };
    }

    fn parseValue(self: *Scanner, alloc: std.mem.Allocator) ParseError!Value {
        const c = self.peek() orelse return self.fail(error.UnexpectedEndOfInput, "expected value");
        return switch (c) {
            '"' => .{ .string = try self.parseBasicString(alloc) },
            '\'' => .{ .string = try self.parseLiteralString(alloc) },
            '[' => try self.parseStringArray(alloc),
            else => try self.parseScalarToken(alloc),
        };
    }
};

pub fn parse(gpa: std.mem.Allocator, source: []const u8, diag: ?*Diagnostic) ParseError!Document {
    if (diag) |d| d.* = .{};
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const alloc = arena.allocator();

    var scanner = Scanner.init(source, diag);
    var entries: std.ArrayList(Entry) = .empty;
    var current_section: []const u8 = "";

    while (true) {
        try scanner.skipSpaceAndComments();
        const next = scanner.peek() orelse break;
        if (next == '[') {
            current_section = try scanner.parseSectionHeader(alloc);
            continue;
        }

        const entry_line = scanner.line;
        const key = try scanner.parseKeySegment(alloc);
        if (key.len == 0) {
            return scanner.failAt(entry_line, error.InvalidKey, "empty key is not allowed");
        }
        scanner.skipHorizontalSpace();
        if (scanner.peek() == '.') {
            return scanner.failAt(entry_line, error.InvalidKey, "dotted inline keys are not supported, use [section] headers");
        }
        if (scanner.peek() != '=') {
            return scanner.failAt(entry_line, error.ExpectedEquals, "expected '=' after key");
        }
        scanner.index += 1;
        scanner.skipHorizontalSpace();

        const value = try scanner.parseValue(alloc);
        try scanner.expectLineEndOrEof();

        for (entries.items) |existing| {
            if (std.mem.eql(u8, existing.section, current_section) and std.mem.eql(u8, existing.key, key)) {
                return scanner.failAt(entry_line, error.DuplicateKey, "duplicate key in section");
            }
        }

        try entries.append(alloc, .{
            .section = current_section,
            .key = key,
            .value = value,
            .line = entry_line,
        });
    }

    return .{
        .arena = arena,
        .entries = try entries.toOwnedSlice(alloc),
    };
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

test "toml parser roundtrips escaped strings, arrays, booleans, integers, floats, and sections" {
    try prop.check({}, struct {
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

            var diag: Diagnostic = .{};
            var doc = try parse(gpa, out.writer.buffered(), &diag);
            defer doc.deinit();

            const inc = doc.get("", "includes") orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(@as(usize, 2), inc.string_array.len);
            try std.testing.expectEqualStrings("conf.d/a.toml", inc.string_array[0]);
            try std.testing.expectEqualStrings("local.toml", inc.string_array[1]);

            const got_str = doc.get("sample", "label") orelse return error.TestUnexpectedResult;
            try std.testing.expectEqualStrings(sample_str, got_str.string);
            try std.testing.expectEqual(flag, (doc.get("sample", "enabled") orelse return error.TestUnexpectedResult).boolean);
            try std.testing.expectEqual(@as(i64, num), (doc.get("sample", "count") orelse return error.TestUnexpectedResult).integer);
            try std.testing.expectApproxEqAbs(ratio, (doc.get("sample", "ratio") orelse return error.TestUnexpectedResult).float, 0.001);
        }
    }.property, .{});
}

test "toml parser handles multiline arrays, literal strings, comments, and rejects malformed inputs cleanly" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const valid_doc =
                \\# comment before includes
                \\includes = [
                \\  "first.toml", # inline comment
                \\  'second.toml',
                \\]
                \\[window]
                \\width = 1_280
                \\opacity = 0.85
                \\title = 'literal\path'
            ;
            var diag: Diagnostic = .{};
            var doc = try parse(gpa, valid_doc, &diag);
            defer doc.deinit();

            try std.testing.expectEqual(@as(i64, 1280), (doc.get("window", "width") orelse return error.TestUnexpectedResult).integer);
            try std.testing.expectEqualStrings("literal\\path", (doc.get("window", "title") orelse return error.TestUnexpectedResult).string);

            const invalid_cases = [_][]const u8{
                "[unclosed\nx = 1\n",
                "[[array_table]]\nx = 1\n",
                "missing_equals\n",
                "dup = 1\ndup = 2\n",
                "bad = \"unterminated\n",
                "bad = \"\\q\"\n",
                "bad = [1, 2]\n",
                "bad = 01\n",
                "bad = .5\n",
                "bad = nan\n",
                "bad = 1__0\n",
                "a.b = 1\n",
            };
            const idx: usize = smith.valueRangeAtMost(u8, 0, @intCast(invalid_cases.len - 1));
            var err_diag: Diagnostic = .{};
            try std.testing.expectError(
                switch (idx) {
                    0 => error.ExpectedSectionClose,
                    1 => error.InvalidSectionName,
                    2 => error.ExpectedEquals,
                    3 => error.DuplicateKey,
                    4 => error.UnterminatedString,
                    5 => error.InvalidEscapeSequence,
                    6 => error.HeterogeneousArray,
                    7 => error.InvalidValue,
                    8 => error.InvalidValue,
                    9 => error.NonFiniteFloat,
                    10 => error.InvalidValue,
                    else => error.InvalidKey,
                },
                parse(gpa, invalid_cases[idx], &err_diag),
            );
            try std.testing.expect(err_diag.line >= 1);
            try std.testing.expect(err_diag.message.len > 0);
        }
    }.property, .{});
}
