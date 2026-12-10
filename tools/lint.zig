const std = @import("std");
const Io = std.Io;
const prop = @import("prop");

pub const Rule = enum {
    comment_semicolon,
    multiline_comment,
    prose_semicolon,
    commit_msg_semicolon,
    forbidden_markdown_file,
    non_property_test,
    zig_parse_error,
};

pub const Violation = struct {
    rule: Rule,
    path: []const u8,
    line: usize,
    detail: []const u8,
};

pub const CommentStyle = enum {
    hash,
    double_slash,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const io = init.io;

    var violations: std.ArrayList(Violation) = .empty;
    defer violations.deinit(arena);

    if (args.len >= 3 and std.mem.eql(u8, args[1], "--commit-msg")) {
        const msg_path = args[2];
        const source = try Io.Dir.cwd().readFileAlloc(io, msg_path, arena, .limited(1024 * 1024));
        try checkCommitMessage(arena, msg_path, source, &violations);
    } else {
        try lintRepository(arena, io, &violations);
    }

    if (violations.items.len > 0) {
        var stderr_buffer: [4096]u8 = undefined;
        var stderr_writer: Io.File.Writer = .init(.stderr(), io, &stderr_buffer);
        const w = &stderr_writer.interface;
        for (violations.items) |v| {
            try w.print("{s}:{d}: [{s}] {s}\n", .{ v.path, v.line, @tagName(v.rule), v.detail });
        }
        try w.flush();
        std.process.exit(1);
    }
}

fn lintRepository(arena: std.mem.Allocator, io: Io, violations: *std.ArrayList(Violation)) !void {
    const cwd = Io.Dir.cwd();
    var root_dir = try cwd.openDir(io, ".", .{ .iterate = true });
    defer root_dir.close(io);

    var walker = try root_dir.walkSelectively(arena);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        if (isIgnoredPath(entry.path)) continue;
        if (entry.kind == .directory) {
            try walker.enter(io, entry);
            continue;
        }
        if (entry.kind != .file) continue;

        const path_copy = try arena.dupe(u8, entry.path);

        if (isMarkdownPath(path_copy)) {
            if (!isAllowedMarkdownPath(path_copy)) {
                try violations.append(arena, .{
                    .rule = .forbidden_markdown_file,
                    .path = path_copy,
                    .line = 1,
                    .detail = "only README.md and AGENTS.md are permitted as Markdown files",
                });
                continue;
            }
            const source = try cwd.readFileAlloc(io, path_copy, arena, .limited(8 * 1024 * 1024));
            try checkMarkdownProse(arena, path_copy, source, violations);
            continue;
        }

        if (std.mem.endsWith(u8, path_copy, ".zig")) {
            const source = try cwd.readFileAllocOptions(io, path_copy, arena, .limited(8 * 1024 * 1024), .of(u8), 0);
            try checkZigComments(arena, path_copy, source, violations);
            try checkZigPropertyTests(arena, path_copy, source, violations);
            continue;
        }

        if (std.mem.endsWith(u8, path_copy, ".zig.zon")) {
            const source = try cwd.readFileAllocOptions(io, path_copy, arena, .limited(8 * 1024 * 1024), .of(u8), 0);
            try checkZigComments(arena, path_copy, source, violations);
            continue;
        }

        if (std.mem.endsWith(u8, path_copy, ".toml")) {
            const source = try cwd.readFileAlloc(io, path_copy, arena, .limited(8 * 1024 * 1024));
            try checkLineComments(arena, path_copy, source, .hash, violations);
            continue;
        }

        if (std.mem.endsWith(u8, path_copy, ".pkl")) {
            const source = try cwd.readFileAlloc(io, path_copy, arena, .limited(8 * 1024 * 1024));
            try checkLineComments(arena, path_copy, source, .double_slash, violations);
            continue;
        }
    }
}

pub fn isIgnoredPath(path: []const u8) bool {
    if (std.mem.eql(u8, path, "assets/live2d") or std.mem.startsWith(u8, path, "assets/live2d/")) {
        return true;
    }
    if (std.mem.eql(u8, path, "web/dist") or std.mem.startsWith(u8, path, "web/dist/")) {
        return true;
    }
    if (std.mem.eql(u8, path, "web/node_modules") or std.mem.startsWith(u8, path, "web/node_modules/")) {
        return true;
    }
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".git")) return true;
        if (std.mem.eql(u8, seg, ".zig-cache")) return true;
        if (std.mem.eql(u8, seg, "zig-out")) return true;
        if (std.mem.eql(u8, seg, "node_modules")) return true;
    }
    return false;
}

pub fn isMarkdownPath(path: []const u8) bool {
    return endsWithIgnoreCase(path, ".md") or endsWithIgnoreCase(path, ".markdown");
}

pub fn isAllowedMarkdownPath(path: []const u8) bool {
    return std.mem.eql(u8, path, "README.md") or std.mem.eql(u8, path, "AGENTS.md");
}

fn endsWithIgnoreCase(haystack: []const u8, suffix: []const u8) bool {
    if (haystack.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[haystack.len - suffix.len ..], suffix);
}

fn lineOfOffset(source: []const u8, offset: usize) usize {
    var line: usize = 1;
    for (source[0..@min(offset, source.len)]) |c| {
        if (c == '\n') line += 1;
    }
    return line;
}

fn recordComment(
    gpa: std.mem.Allocator,
    path: []const u8,
    line: usize,
    text: []const u8,
    prev_comment_line: *?usize,
    violations: *std.ArrayList(Violation),
) !void {
    if (std.mem.indexOfScalar(u8, text, ';') != null) {
        try violations.append(gpa, .{
            .rule = .comment_semicolon,
            .path = path,
            .line = line,
            .detail = "use period and comma instead of semicolon in comments",
        });
    }
    if (prev_comment_line.*) |prev| {
        if (line == prev + 1) {
            try violations.append(gpa, .{
                .rule = .multiline_comment,
                .path = path,
                .line = line,
                .detail = "comments inside code must not exceed one line",
            });
        }
    }
    prev_comment_line.* = line;
}

pub fn checkZigComments(
    gpa: std.mem.Allocator,
    path: []const u8,
    source: [:0]const u8,
    violations: *std.ArrayList(Violation),
) !void {
    var tokenizer = std.zig.Tokenizer.init(source);
    var prev_end: usize = 0;
    var prev_comment_line: ?usize = null;

    while (true) {
        const tok = tokenizer.next();
        const trivia = source[prev_end..tok.loc.start];
        var pos: usize = 0;
        while (pos + 1 < trivia.len) {
            if (trivia[pos] == '/' and trivia[pos + 1] == '/') {
                const line_start = pos;
                while (pos < trivia.len and trivia[pos] != '\n') : (pos += 1) {}
                const abs_offset = prev_end + line_start;
                try recordComment(gpa, path, lineOfOffset(source, abs_offset), trivia[line_start..pos], &prev_comment_line, violations);
            } else {
                pos += 1;
            }
        }

        if (tok.tag == .doc_comment or tok.tag == .container_doc_comment) {
            const text = source[tok.loc.start..tok.loc.end];
            try recordComment(gpa, path, lineOfOffset(source, tok.loc.start), text, &prev_comment_line, violations);
        }

        prev_end = tok.loc.end;
        if (tok.tag == .eof) break;
    }
}

pub fn checkLineComments(
    gpa: std.mem.Allocator,
    path: []const u8,
    source: []const u8,
    style: CommentStyle,
    violations: *std.ArrayList(Violation),
) !void {
    var line_no: usize = 0;
    var prev_comment_line: ?usize = null;
    var lines = std.mem.splitScalar(u8, source, '\n');

    while (lines.next()) |raw_line| {
        line_no += 1;
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (findCommentStart(line, style)) |start| {
            try recordComment(gpa, path, line_no, line[start..], &prev_comment_line, violations);
        }
    }
}

fn findCommentStart(line: []const u8, style: CommentStyle) ?usize {
    var in_double = false;
    var in_single = false;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        const c = line[i];
        if (in_double) {
            if (c == '\\' and i + 1 < line.len) {
                i += 1;
            } else if (c == '"') {
                in_double = false;
            }
            continue;
        }
        if (in_single) {
            if (c == '\'') in_single = false;
            continue;
        }
        if (c == '"') {
            in_double = true;
            continue;
        }
        if (style == .hash and c == '\'') {
            in_single = true;
            continue;
        }
        switch (style) {
            .hash => if (c == '#') return i,
            .double_slash => if (c == '/' and i + 1 < line.len and line[i + 1] == '/') return i,
        }
    }
    return null;
}

pub fn checkMarkdownProse(
    gpa: std.mem.Allocator,
    path: []const u8,
    source: []const u8,
    violations: *std.ArrayList(Violation),
) !void {
    var line_no: usize = 0;
    var fence_char: u8 = 0;
    var fence_len: usize = 0;
    var lines = std.mem.splitScalar(u8, source, '\n');

    while (lines.next()) |raw_line| {
        line_no += 1;
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const trimmed = std.mem.trimStart(u8, line, " \t");

        if (fence_len > 0) {
            var count: usize = 0;
            while (count < trimmed.len and trimmed[count] == fence_char) : (count += 1) {}
            if (count >= fence_len and std.mem.trim(u8, trimmed[count..], " \t").len == 0) {
                fence_len = 0;
                fence_char = 0;
            }
            continue;
        }

        if (trimmed.len >= 3 and (trimmed[0] == '`' or trimmed[0] == '~')) {
            const ch = trimmed[0];
            var count: usize = 0;
            while (count < trimmed.len and trimmed[count] == ch) : (count += 1) {}
            if (count >= 3) {
                fence_char = ch;
                fence_len = count;
                continue;
            }
        }

        if (hasSemicolonOutsideInlineCode(line)) {
            try violations.append(gpa, .{
                .rule = .prose_semicolon,
                .path = path,
                .line = line_no,
                .detail = "use period and comma instead of semicolon in prose",
            });
        }
    }
}

fn hasSemicolonOutsideInlineCode(line: []const u8) bool {
    var i: usize = 0;
    var code_ticks: usize = 0;
    while (i < line.len) {
        if (line[i] == '`') {
            var run: usize = 0;
            while (i + run < line.len and line[i + run] == '`') : (run += 1) {}
            if (code_ticks == 0) {
                code_ticks = run;
            } else if (code_ticks == run) {
                code_ticks = 0;
            }
            i += run;
            continue;
        }
        if (code_ticks == 0 and line[i] == ';') return true;
        i += 1;
    }
    return false;
}

pub fn checkCommitMessage(
    gpa: std.mem.Allocator,
    path: []const u8,
    source: []const u8,
    violations: *std.ArrayList(Violation),
) !void {
    var line_no: usize = 0;
    var lines = std.mem.splitScalar(u8, source, '\n');

    while (lines.next()) |raw_line| {
        line_no += 1;
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (std.mem.startsWith(u8, line, "# ------------------------ >8 ------------------------")) break;
        if (std.mem.startsWith(u8, line, "#")) continue;
        if (std.mem.indexOfScalar(u8, line, ';') != null) {
            try violations.append(gpa, .{
                .rule = .commit_msg_semicolon,
                .path = path,
                .line = line_no,
                .detail = "use period and comma instead of semicolon in commit messages",
            });
        }
    }
}

pub fn checkZigPropertyTests(
    gpa: std.mem.Allocator,
    path: []const u8,
    source: [:0]const u8,
    violations: *std.ArrayList(Violation),
) !void {
    var tree = try std.zig.Ast.parse(gpa, source, .{ .mode = .zig });
    defer tree.deinit(gpa);

    if (tree.errors.len > 0) {
        try violations.append(gpa, .{
            .rule = .zig_parse_error,
            .path = path,
            .line = 1,
            .detail = "failed to parse Zig source",
        });
        return;
    }

    const allow_bare_check = std.mem.eql(u8, path, "src/prop.zig");

    for (0..tree.nodes.len) |idx| {
        const node: std.zig.Ast.Node.Index = @fromBackingInt(@intCast(idx));
        if (tree.nodeTag(node) != .test_decl) continue;

        const body = tree.nodeData(node).opt_token_and_node[1];
        var stmt_buf: [2]std.zig.Ast.Node.Index = undefined;
        const stmts = tree.blockStatements(&stmt_buf, body) orelse &.{};

        if (stmts.len != 1 or !isPropertyCheckStmt(&tree, stmts[0], allow_bare_check)) {
            const tok = tree.nodeMainToken(node);
            try violations.append(gpa, .{
                .rule = .non_property_test,
                .path = path,
                .line = lineOfOffset(source, tree.tokenStart(tok)),
                .detail = "every test block must execute solely through prop.check",
            });
        }
    }
}

fn isPropertyCheckStmt(tree: *const std.zig.Ast, stmt: std.zig.Ast.Node.Index, allow_bare_check: bool) bool {
    if (tree.nodeTag(stmt) != .@"try") return false;
    const expr = tree.nodeData(stmt).node;
    var call_buf: [1]std.zig.Ast.Node.Index = undefined;
    const call = tree.fullCall(&call_buf, expr) orelse return false;
    const fn_expr = call.ast.fn_expr;

    if (allow_bare_check and tree.nodeTag(fn_expr) == .identifier) {
        return std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(fn_expr)), "check");
    }

    if (tree.nodeTag(fn_expr) != .field_access) return false;
    const outer = tree.nodeData(fn_expr).node_and_token;
    if (!std.mem.eql(u8, tree.tokenSlice(outer[1]), "check")) return false;

    const lhs = outer[0];
    return switch (tree.nodeTag(lhs)) {
        .identifier => std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(lhs)), "prop"),
        .field_access => std.mem.eql(u8, tree.tokenSlice(tree.nodeData(lhs).node_and_token[1]), "prop"),
        else => false,
    };
}

fn generateSafeWord(smith: *std.testing.Smith, buf: []u8) []const u8 {
    const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789_- ";
    const len = smith.valueRangeAtMost(u8, 1, @intCast(buf.len));
    for (buf[0..len]) |*slot| {
        const idx = smith.valueRangeAtMost(u8, 0, @intCast(alphabet.len - 1));
        slot.* = alphabet[idx];
    }
    return buf[0..len];
}

test "zig comment linter rejects semicolons and multiline comments while ignoring string literals" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var word_buf: [24]u8 = undefined;
            const word = generateSafeWord(smith, &word_buf);
            const kind = smith.value(enum { clean, semicolon_comment, multiline_comment, semicolon_string });

            const src = switch (kind) {
                .clean => try std.fmt.allocPrintSentinel(gpa, "// {s}\nconst x = 1;\n", .{word}, 0),
                .semicolon_comment => try std.fmt.allocPrintSentinel(gpa, "// {s}; bad\nconst x = 1;\n", .{word}, 0),
                .multiline_comment => try std.fmt.allocPrintSentinel(gpa, "// {s}\n// second\nconst x = 1;\n", .{word}, 0),
                .semicolon_string => try std.fmt.allocPrintSentinel(gpa, "const s = \"// {s}; ok\";\n", .{word}, 0),
            };
            defer gpa.free(src);

            var violations: std.ArrayList(Violation) = .empty;
            defer violations.deinit(gpa);
            try checkZigComments(gpa, "src/sample.zig", src, &violations);

            switch (kind) {
                .clean, .semicolon_string => try std.testing.expectEqual(@as(usize, 0), violations.items.len),
                .semicolon_comment => {
                    try std.testing.expectEqual(@as(usize, 1), violations.items.len);
                    try std.testing.expectEqual(Rule.comment_semicolon, violations.items[0].rule);
                },
                .multiline_comment => {
                    try std.testing.expectEqual(@as(usize, 1), violations.items.len);
                    try std.testing.expectEqual(Rule.multiline_comment, violations.items[0].rule);
                },
            }
        }
    }.property, .{});
}

test "markdown linter flags prose semicolons and permits semicolons inside code" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var word_buf: [20]u8 = undefined;
            const word = generateSafeWord(smith, &word_buf);
            const mode = smith.value(enum { prose_clean, prose_semi, inline_code_semi, fenced_code_semi });

            const doc = switch (mode) {
                .prose_clean => try std.fmt.allocPrint(gpa, "# Title\n\n{s}, clean.\n", .{word}),
                .prose_semi => try std.fmt.allocPrint(gpa, "# Title\n\n{s}; invalid.\n", .{word}),
                .inline_code_semi => try std.fmt.allocPrint(gpa, "# Title\n\nUse `{s};` cleanly.\n", .{word}),
                .fenced_code_semi => try std.fmt.allocPrint(gpa, "```zig\nconst x = 1; // {s}\n```\n", .{word}),
            };
            defer gpa.free(doc);

            var violations: std.ArrayList(Violation) = .empty;
            defer violations.deinit(gpa);
            try checkMarkdownProse(gpa, "README.md", doc, &violations);

            switch (mode) {
                .prose_clean, .inline_code_semi, .fenced_code_semi => try std.testing.expectEqual(@as(usize, 0), violations.items.len),
                .prose_semi => {
                    try std.testing.expectEqual(@as(usize, 1), violations.items.len);
                    try std.testing.expectEqual(Rule.prose_semicolon, violations.items[0].rule);
                },
            }
        }
    }.property, .{});
}

test "markdown allowlist permits only root README.md and AGENTS.md" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var stem_buf: [16]u8 = undefined;
            const stem = generateSafeWord(smith, &stem_buf);
            const candidate = try std.fmt.allocPrint(gpa, "docs/{s}.md", .{stem});
            defer gpa.free(candidate);

            try std.testing.expect(isAllowedMarkdownPath("README.md"));
            try std.testing.expect(isAllowedMarkdownPath("AGENTS.md"));
            try std.testing.expect(isMarkdownPath(candidate));
            try std.testing.expect(!isAllowedMarkdownPath(candidate));
        }
    }.property, .{});
}

test "commit message linter rejects semicolons outside git comments" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var word_buf: [20]u8 = undefined;
            const word = generateSafeWord(smith, &word_buf);
            const has_semi = smith.value(bool);

            const msg = if (has_semi)
                try std.fmt.allocPrint(gpa, "feat: {s}; detail\n# comment; ignored\n", .{word})
            else
                try std.fmt.allocPrint(gpa, "feat: {s}, detail\n# comment; ignored\n", .{word});
            defer gpa.free(msg);

            var violations: std.ArrayList(Violation) = .empty;
            defer violations.deinit(gpa);
            try checkCommitMessage(gpa, "COMMIT_EDITMSG", msg, &violations);

            if (has_semi) {
                try std.testing.expectEqual(@as(usize, 1), violations.items.len);
                try std.testing.expectEqual(Rule.commit_msg_semicolon, violations.items[0].rule);
            } else {
                try std.testing.expectEqual(@as(usize, 0), violations.items.len);
            }
        }
    }.property, .{});
}

test "ast linter enforces prop.check on every test block" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var name_buf: [16]u8 = undefined;
            const name = generateSafeWord(smith, &name_buf);
            const is_prop = smith.value(bool);

            const src = if (is_prop)
                try std.fmt.allocPrintSentinel(gpa, "test \"{s}\" {{ try prop.check({{}}, f, .{{}}); }}\n", .{name}, 0)
            else
                try std.fmt.allocPrintSentinel(gpa, "test \"{s}\" {{ try std.testing.expect(true); }}\n", .{name}, 0);
            defer gpa.free(src);

            var violations: std.ArrayList(Violation) = .empty;
            defer violations.deinit(gpa);
            try checkZigPropertyTests(gpa, "src/example.zig", src, &violations);

            if (is_prop) {
                try std.testing.expectEqual(@as(usize, 0), violations.items.len);
            } else {
                try std.testing.expectEqual(@as(usize, 1), violations.items.len);
                try std.testing.expectEqual(Rule.non_property_test, violations.items[0].rule);
            }
        }
    }.property, .{});
}
