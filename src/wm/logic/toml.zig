const std = @import("std");

pub const max_source_bytes: usize = 256 * 1024;
pub const max_nesting_depth: usize = 8;
pub const max_array_items: usize = 256;
pub const max_string_len: usize = 4096;
pub const max_table_entries: usize = 512;

pub const Diagnostic = struct {
    file_path: []const u8 = "<memory>",
    line: ?u32 = null,
    col: ?u32 = null,
    message: []const u8 = "toml parse error",

    pub fn format(self: Diagnostic, writer: anytype) !void {
        try writer.print("{s}", .{self.file_path});
        if (self.line) |l| {
            try writer.print(":{d}", .{l});
            if (self.col) |c| try writer.print(":{d}", .{c});
        }
        try writer.print(": {s}", .{self.message});
    }
};

pub const ParseError = error{
    InvalidToml,
    TooLarge,
    InvalidUtf8,
    OutOfMemory,
};

pub const Value = union(enum) {
    string: []const u8,
    integer: i64,
    float: f64,
    boolean: bool,
    array: *Array,
    table: *Table,

    pub fn asString(self: Value) ?[]const u8 {
        return switch (self) {
            .string => |s| s,
            else => null,
        };
    }
    pub fn asInt(self: Value) ?i64 {
        return switch (self) {
            .integer => |i| i,
            else => null,
        };
    }
    pub fn asFloat(self: Value) ?f64 {
        return switch (self) {
            .float => |f| f,
            .integer => |i| @floatFromInt(i),
            else => null,
        };
    }
    pub fn asBool(self: Value) ?bool {
        return switch (self) {
            .boolean => |b| b,
            else => null,
        };
    }
    pub fn asArray(self: Value) ?*const Array {
        return switch (self) {
            .array => |a| a,
            else => null,
        };
    }
    pub fn asTable(self: Value) ?*Table {
        return switch (self) {
            .table => |t| t,
            else => null,
        };
    }
};

pub const Array = struct {
    items: []Value = &.{},
};

pub const Table = struct {
    entries: std.StringArrayHashMapUnmanaged(Value) = .empty,
    /// true if this table was explicitly defined as [table] / [[table]] (not just implicitly created by a dotted path).
    defined: bool = false,
    /// true if this table was created as an array-of-tables element ([[t]]).
    aot_element: bool = false,
    /// true if this table has been "closed" by appearing after its child subtables in a way that forbids extension (conservative: any explicit [t] closes t for scalar key insertion outside its section in our strict mode).
    sealed: bool = false,

    pub fn get(self: *const Table, key: []const u8) ?Value {
        return self.entries.get(key);
    }
    pub fn getString(self: *const Table, key: []const u8) ?[]const u8 {
        const v = self.get(key) orelse return null;
        return v.asString();
    }
    pub fn getInt(self: *const Table, key: []const u8) ?i64 {
        const v = self.get(key) orelse return null;
        return v.asInt();
    }
    pub fn getBool(self: *const Table, key: []const u8) ?bool {
        const v = self.get(key) orelse return null;
        return v.asBool();
    }
    pub fn getFloat(self: *const Table, key: []const u8) ?f64 {
        const v = self.get(key) orelse return null;
        return v.asFloat();
    }
    pub fn getTable(self: *const Table, key: []const u8) ?*Table {
        const v = self.get(key) orelse return null;
        return v.asTable();
    }
    pub fn getArray(self: *const Table, key: []const u8) ?*const Array {
        const v = self.get(key) orelse return null;
        return v.asArray();
    }
};

pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    root: *Table,

    pub fn deinit(self: *Document) void {
        self.arena.deinit();
    }
};

pub fn parse(allocator: std.mem.Allocator, source: []const u8, file_path: []const u8, diag: *Diagnostic) ParseError!Document {
    diag.* = .{ .file_path = file_path };
    if (source.len > max_source_bytes) {
        diag.message = "config file exceeds 256 KiB limit";
        return error.TooLarge;
    }
    if (!std.unicode.utf8ValidateSlice(source)) {
        diag.message = "config file is not valid UTF-8";
        return error.InvalidUtf8;
    }
    try precheckRawNumericTokens(source, diag);

    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();

    const root = try a.create(Table);
    root.* = .{};

    var p: Parser = .{
        .source = source,
        .file_path = file_path,
        .a = a,
        .diag = diag,
        .root = root,
        .current = root,
    };
    try p.parseDocument();

    return .{ .arena = arena, .root = root };
}

fn precheckRawNumericTokens(source: []const u8, diag: *Diagnostic) ParseError!void {
    var i: usize = 0;
    var line: u32 = 1;
    var line_start: usize = 0;
    var state: enum { normal, basic, literal, basic_ml, literal_ml } = .normal;
    var in_comment = false;
    // Track whether the next token on this line/in this context could be a value.
    // We trigger on '=' (value context) and on '[' / ',' in arrays.
    var value_context = false;
    var bracket_depth: i32 = 0;

    while (i < source.len) {
        const b = source[i];
        if (b == '\n') {
            i += 1;
            line += 1;
            line_start = i;
            in_comment = false;
            if (state == .basic or state == .literal) {
                // unterminated single-line string; let main parser report
            }
            // value_context resets on new line unless inside array
            if (bracket_depth <= 0) value_context = false;
            continue;
        }

        if (in_comment) {
            i += 1;
            continue;
        }

        switch (state) {
            .normal => {
                if (b == '#') {
                    in_comment = true;
                    i += 1;
                    continue;
                }
                if (b == '"') {
                    if (i + 2 < source.len and source[i + 1] == '"' and source[i + 2] == '"') {
                        state = .basic_ml;
                        i += 3;
                    } else {
                        state = .basic;
                        i += 1;
                    }
                    continue;
                }
                if (b == '\'') {
                    if (i + 2 < source.len and source[i + 1] == '\'' and source[i + 2] == '\'') {
                        state = .literal_ml;
                        i += 3;
                    } else {
                        state = .literal;
                        i += 1;
                    }
                    continue;
                }
                if (b == '=') {
                    value_context = true;
                    i += 1;
                    continue;
                }
                if (b == '[') {
                    bracket_depth += 1;
                    // header or array start; values possible after [
                    value_context = true;
                    i += 1;
                    continue;
                }
                if (b == ']') {
                    bracket_depth -= 1;
                    if (bracket_depth < 0) bracket_depth = 0;
                    if (bracket_depth == 0) value_context = false;
                    i += 1;
                    continue;
                }
                if (b == ',') {
                    if (bracket_depth > 0) value_context = true;
                    i += 1;
                    continue;
                }
                if (value_context and (b == '+' or b == '_' or std.ascii.isDigit(b) or (b == '-' and i + 1 < source.len and std.ascii.isDigit(source[i + 1])))) {
                    // scan a bare token
                    const tok_start = i;
                    var j = i;
                    while (j < source.len) : (j += 1) {
                        const c = source[j];
                        if (c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == ',' or c == ']' or c == '#' or c == '}') break;
                    }
                    const tok = source[tok_start..j];
                    if (looksLikeNumericToken(tok)) {
                        if (tok[0] == '+') {
                            diag.line = line;
                            diag.col = @intCast(tok_start - line_start + 1);
                            diag.message = "numeric values with leading '+' are not allowed";
                            return error.InvalidToml;
                        }
                        if (std.mem.indexOfScalar(u8, tok, '_') != null) {
                            diag.line = line;
                            diag.col = @intCast(tok_start - line_start + 1);
                            diag.message = "numeric values with '_' separators are not allowed";
                            return error.InvalidToml;
                        }
                    }
                    // consume token in normal flow
                    i = j;
                    // after a value token, reset value context unless in array
                    if (bracket_depth <= 0) value_context = false;
                    continue;
                }
                if (b == ' ' or b == '\t' or b == '\r') {
                    i += 1;
                    continue;
                }
                // any other bare identifier resets value-context detection (key names etc.)
                if (isBareKeyChar(b)) {
                    // consume bare token
                    var j = i;
                    while (j < source.len and isBareKeyChar(source[j])) : (j += 1) {}
                    i = j;
                    continue;
                }
                i += 1;
            },
            .basic => {
                if (b == '\\') {
                    i += 2; // skip escaped char (main parser validates)
                    continue;
                }
                if (b == '"') {
                    state = .normal;
                    i += 1;
                    continue;
                }
                i += 1;
            },
            .literal => {
                if (b == '\'') {
                    state = .normal;
                    i += 1;
                    continue;
                }
                i += 1;
            },
            .basic_ml => {
                if (b == '"' and i + 2 < source.len and source[i + 1] == '"' and source[i + 2] == '"') {
                    state = .normal;
                    i += 3;
                    continue;
                }
                if (b == '\\') {
                    i += 2;
                    continue;
                }
                i += 1;
            },
            .literal_ml => {
                if (b == '\'' and i + 2 < source.len and source[i + 1] == '\'' and source[i + 2] == '\'') {
                    state = .normal;
                    i += 3;
                    continue;
                }
                i += 1;
            },
        }
    }
}

fn looksLikeNumericToken(tok: []const u8) bool {
    if (tok.len == 0) return false;
    var s = tok;
    if (s[0] == '+' or s[0] == '-') s = s[1..];
    if (s.len == 0) return false;
    // inf/nan not used; treat as numeric-like only if starts with digit or has digit with ._eE
    var has_digit = false;
    for (s) |c| {
        if (std.ascii.isDigit(c)) {
            has_digit = true;
        } else if (c == '.' or c == '_' or c == 'e' or c == 'E' or c == '+' or c == '-') {
            // numeric-ish
        } else {
            return false;
        }
    }
    return has_digit;
}

fn isBareKeyChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
}

const Parser = struct {
    source: []const u8,
    file_path: []const u8,
    a: std.mem.Allocator,
    diag: *Diagnostic,
    root: *Table,
    current: *Table,
    pos: usize = 0,
    line: u32 = 1,
    col: u32 = 1,

    fn parseDocument(self: *Parser) ParseError!void {
        self.skipWhitespaceAndComments();
        while (!self.eof()) {
            if (self.peek() == '[') {
                try self.parseTableHeader();
            } else {
                try self.parseKeyValue(self.current, false);
            }
            self.skipWhitespaceAndComments();
        }
    }

    fn parseTableHeader(self: *Parser) ParseError!void {
        const start_line = self.line;
        const start_col = self.col;
        try self.expect('[');
        const is_aot = self.match('[');
        const path = try self.parseKeyPath();
        if (is_aot) try self.expect(']');
        try self.expect(']');
        self.skipSpacesTabs();
        if (!self.eof() and self.peek() != '\n' and self.peek() != '\r' and self.peek() != '#') {
            return self.failAt(start_line, start_col, "trailing characters after table header");
        }
        try self.skipCommentAndLineEnd();

        if (is_aot) {
            const parent_path = path[0 .. path.len - 1];
            const leaf = path[path.len - 1];
            const parent = try self.resolveTablePath(self.root, parent_path, true, start_line, start_col);
            try self.appendArrayOfTable(parent, leaf, start_line, start_col);
        } else {
            const tbl = try self.resolveTablePath(self.root, path, false, start_line, start_col);
            if (tbl.defined) return self.failAt(start_line, start_col, "duplicate table header");
            if (tbl.aot_element) return self.failAt(start_line, start_col, "cannot redefine array-of-tables element as table");
            tbl.defined = true;
            self.current = tbl;
        }
    }

    fn appendArrayOfTable(self: *Parser, parent: *Table, leaf: []const u8, line: u32, col: u32) ParseError!void {
        const gop = try parent.entries.getOrPut(self.a, leaf);
        if (!gop.found_existing) {
            const arr = try self.a.create(Array);
            arr.* = .{ .items = &.{} };
            gop.value_ptr.* = .{ .array = arr };
        }
        const val_ptr = parent.entries.getPtr(leaf).?;
        const arr = switch (val_ptr.*) {
            .array => |a| a,
            else => return self.failAt(line, col, "key conflicts with existing non-array value"),
        };
        for (arr.items) |it| {
            switch (it) {
                .table => |t| {
                    if (!t.aot_element) return self.failAt(line, col, "cannot append array-of-tables to static array");
                },
                else => return self.failAt(line, col, "cannot append array-of-tables to non-table array"),
            }
        }
        if (arr.items.len >= max_array_items) return self.failAt(line, col, "array exceeds max items");

        const new_tbl = try self.a.create(Table);
        new_tbl.* = .{ .defined = true, .aot_element = true };

        var list: std.ArrayList(Value) = .empty;
        try list.appendSlice(self.a, arr.items);
        try list.append(self.a, .{ .table = new_tbl });
        arr.items = try list.toOwnedSlice(self.a);
        self.current = new_tbl;
    }

    fn resolveTablePath(self: *Parser, base: *Table, path: []const []const u8, allow_aot_traverse: bool, line: u32, col: u32) ParseError!*Table {
        _ = allow_aot_traverse;
        var cur = base;
        for (path, 0..) |segment, idx| {
            if (idx >= max_nesting_depth) return self.failAt(line, col, "table nesting exceeds max depth");
            const gop = try cur.entries.getOrPut(self.a, segment);
            if (!gop.found_existing) {
                if (cur.entries.count() >= max_table_entries) return self.failAt(line, col, "table exceeds max entries");
                const t = try self.a.create(Table);
                t.* = .{};
                gop.value_ptr.* = .{ .table = t };
                cur = t;
                continue;
            }
            switch (gop.value_ptr.*) {
                .table => |t| {
                    cur = t;
                },
                .array => |arr| {
                    if (arr.items.len == 0) return self.failAt(line, col, "array-of-tables path has no elements");
                    const last = arr.items[arr.items.len - 1];
                    switch (last) {
                        .table => |t| {
                            if (!t.aot_element) return self.failAt(line, col, "cannot traverse static array in table path");
                            cur = t;
                        },
                        else => return self.failAt(line, col, "array element is not a table"),
                    }
                },
                else => return self.failAt(line, col, "table path conflicts with existing value"),
            }
        }
        return cur;
    }

    fn parseKeyPath(self: *Parser) ParseError![]const []const u8 {
        var parts: std.ArrayList([]const u8) = .empty;
        while (true) {
            const key = try self.parseKey();
            if (parts.items.len >= max_nesting_depth) return self.fail(self.line, self.col, "key path exceeds max depth");
            try parts.append(self.a, key);
            self.skipSpacesTabs();
            if (self.match('.')) {
                self.skipSpacesTabs();
                continue;
            }
            break;
        }
        return try parts.toOwnedSlice(self.a);
    }

    fn parseKey(self: *Parser) ParseError![]const u8 {
        if (self.eof()) return self.fail(self.line, self.col, "expected key");
        if (self.peek() == '"') return self.parseBasicString();
        if (self.peek() == '\'') return self.parseLiteralString();
        const start = self.pos;
        while (!self.eof() and isBareKeyChar(self.peek())) {
            self.advance();
        }
        if (self.pos == start) return self.fail(self.line, self.col, "expected key");
        return self.source[start..self.pos];
    }

    fn parseKeyValue(self: *Parser, table: *Table, inline_mode: bool) ParseError!void {
        _ = inline_mode;
        const start_line = self.line;
        const start_col = self.col;
        const path = try self.parseKeyPath();
        self.skipSpacesTabs();
        try self.expect('=');
        self.skipSpacesTabs();
        const value = try self.parseValue(0);
        self.skipSpacesTabs();
        if (!self.eof() and self.peek() != '\n' and self.peek() != '\r' and self.peek() != '#') {
            return self.failAt(start_line, start_col, "trailing characters after value");
        }
        try self.skipCommentAndLineEnd();

        try self.assignPath(table, path, value, start_line, start_col);
    }

    fn assignPath(self: *Parser, base: *Table, path: []const []const u8, value: Value, line: u32, col: u32) ParseError!void {
        if (path.len == 0) return self.failAt(line, col, "empty key path");
        var cur = base;
        for (path[0 .. path.len - 1], 0..) |segment, idx| {
            if (idx >= max_nesting_depth) return self.failAt(line, col, "key nesting exceeds max depth");
            const gop = try cur.entries.getOrPut(self.a, segment);
            if (!gop.found_existing) {
                if (cur.entries.count() >= max_table_entries) return self.failAt(line, col, "table exceeds max entries");
                const t = try self.a.create(Table);
                t.* = .{};
                gop.value_ptr.* = .{ .table = t };
                cur = t;
                continue;
            }
            switch (gop.value_ptr.*) {
                .table => |t| cur = t,
                else => return self.failAt(line, col, "dotted key conflicts with existing value"),
            }
        }
        const leaf = path[path.len - 1];
        if (cur.entries.contains(leaf)) return self.failAt(line, col, "duplicate key");
        if (cur.entries.count() >= max_table_entries) return self.failAt(line, col, "table exceeds max entries");
        try cur.entries.put(self.a, leaf, value);
    }

    fn parseValue(self: *Parser, depth: usize) ParseError!Value {
        if (depth > max_nesting_depth) return self.fail(self.line, self.col, "value nesting exceeds max depth");
        if (self.eof()) return self.fail(self.line, self.col, "expected value");
        const c = self.peek();
        if (c == '"') {
            if (self.remaining() >= 3 and self.source[self.pos + 1] == '"' and self.source[self.pos + 2] == '"') {
                return self.fail(self.line, self.col, "multiline strings are not supported");
            }
            const s = try self.parseBasicString();
            if (s.len > max_string_len) return self.fail(self.line, self.col, "string exceeds max length");
            return .{ .string = s };
        }
        if (c == '\'') {
            if (self.remaining() >= 3 and self.source[self.pos + 1] == '\'' and self.source[self.pos + 2] == '\'') {
                return self.fail(self.line, self.col, "multiline strings are not supported");
            }
            const s = try self.parseLiteralString();
            if (s.len > max_string_len) return self.fail(self.line, self.col, "string exceeds max length");
            return .{ .string = s };
        }
        if (c == '[') return self.parseArray(depth + 1);
        if (c == '{') return self.fail(self.line, self.col, "inline tables are not supported");
        if (c == 't' or c == 'f') {
            if (self.matchKeyword("true")) return .{ .boolean = true };
            if (self.matchKeyword("false")) return .{ .boolean = false };
        }
        if (c == '-' or std.ascii.isDigit(c) or c == '+') {
            return self.parseNumber();
        }
        return self.fail(self.line, self.col, "unsupported or invalid value");
    }

    fn parseArray(self: *Parser, depth: usize) ParseError!Value {
        try self.expect('[');
        var items: std.ArrayList(Value) = .empty;
        while (true) {
            self.skipWhitespaceAndComments();
            if (self.eof()) return self.fail(self.line, self.col, "unterminated array");
            if (self.peek() == ']') {
                self.advance();
                break;
            }
            if (items.items.len >= max_array_items) return self.fail(self.line, self.col, "array exceeds max items");
            const v = try self.parseValue(depth);
            try items.append(self.a, v);
            self.skipWhitespaceAndComments();
            if (self.eof()) return self.fail(self.line, self.col, "unterminated array");
            if (self.peek() == ',') {
                self.advance();
                self.skipWhitespaceAndComments();
                if (!self.eof() and self.peek() == ']') {
                    self.advance();
                    break;
                }
                continue;
            }
            if (self.peek() == ']') {
                self.advance();
                break;
            }
            return self.fail(self.line, self.col, "expected ',' or ']' in array");
        }
        const arr = try self.a.create(Array);
        arr.* = .{ .items = try items.toOwnedSlice(self.a) };
        return .{ .array = arr };
    }

    fn parseNumber(self: *Parser) ParseError!Value {
        const start = self.pos;
        const start_line = self.line;
        const start_col = self.col;
        if (self.peek() == '+') return self.fail(start_line, start_col, "numeric values with leading '+' are not allowed");
        if (self.peek() == '-') self.advance();
        if (self.eof()) return self.fail(start_line, start_col, "invalid number");
        if (!std.ascii.isDigit(self.peek())) return self.fail(start_line, start_col, "invalid number");
        // leading zero rules: "0" ok, "00"/"01" bad, "0.1" ok
        if (self.peek() == '0' and self.remaining() > 1 and std.ascii.isDigit(self.source[self.pos + 1])) {
            return self.fail(start_line, start_col, "leading zeros are not allowed");
        }
        while (!self.eof() and std.ascii.isDigit(self.peek())) self.advance();
        var is_float = false;
        // float decimal part
        if (!self.eof() and self.peek() == '.') {
            // ensure not ".."
            if (self.remaining() > 1 and self.source[self.pos + 1] == '.') {
                // not a float
            } else {
                is_float = true;
                self.advance();
                if (self.eof() or !std.ascii.isDigit(self.peek())) return self.fail(start_line, start_col, "invalid float");
                while (!self.eof() and std.ascii.isDigit(self.peek())) self.advance();
            }
        }
        // exponent
        if (!self.eof() and (self.peek() == 'e' or self.peek() == 'E')) {
            is_float = true;
            self.advance();
            if (!self.eof() and (self.peek() == '+' or self.peek() == '-')) {
                if (self.peek() == '+') return self.fail(start_line, start_col, "numeric values with leading '+' are not allowed");
                self.advance();
            }
            if (self.eof() or !std.ascii.isDigit(self.peek())) return self.fail(start_line, start_col, "invalid float exponent");
            while (!self.eof() and std.ascii.isDigit(self.peek())) self.advance();
        }
        // reject underscores (should be caught by precheck, but be strict)
        const tok = self.source[start..self.pos];
        if (std.mem.indexOfScalar(u8, tok, '_') != null) return self.fail(start_line, start_col, "numeric values with '_' separators are not allowed");
        // ensure token ended at boundary
        if (!self.eof()) {
            const c = self.peek();
            if (isBareKeyChar(c) or c == '"' or c == '\'') return self.fail(start_line, start_col, "invalid numeric token");
        }
        if (is_float) {
            const f = std.fmt.parseFloat(f64, tok) catch return self.fail(start_line, start_col, "invalid float");
            if (!std.math.isFinite(f)) return self.fail(start_line, start_col, "float must be finite");
            return .{ .float = f };
        }
        const i = std.fmt.parseInt(i64, tok, 10) catch return self.fail(start_line, start_col, "invalid integer");
        return .{ .integer = i };
    }

    fn parseBasicString(self: *Parser) ParseError![]const u8 {
        const start_line = self.line;
        const start_col = self.col;
        try self.expect('"');
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            if (self.eof()) return self.failAt(start_line, start_col, "unterminated string");
            const c = self.peek();
            if (c == '"') {
                self.advance();
                break;
            }
            if (c == '\n' or c == '\r') return self.fail(self.line, self.col, "unterminated string");
            if (c == '\\') {
                self.advance();
                if (self.eof()) return self.failAt(start_line, start_col, "unterminated string escape");
                const e = self.peek();
                self.advance();
                const decoded: u8 = switch (e) {
                    '"' => '"',
                    '\\' => '\\',
                    'n' => '\n',
                    't' => '\t',
                    'r' => '\r',
                    'b' => 0x08,
                    'f' => 0x0C,
                    else => return self.fail(self.line, self.col, "unsupported string escape"),
                };
                try out.append(self.a, decoded);
                continue;
            }
            if (c < 0x20 and c != '\t') return self.fail(self.line, self.col, "control character in string");
            // copy UTF-8 byte (validated whole-source already)
            self.advance();
            try out.append(self.a, c);
            // copy continuation bytes if any
            const seq_len = std.unicode.utf8ByteSequenceLength(c) catch return self.fail(self.line, self.col, "invalid UTF-8 in string");
            var k: usize = 1;
            while (k < seq_len) : (k += 1) {
                if (self.eof()) return self.failAt(start_line, start_col, "unterminated string");
                try out.append(self.a, self.peek());
                self.advance();
            }
        }
        const s = try out.toOwnedSlice(self.a);
        if (s.len > max_string_len) return self.failAt(start_line, start_col, "string exceeds max length");
        return s;
    }

    fn parseLiteralString(self: *Parser) ParseError![]const u8 {
        const start_line = self.line;
        const start_col = self.col;
        try self.expect('\'');
        const start = self.pos;
        while (true) {
            if (self.eof()) return self.failAt(start_line, start_col, "unterminated string");
            const c = self.peek();
            if (c == '\'') {
                const s = self.source[start..self.pos];
                self.advance();
                if (s.len > max_string_len) return self.failAt(start_line, start_col, "string exceeds max length");
                return s;
            }
            if (c == '\n' or c == '\r') return self.fail(self.line, self.col, "unterminated string");
            if (c < 0x20 and c != '\t') return self.fail(self.line, self.col, "control character in string");
            self.advance();
        }
    }

    fn skipWhitespaceAndComments(self: *Parser) void {
        while (!self.eof()) {
            const c = self.peek();
            if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
                self.advance();
                continue;
            }
            if (c == '#') {
                while (!self.eof() and self.peek() != '\n') self.advance();
                continue;
            }
            break;
        }
    }

    fn skipSpacesTabs(self: *Parser) void {
        while (!self.eof()) {
            const c = self.peek();
            if (c == ' ' or c == '\t') {
                self.advance();
            } else break;
        }
    }

    fn skipCommentAndLineEnd(self: *Parser) ParseError!void {
        self.skipSpacesTabs();
        if (self.eof()) return;
        if (self.peek() == '#') {
            while (!self.eof() and self.peek() != '\n') self.advance();
        }
        if (self.eof()) return;
        if (self.peek() == '\r') {
            self.advance();
            if (!self.eof() and self.peek() == '\n') self.advance();
            return;
        }
        if (self.peek() == '\n') {
            self.advance();
            return;
        }
        return self.fail(self.line, self.col, "expected end of line or comment");
    }

    fn eof(self: *const Parser) bool {
        return self.pos >= self.source.len;
    }

    fn peek(self: *const Parser) u8 {
        return self.source[self.pos];
    }

    fn remaining(self: *const Parser) usize {
        return self.source.len - self.pos;
    }

    fn advance(self: *Parser) void {
        if (self.eof()) return;
        if (self.source[self.pos] == '\n') {
            self.pos += 1;
            self.line += 1;
            self.col = 1;
        } else {
            self.pos += 1;
            self.col += 1;
        }
    }

    fn expect(self: *Parser, ch: u8) ParseError!void {
        if (self.eof() or self.peek() != ch) {
            return self.fail(self.line, self.col, "unexpected character");
        }
        self.advance();
    }

    fn match(self: *Parser, ch: u8) bool {
        if (!self.eof() and self.peek() == ch) {
            self.advance();
            return true;
        }
        return false;
    }

    fn matchKeyword(self: *Parser, kw: []const u8) bool {
        if (self.remaining() < kw.len) return false;
        if (!std.mem.eql(u8, self.source[self.pos .. self.pos + kw.len], kw)) return false;
        const end = self.pos + kw.len;
        if (end < self.source.len) {
            const c = self.source[end];
            if (isBareKeyChar(c) or c == '"' or c == '\'') return false;
        }
        for (kw) |_| self.advance();
        return true;
    }

    fn fail(self: *Parser, line: u32, col: u32, message: []const u8) ParseError {
        self.diag.* = .{ .file_path = self.file_path, .line = line, .col = col, .message = message };
        return error.InvalidToml;
    }

    fn failAt(self: *Parser, line: u32, col: u32, message: []const u8) ParseError {
        return self.fail(line, col, message);
    }
};

fn parseOk(source: []const u8) !Document {
    var diag: Diagnostic = .{};
    return parse(std.testing.allocator, source, "test.toml", &diag);
}

fn parseErr(source: []const u8) !Diagnostic {
    var diag: Diagnostic = .{};
    if (parse(std.testing.allocator, source, "test.toml", &diag)) |*doc| {
        var d = doc.*;
        d.deinit();
        return error.TestUnexpectedSuccess;
    } else |_| {
        return diag;
    }
}

test "parse basic scalars and tables" {
    var doc = try parseOk(
        \\[general]
        \\terminal = "alacritty"
        \\desktops = 6
        \\focus_follows_mouse = true
        \\border_width = 2
        \\
        \\[layout.dwindle]
        \\ratio = 0.55
        \\smart_split = false
    );
    defer doc.deinit();
    const general = doc.root.getTable("general").?;
    try std.testing.expectEqualStrings("alacritty", general.getString("terminal").?);
    try std.testing.expectEqual(@as(i64, 6), general.getInt("desktops").?);
    try std.testing.expectEqual(true, general.getBool("focus_follows_mouse").?);
    try std.testing.expectEqual(@as(i64, 2), general.getInt("border_width").?);
    const layout = doc.root.getTable("layout").?;
    const dw = layout.getTable("dwindle").?;
    try std.testing.expect(@abs(dw.getFloat("ratio").? - 0.55) < 0.0001);
    try std.testing.expectEqual(false, dw.getBool("smart_split").?);
}

test "parse array of tables rules" {
    var doc = try parseOk(
        \\[[rule]]
        \\class = "Firefox"
        \\desktop = 2
        \\
        \\[[rule]]
        \\class = "mpv"
        \\floating = true
    );
    defer doc.deinit();
    const rules = doc.root.getArray("rule").?;
    try std.testing.expectEqual(@as(usize, 2), rules.items.len);
    const r0 = rules.items[0].asTable().?;
    try std.testing.expectEqualStrings("Firefox", r0.getString("class").?);
    try std.testing.expectEqual(@as(i64, 2), r0.getInt("desktop").?);
    const r1 = rules.items[1].asTable().?;
    try std.testing.expectEqualStrings("mpv", r1.getString("class").?);
    try std.testing.expectEqual(true, r1.getBool("floating").?);
}

test "parse includes array and binds table" {
    var doc = try parseOk(
        \\includes = ["rules.toml", "binds.toml"]
        \\
        \\[binds]
        \\terminal = "Mod4+Return"
        \\close = "Mod4+q"
    );
    defer doc.deinit();
    const inc = doc.root.getArray("includes").?;
    try std.testing.expectEqual(@as(usize, 2), inc.items.len);
    try std.testing.expectEqualStrings("rules.toml", inc.items[0].asString().?);
    try std.testing.expectEqualStrings("binds.toml", inc.items[1].asString().?);
    const binds = doc.root.getTable("binds").?;
    try std.testing.expectEqualStrings("Mod4+Return", binds.getString("terminal").?);
}

test "parse modes table" {
    var doc = try parseOk(
        \\[modes.resize]
        \\h = "resize_left 10"
        \\Escape = "mode default"
    );
    defer doc.deinit();
    const modes = doc.root.getTable("modes").?;
    const resize = modes.getTable("resize").?;
    try std.testing.expectEqualStrings("resize_left 10", resize.getString("h").?);
    try std.testing.expectEqualStrings("mode default", resize.getString("Escape").?);
}

test "reject duplicate key" {
    const diag = try parseErr(
        \\[general]
        \\desktops = 4
        \\desktops = 5
    );
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "duplicate key") != null);
}

test "reject duplicate table header" {
    const diag = try parseErr(
        \\[general]
        \\desktops = 4
        \\
        \\[general]
        \\border_width = 1
    );
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "duplicate table header") != null);
}

test "reject trailing garbage" {
    const diag = try parseErr("desktops = 4 nope\n");
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "trailing") != null);
}

test "reject bad escape" {
    const diag = try parseErr("terminal = \"bad\\q\"\n");
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "escape") != null);
}

test "reject unterminated string" {
    const diag = try parseErr("terminal = \"oops\n");
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "unterminated") != null);
}

test "reject unterminated array" {
    const diag = try parseErr("includes = [\"a.toml\", \"b.toml\"\n");
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "unterminated array") != null or std.mem.indexOf(u8, diag.message, "expected") != null);
}

test "reject leading plus numeric token" {
    const diag = try parseErr("desktops = +1\n");
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "leading '+'") != null);
}

test "reject underscore numeric token" {
    const diag = try parseErr("border_width = 1_0\n");
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "'_'") != null);
}

test "reject inline table" {
    const diag = try parseErr("general = { desktops = 4 }\n");
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "inline tables") != null);
}

test "reject unknown key-form value" {
    const diag = try parseErr("name = bareword\n");
    try std.testing.expect(diag.message.len > 0);
}

test "reject invalid utf8" {
    const bad = [_]u8{ 'a', ' ', '=', ' ', '"', 0xff, '"', '\n' };
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.InvalidUtf8, parse(std.testing.allocator, &bad, "bad.toml", &diag));
}

test "reject too large source" {
    // Build a just-over-limit buffer filled with comments/newlines.
    const big = try std.testing.allocator.alloc(u8, max_source_bytes + 1);
    defer std.testing.allocator.free(big);
    @memset(big, ' ');
    big[big.len - 1] = '\n';
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.TooLarge, parse(std.testing.allocator, big, "big.toml", &diag));
}

test "reject too deep nesting" {
    // 9 levels deep (exceeds max_nesting_depth=8)
    const src =
        \\[a.b.c.d.e.f.g.h.i]
        \\x = 1
    ;
    const diag = try parseErr(src);
    try std.testing.expect(diag.message.len > 0);
}

test "reject too many array items" {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(std.testing.allocator);
    try buf.appendSlice(std.testing.allocator, "arr = [");
    for (0..max_array_items + 1) |i| {
        if (i > 0) try buf.appendSlice(std.testing.allocator, ",");
        try buf.appendSlice(std.testing.allocator, "1");
    }
    try buf.appendSlice(std.testing.allocator, "]\n");
    const diag = try parseErr(buf.items);
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "max items") != null);
}

test "diagnostic carries file path and line" {
    const diag = try parseErr("ok = 1\nbad =\n");
    try std.testing.expectEqualStrings("test.toml", diag.file_path);
    try std.testing.expect(diag.line != null);
}
