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
        return switch (self.tag) {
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
        var result: Token = .{
            .tag = undefined,
            .loc = .{
                .start = self.position,
                .end = undefined,
            },
        };

        state: switch (State.start) {
            .start => switch (self.input[self.position]) {
                0 => {
                    if (self.position == self.input.len) {
                        return .{
                            .tag = .eof,
                            .loc = .{
                                .start = self.position,
                                .end = self.position,
                            },
                        };
                    } else {
                        continue :state .invalid;
                    }
                },
                'a'...'z', 'A'...'Z' => {
                    continue :state .ident;
                },
                '0'...'9' => {
                    continue :state .number;
                },
                ' ', '\n', '\t', '\r' => {
                    self.position += 1;
                    result.loc.start = self.position;
                    continue :state .start;
                },
                '(' => {
                    result.tag = .lparen;
                    self.position += 1;
                },
                ')' => {
                    result.tag = .rparen;
                    self.position += 1;
                },
                '{' => {
                    result.tag = .lbrace;
                    self.position += 1;
                },
                '}' => {
                    result.tag = .rbrace;
                    self.position += 1;
                },
                ',' => {
                    result.tag = .comma;
                    self.position += 1;
                },
                ';' => {
                    result.tag = .semicolon;
                    self.position += 1;
                },
                '/' => {
                    result.tag = .slash;
                    self.position += 1;
                },
                '*' => {
                    result.tag = .asterisk;
                    self.position += 1;
                },
                '+' => {
                    result.tag = .plus;
                    self.position += 1;
                },
                '-' => {
                    result.tag = .minus;
                    self.position += 1;
                },
                '=' => {
                    continue :state .equal;
                },
                '!' => {
                    continue :state .bang;
                },
                '>' => {
                    continue :state .gt;
                },
                '<' => {
                    continue :state .lt;
                },
                else => continue :state .invalid,
            },
            .equal => {
                self.position += 1;
                switch (self.input[self.position]) {
                    '=' => {
                        result.tag = .equal;
                        self.position += 1;
                    },
                    else => result.tag = .assign,
                }
            },
            .bang => {
                self.position += 1;
                switch (self.input[self.position]) {
                    '=' => {
                        result.tag = .not_equal;
                        self.position += 1;
                    },
                    else => result.tag = .bang,
                }
            },
            .gt => {
                self.position += 1;
                switch (self.input[self.position]) {
                    '=' => {
                        result.tag = .gte;
                        self.position += 1;
                    },
                    else => result.tag = .gt,
                }
            },
            .lt => {
                self.position += 1;
                switch (self.input[self.position]) {
                    '=' => {
                        result.tag = .lte;
                        self.position += 1;
                    },
                    else => result.tag = .lt,
                }
            },
            .slash => {
                self.position += 1;
                switch (self.input[self.position]) {
                    '/' => {
                        result.tag = .comment;
                        continue :state .comment;
                    },
                    else => result.tag = .slash,
                }
            },
            .comment => {
                self.position += 1;
                switch (self.input[self.position]) {
                    0 => {
                        if (self.position != self.input.len) {
                            continue :state .invalid;
                        } else {
                            result.tag = .eof;
                        }
                    },
                    '\n' => {
                        self.position += 1;
                        result.loc.start = self.position;
                        continue :state .start;
                    },
                    else => continue :state .comment,
                }
            },
            .ident => {
                self.position += 1;
                switch (self.input[self.position]) {
                    'a'...'z', 'A'...'Z', '_', '0'...'9' => {
                        continue :state .ident;
                    },
                    else => {
                        const ident = self.input[result.loc.start..self.position];
                        if (Token.getKeyword(ident)) |kw_tag| {
                            result.tag = kw_tag;
                        } else {
                            result.tag = .ident;
                        }
                    },
                }
            },
            .number => {
                self.position += 1;
                switch (self.input[self.position]) {
                    '0'...'9' => continue :state .number,
                    else => result.tag = .int,
                }
            },
            .invalid => {},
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
        std.debug.print("expecting {s} \"{s}\"\nactual: ", .{ @tagName(exp.tag), exp.value });
        token = lexer.next();
        lexer.dump(&token);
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
        \\ let y = x(2);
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
    });

    var lexer = Lexer.init(input);
    try compareTokens(&lexer, expected);
}
