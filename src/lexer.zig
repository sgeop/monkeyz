const std = @import("std");

pub const Token = struct {
    tag: Tag,
    loc: struct {
        start: usize,
        end: usize,
    },

    pub const Tag = enum {
        invalid,
        eof,
        comment,

        // identifiers + literals
        ident,
        int,

        assign,
        plus,
        minus,
        bang,
        asterisk,
        slash,

        lt,
        gt,
        gte,
        lte,

        equal,
        not_equal,

        comma,
        semicolon,

        lparen,
        rparen,
        lbrace,
        rbrace,

        // keywords
        kw_fn,
        kw_let,
        kw_true,
        kw_false,
        kw_if,
        kw_else,
        kw_return,
        kw_and,
        kw_or,

        pub fn lexeme(self: Tag) ?[]const u8 {
            return switch (self) {
                .eof,
                .invalid,
                .int,
                .ident,
                .comment,
                => null,

                .assign => "=",
                .plus => "+",
                .minus => "-",
                .bang => "!",
                .asterisk => "*",
                .slash => "/",
                .lt => "<",
                .gt => ">",
                .gte => ">=",
                .lte => "<=",
                .equal => "==",
                .not_equal => "!=",
                .comma => ",",
                .semicolon => ";",
                .lparen => "(",
                .rparen => ")",
                .lbrace => "{",
                .rbrace => "}",
                .kw_and => "and",
                .kw_or => "or",
                .kw_fn => "fn",
                .kw_let => "let",
                .kw_true => "true",
                .kw_false => "false",
                .kw_if => "if",
                .kw_else => "else",
                .kw_return => "return",
            };
        }
    };

    const keywords = std.StaticStringMap(Tag).initComptime(.{
        .{ "and", .kw_and },
        .{ "or", .kw_or },
        .{ "let", .kw_let },
        .{ "true", .kw_true },
        .{ "false", .kw_false },
        .{ "if", .kw_if },
        .{ "else", .kw_else },
        .{ "return", .kw_return },
        .{ "fn", .kw_fn },
    });

    pub fn lexeme(self: Token) ?[]const u8 {
        return self.tag.lexeme();
    }

    pub fn getKeyword(bytes: []const u8) ?Tag {
        return keywords.get(bytes);
    }
};

const State = enum {
    start,

    ident,
    number,

    bang,
    equal,
    gt,
    lt,
    slash,

    comment,
    invalid,
};

pub const Lexer = struct {
    input: []const u8,
    position: usize,

    pub fn init(input: []const u8) Lexer {
        return .{
            .input = input,
            .position = 0,
        };
    }

    pub fn dump(self: *Lexer, token: *const Token) void {
        std.debug.print("[{d}..{d}] {s}: \"{s}\"\n", .{
            token.loc.start,
            token.loc.end,
            @tagName(token.tag),
            self.input[token.loc.start..token.loc.end],
        });
    }

    pub fn bytes(self: *Lexer, token: *const Token) []const u8 {
        const start = token.loc.start;
        const end = token.loc.end;
        return self.input[start..end];
    }

    pub fn next(self: *Lexer) Token {
        // Skip whitespace at the start of each token
        while (self.position < self.input.len) {
            switch (self.input[self.position]) {
                ' ', '\n', '\t', '\r' => self.position += 1,
                else => break,
            }
        }

        var result: Token = .{
            .tag = .invalid,
            .loc = .{
                .start = self.position,
                .end = undefined,
            },
        };

        // End of input
        if (self.position >= self.input.len) {
            return .{
                .tag = .eof,
                .loc = .{
                    .start = self.position,
                    .end = self.position,
                },
            };
        }

        const ch = self.input[self.position];

        switch (ch) {
            'a'...'z', 'A'...'Z', '_' => {
                const start = self.position;
                while (self.position < self.input.len) {
                    const c = self.input[self.position];
                    if (!(c >= 'a' and c <= 'z') and
                        !(c >= 'A' and c <= 'Z') and
                        !(c >= '0' and c <= '9') and
                        c != '_')
                    {
                        break;
                    }
                    self.position += 1;
                }
                const ident = self.input[start..self.position];
                result.tag = Token.getKeyword(ident) orelse .ident;
                result.loc.start = start;
                result.loc.end = self.position;
                return result;
            },
            '0'...'9' => {
                const start = self.position;
                while (self.position < self.input.len and
                    self.input[self.position] >= '0' and
                    self.input[self.position] <= '9')
                {
                    self.position += 1;
                }
                result.tag = .int;
                result.loc.start = start;
                result.loc.end = self.position;
                return result;
            },
            '(' => {
                self.position += 1;
                result.tag = .lparen;
            },
            ')' => {
                self.position += 1;
                result.tag = .rparen;
            },
            '{' => {
                self.position += 1;
                result.tag = .lbrace;
            },
            '}' => {
                self.position += 1;
                result.tag = .rbrace;
            },
            ',' => {
                self.position += 1;
                result.tag = .comma;
            },
            ';' => {
                self.position += 1;
                result.tag = .semicolon;
            },
            '+' => {
                self.position += 1;
                result.tag = .plus;
            },
            '-' => {
                self.position += 1;
                result.tag = .minus;
            },
            '*' => {
                self.position += 1;
                result.tag = .asterisk;
            },
            '/' => {
                self.position += 1;
                if (self.position < self.input.len and self.input[self.position] == '/') {
                    // comment: consume until newline or EOF
                    while (self.position < self.input.len and self.input[self.position] != '\n') {
                        self.position += 1;
                    }
                    // skip the newline as well (or leave it to be skipped by whitespace loop)
                    if (self.position < self.input.len and self.input[self.position] == '\n') {
                        self.position += 1;
                    }
                    // Return a new token (skip comments by calling next again)
                    return self.next();
                } else {
                    result.tag = .slash;
                }
            },
            '=' => {
                self.position += 1;
                if (self.position < self.input.len and self.input[self.position] == '=') {
                    self.position += 1;
                    result.tag = .equal;
                } else {
                    result.tag = .assign;
                }
            },
            '!' => {
                self.position += 1;
                if (self.position < self.input.len and self.input[self.position] == '=') {
                    self.position += 1;
                    result.tag = .not_equal;
                } else {
                    result.tag = .bang;
                }
            },
            '>' => {
                self.position += 1;
                if (self.position < self.input.len and self.input[self.position] == '=') {
                    self.position += 1;
                    result.tag = .gte;
                } else {
                    result.tag = .gt;
                }
            },
            '<' => {
                self.position += 1;
                if (self.position < self.input.len and self.input[self.position] == '=') {
                    self.position += 1;
                    result.tag = .lte;
                } else {
                    result.tag = .lt;
                }
            },
            else => {
                // invalid character: consume it to avoid infinite loop
                self.position += 1;
                result.tag = .invalid;
            },
        }

        result.loc.end = self.position;
        return result;
    }
};

// tests
const t = std.testing;

const Expected = struct {
    tag: Token.Tag,
    value: []const u8,
};

fn compareTokens(lexer: *Lexer, expected: []const Expected) !void {
    var token: Token = undefined;
    for (expected) |exp| {
        // std.debug.print("expecting {s} \"{s}\"\nactual: ", .{ @tagName(exp.tag), exp.value });
        token = lexer.next();
        // lexer.dump(&token);
        try t.expectEqual(exp.tag, token.tag);
        try t.expectEqualStrings(exp.value, token.lexeme() orelse lexer.bytes(&token));
    }
}

test "lex simple statement" {
    const input = "let ten = 10;";
    const expected: []const Expected = &.{
        .{ .tag = .kw_let, .value = "let" },
        .{ .tag = .ident, .value = "ten" },
        .{ .tag = .assign, .value = "=" },
        .{ .tag = .int, .value = "10" },
        .{ .tag = .semicolon, .value = ";" },
    };

    var lexer = Lexer.init(input);

    try compareTokens(&lexer, expected);
}

test "lex function syntax" {
    const input =
        \\ let x = fn(a) { a + 1 };
        \\ let y = if (true) { 1 } else { 3 };
    ;
    const expected = @as([]const Expected, &.{
        .{ .tag = .kw_let, .value = "let" },
        .{ .tag = .ident, .value = "x" },
        .{ .tag = .assign, .value = "=" },
        .{ .tag = .kw_fn, .value = "fn" },
        .{ .tag = .lparen, .value = "(" },
        .{ .tag = .ident, .value = "a" },
        .{ .tag = .rparen, .value = ")" },
        .{ .tag = .lbrace, .value = "{" },
        .{ .tag = .ident, .value = "a" },
        .{ .tag = .plus, .value = "+" },
        .{ .tag = .int, .value = "1" },
        .{ .tag = .rbrace, .value = "}" },
        .{ .tag = .semicolon, .value = ";" },
        .{ .tag = .kw_let, .value = "let" },
        .{ .tag = .ident, .value = "y" },
        .{ .tag = .assign, .value = "=" },
        .{ .tag = .kw_if, .value = "if" },
        .{ .tag = .lparen, .value = "(" },
        .{ .tag = .kw_true, .value = "true" },
        .{ .tag = .rparen, .value = ")" },
        .{ .tag = .lbrace, .value = "{" },
        .{ .tag = .int, .value = "1" },
        .{ .tag = .rbrace, .value = "}" },
        .{ .tag = .kw_else, .value = "else" },
        .{ .tag = .lbrace, .value = "{" },
        .{ .tag = .int, .value = "3" },
        .{ .tag = .rbrace, .value = "}" },
        .{ .tag = .semicolon, .value = ";" },
    });

    var lexer = Lexer.init(input);
    try compareTokens(&lexer, expected);
}
