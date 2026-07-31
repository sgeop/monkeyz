const std = @import("std");
const lexer = @import("lexer.zig");
const Lexer = lexer.Lexer;
const Token = lexer.Token;

// ----------------------------------------------------------------------------
//  AST Node definitions
// ----------------------------------------------------------------------------
pub const Operator = enum {
    plus,
    minus,
    bang,
    asterisk,
    slash,
    lt,
    gt,
    lte,
    gte,
    equal,
    not_equal,

    pub fn lexeme(self: Operator) []const u8 {
        return switch (self) {
            .plus => "+",
            .minus => "-",
            .bang => "!",
            .asterisk => "*",
            .slash => "/",
            .lt => "<",
            .gt => ">",
            .lte => "<=",
            .gte => ">=",
            .equal => "==",
            .not_equal => "!=",
        };
    }
};

fn operatorFromTag(tag: Token.Tag) !Operator {
    return switch (tag) {
        .plus => .plus,
        .minus => .minus,
        .bang => .bang,
        .asterisk => .asterisk,
        .slash => .slash,
        .lt => .lt,
        .gt => .gt,
        .lte => .lte,
        .gte => .gte,
        .equal => .equal,
        .not_equal => .not_equal,
        else => return error.InvalidOperator,
    };
}

pub const Loc = struct {
    start: u32,
    end: u32,
};

pub const Node = struct {
    loc: Loc,
    kind: Kind,

    pub const Index = u32;
    pub const NULL = std.math.maxInt(Index);

    pub const IndexOpt = enum(u32) {
        none = std.math.maxInt(u32),
        _,

        pub fn unwrap(index_opt: IndexOpt) ?Index {
            return if (index_opt == .none) null else @intFromEnum(index_opt);
        }

        pub fn fromIndex(index: Index) IndexOpt {
            return @enumFromInt(index);
        }

        pub fn fromOptional(optional: ?Index) IndexOpt {
            return if (optional) |index| @enumFromInt(index) else .none;
        }
    };

    pub const Kind = union(enum) {
        // stmts
        program: struct { stmts_start: u32, stmts_len: u32 },
        let_stmt: struct { name: Index, value: Index },
        return_stmt: struct { value: Index },
        expr_stmt: struct { expr: Index },
        block_stmt: struct { stmts_start: u32, stmts_len: u32 },

        // exprs
        ident: struct { id: u32 }, // interned identifier id
        int_lit: struct { value: i64 },
        bool_lit: bool,
        prefix_expr: struct {
            operator: Token.Tag,
            right: Index,
        },
        infix_expr: struct {
            left: Index,
            operator: Token.Tag,
            right: Index,
        },
        if_expr: struct {
            condition: Index,
            consequence: Index,
            alternative: Index, // NULL if no else branch
        },
        fn_lit: struct {
            params_start: u32,
            params_len: u32,
            body: Index,
        },
        call_expr: struct {
            function: Index,
            args_start: u32,
            args_len: u32,
        },
    };
};

// ----------------------------------------------------------------------------
//  String interner
// ----------------------------------------------------------------------------
pub const Interner = struct {
    map: std.StringHashMapUnmanaged(u32) = .empty,
    strings: std.ArrayListUnmanaged([]const u8) = .empty,

    pub fn deinit(self: *Interner, alloc: std.mem.Allocator) void {
        for (self.strings.items) |s| alloc.free(s);
        self.strings.deinit(alloc);
        self.map.deinit(alloc);
    }

    pub fn intern(self: *Interner, alloc: std.mem.Allocator, s: []const u8) !u32 {
        const gop = try self.map.getOrPut(alloc, s);
        if (gop.found_existing) return gop.value_ptr.*;

        const copy = try alloc.dupe(u8, s);
        const id: u32 = @intCast(self.strings.items.len);
        try self.strings.append(alloc, copy);
        gop.key_ptr.* = copy;
        gop.value_ptr.* = id;
        return id;
    }

    pub fn get(self: *const Interner, id: u32) []const u8 {
        return self.strings.items[id];
    }
};

// ----------------------------------------------------------------------------
//  AST data structure
// ----------------------------------------------------------------------------
pub const Ast = struct {
    nodes: std.ArrayListUnmanaged(Node) = .empty,
    children: std.ArrayListUnmanaged(Node.Index) = .empty, // holds all child sequences
    interner: Interner = .{},

    pub fn deinit(self: *Ast, alloc: std.mem.Allocator) void {
        self.nodes.deinit(alloc);
        self.children.deinit(alloc);
        self.interner.deinit(alloc);
    }

    pub fn pushNode(self: *Ast, alloc: std.mem.Allocator, node: Node) !Node.Index {
        const idx: Node.Index = @intCast(self.nodes.items.len);
        try self.nodes.append(alloc, node);
        return idx;
    }

    pub fn get(self: *const Ast, idx: Node.Index) *const Node {
        return &self.nodes.items[idx];
    }

    pub fn getMut(self: *Ast, idx: Node.Index) *Node {
        return &self.nodes.items[idx];
    }

    pub fn addChild(self: *Ast, alloc: std.mem.Allocator, child: Node.Index) !void {
        try self.children.append(alloc, child);
    }

    /// Retrieve the slice of children for a node that uses start+len.
    pub fn childrenSlice(self: *const Ast, start: u32, len: u32) []const Node.Index {
        return self.children.items[start..][0..len];
    }

    /// Pretty‑print a node tree.
    pub fn formatNode(self: *const Ast, idx: Node.Index, writer: anytype) !void {
        const node = self.get(idx);
        switch (node.kind) {
            .program => |prog| {
                std.debug.print("Program has {} statements\n", .{prog.stmts_len});
                const stmts = self.childrenSlice(prog.stmts_start, prog.stmts_len);
                for (stmts) |stmt_idx| {
                    std.debug.print("Formatting statement {d}\n", .{stmt_idx});
                    try self.formatNode(stmt_idx, writer);
                }
            },
            .expr_stmt => |es| {
                try self.formatNode(es.expr, writer);
            },
            .let_stmt => |ls| {
                try writer.writeAll("let ");
                try self.formatNode(ls.name, writer);
                try writer.writeAll(" = ");
                try self.formatNode(ls.value, writer);
                try writer.writeAll(";");
            },
            .return_stmt => |rs| {
                try writer.writeAll("return");
                if (rs.value != Node.NULL) {
                    try writer.writeAll(" ");
                    try self.formatNode(rs.value, writer);
                }
                try writer.writeAll(";");
            },
            .block_stmt => |bs| {
                try writer.writeAll("{ ");
                const stmts = self.childrenSlice(bs.stmts_start, bs.stmts_len);
                for (stmts) |stmt_idx| {
                    try self.formatNode(stmt_idx, writer);
                    try writer.writeAll("; ");
                }
                try writer.writeAll("}");
            },
            .ident => |id| try writer.writeAll(self.interner.get(id.id)),
            .int_lit => |il| try writer.print("{}", .{il.value}),
            .bool_lit => |b| try writer.writeAll(if (b) "true" else "false"),
            .prefix_expr => |pe| {
                try writer.writeAll("(");
                const op = pe.operator.lexeme() orelse return error.InvalidOperator;
                try writer.writeAll(op);
                try self.formatNode(pe.right, writer);
                try writer.writeAll(")");
            },
            .infix_expr => |ie| {
                try writer.writeAll("(");
                try self.formatNode(ie.left, writer);
                try writer.writeAll(" ");
                const op = ie.operator.lexeme() orelse return error.InvalidOperator;
                try writer.writeAll(op);
                try writer.writeAll(" ");
                try self.formatNode(ie.right, writer);
                try writer.writeAll(")");
            },
            .if_expr => |ife| {
                try writer.writeAll("if ");
                try self.formatNode(ife.condition, writer);
                try writer.writeAll(" ");
                try self.formatNode(ife.consequence, writer);
                if (ife.alternative != Node.NULL) {
                    try writer.writeAll(" else ");
                    try self.formatNode(ife.alternative, writer);
                }
            },
            .fn_lit => |fl| {
                try writer.writeAll("fn(");
                const params = self.childrenSlice(fl.params_start, fl.params_len);
                for (params, 0..) |param_idx, i| {
                    if (i > 0) try writer.writeAll(", ");
                    try self.formatNode(param_idx, writer);
                }
                try writer.writeAll(") ");
                try self.formatNode(fl.body, writer);
            },
            .call_expr => |ce| {
                try self.formatNode(ce.function, writer);
                try writer.writeAll("(");
                const args = self.childrenSlice(ce.args_start, ce.args_len);
                for (args, 0..) |arg_idx, i| {
                    if (i > 0) try writer.writeAll(", ");
                    try self.formatNode(arg_idx, writer);
                }
                try writer.writeAll(")");
            },
        }
    }

    fn printIndent(spaces: usize) void {
        var i: usize = spaces;
        while (i > 0) {
            i -= 1;
            std.debug.print(" ", .{});
        }
    }

    fn dumpAst(ast: *const Ast, idx: Node.Index, indent: usize) void {
        const node = ast.get(idx);
        printIndent(indent);
        std.debug.print("node[{d}] {s}\n", .{ idx, @tagName(node.kind) });
        switch (node.kind) {
            .program => |p| {
                const stmts = ast.childrenSlice(p.stmts_start, p.stmts_len);
                for (stmts) |s| dumpAst(ast, s, indent + 2);
            },
            .expr_stmt => |es| dumpAst(ast, es.expr, indent + 2),
            .if_expr => |ife| {
                dumpAst(ast, ife.condition, indent + 2);
                dumpAst(ast, ife.consequence, indent + 2);
                if (ife.alternative != Node.NULL) dumpAst(ast, ife.alternative, indent + 2);
            },
            .block_stmt => |bs| {
                const stmts = ast.childrenSlice(bs.stmts_start, bs.stmts_len);
                for (stmts) |s| dumpAst(ast, s, indent + 2);
            },
            .infix_expr => |ie| {
                dumpAst(ast, ie.left, indent + 2);
                dumpAst(ast, ie.right, indent + 2);
            },
            .ident => |id| {
                printIndent(indent);
                std.debug.print("  ident: {s}\n", .{ast.interner.get(id.id)});
            },
            else => {},
        }
    }
};

// ----------------------------------------------------------------------------
// Parser
// ----------------------------------------------------------------------------

pub const ParseError = struct {
    msg: []const u8,
    loc: Loc,
};

const Precedence = enum(u8) {
    lowest = 0,
    equals = 1,
    lessgreater = 2,
    sum = 3,
    product = 4,
    prefix = 5,
    call = 6,

    const Self = @This();

    pub fn lessThan(self: Self, other: Precedence) bool {
        return @intFromEnum(self) < @intFromEnum(other);
    }
};

fn tokenPrecedence(tag: Token.Tag) Precedence {
    return switch (tag) {
        .equal, .not_equal => .equals,
        .lt, .gt, .lte, .gte => .lessgreater,
        .plus, .minus => .sum,
        .asterisk, .slash => .product,
        .lparen => .call,
        else => .lowest,
    };
}

pub const Parser = struct {
    allocator: std.mem.Allocator,
    lexer: Lexer,
    ast: Ast,
    curr: Token,
    peek: Token,
    errors: std.ArrayList(ParseError),

    pub fn init(allocator: std.mem.Allocator, input: []const u8) !Parser {
        var p = Parser{
            .allocator = allocator,
            .lexer = Lexer.init(input),
            .ast = Ast{},
            .curr = undefined,
            .peek = undefined,
            .errors = std.ArrayList(ParseError).empty,
        };
        // Read the first token directly
        p.curr = p.lexer.next();
        p.peek = p.lexer.next();
        return p;
    }

    pub fn deinit(self: *Parser) void {
        for (self.errors.items) |err| {
            self.allocator.free(err.msg);
        }
        self.errors.deinit(self.allocator);
        self.ast.deinit(self.allocator);
    }

    fn nextToken(self: *Parser) void {
        self.curr = self.peek;
        self.peek = self.lexer.next();
    }

    fn addError(self: *Parser, msg: []const u8, loc: Loc) !void {
        const dup = try self.allocator.dupe(u8, msg);
        try self.errors.append(self.allocator, .{ .msg = dup, .loc = loc });
    }

    fn skipToNextStatement(self: *Parser) void {
        while (self.curr.tag != .semicolon and
            self.curr.tag != .rbrace and
            self.curr.tag != .eof) self.nextToken();

        if (self.curr.tag == .semicolon) self.nextToken();
    }

    pub fn parseProgram(self: *Parser) Node.Index {
        const stmts_start: u32 = @intCast(self.ast.children.items.len);
        while (self.curr.tag != .eof) {
            std.debug.print("parseProgram: curr tag={s}, lexeme='{s}'\n", .{
                @tagName(self.curr.tag),
                self.lexer.bytes(&self.curr),
            });
            const stmt = self.parseStatement();
            if (stmt != Node.NULL) {
                std.debug.print("Added statement index {d}\n", .{stmt});
                // try self.ast.addChild(self.allocator, stmt);
                self.ast.addChild(self.allocator, stmt) catch {};
            }
            // Eat optional semicolons
            if (self.curr.tag == .semicolon) self.nextToken();
        }
        const stmts_len: u32 = @intCast(self.ast.children.items.len - stmts_start);
        const node = Node{
            .loc = .{ .start = 0, .end = 0 },
            .kind = .{ .program = .{ .stmts_start = stmts_start, .stmts_len = stmts_len } },
        };
        return self.ast.pushNode(self.allocator, node) catch Node.NULL;
    }

    fn parseStatement(self: *Parser) Node.Index {
        std.debug.print("parseStatement: curr tag={s}, lexeme='{s}'\n", .{
            @tagName(self.curr.tag),
            self.lexer.bytes(&self.curr),
        });
        return self.parseStatementInner() catch |err| {
            const msg = switch (err) {
                error.ExpectedAssign => "expected '=' after identifier",
                error.ExpectedRParen => "expected ')'",
                error.ExpectedLBrace => "expected '{'",
                error.ExpectedRBrace => "expected '}'",
                error.UnexpectedToken => "unexpected token",
                else => @errorName(err),
            };
            const loc: Loc = .{
                .start = @intCast(self.curr.loc.start),
                .end = @intCast(self.curr.loc.end),
            };
            self.addError(msg, loc) catch {};
            self.skipToNextStatement();
            return Node.NULL;
        };
    }

    fn parseStatementInner(self: *Parser) !Node.Index {
        return switch (self.curr.tag) {
            .kw_let => self.parseLetStatement(),
            .kw_return => self.parseReturnStatement(),
            else => self.parseExpressionStatement(),
        };
    }

    fn parseLetStatement(self: *Parser) !Node.Index {
        var loc: Loc = .{
            .start = @intCast(self.curr.loc.start),
            .end = undefined,
        };
        self.nextToken(); // eat 'let' token

        const name_idx = try self.parseIdentifier();

        if (self.curr.tag != .assign) return error.ExpectedAssign;
        self.nextToken(); // eat '=' token

        const value_idx = try self.parseExpression(.lowest);

        if (value_idx != Node.NULL) {
            loc.end = self.ast.get(value_idx).loc.end;
        } else {
            loc.end = loc.start;
        }

        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .let_stmt = .{ .name = name_idx, .value = value_idx } },
        });
    }

    fn parseReturnStatement(self: *Parser) !Node.Index {
        var loc: Loc = .{
            .start = @intCast(self.curr.loc.start),
            .end = undefined,
        };
        self.nextToken();
        var value_idx: Node.Index = Node.NULL;
        if (self.curr.tag != .semicolon and self.curr.tag != .rbrace) {
            value_idx = try self.parseExpression(.lowest);
        }
        if (value_idx != Node.NULL) {
            loc.end = self.ast.get(value_idx).loc.end;
        } else {
            loc.end = loc.start;
        }

        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .return_stmt = .{ .value = value_idx } },
        });
    }

    fn parseExpressionStatement(self: *Parser) !Node.Index {
        var loc: Loc = .{
            .start = @intCast(self.curr.loc.start),
            .end = undefined,
        };
        const expr = try self.parseExpression(.lowest);

        loc.end = self.ast.get(expr).loc.end;

        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .expr_stmt = .{ .expr = expr } },
        });
    }

    // --- pratt parser core ---
    fn parseExpression(self: *Parser, precedence: Precedence) anyerror!Node.Index {
        var left = try self.parsePrefix(self.curr.tag);
        // while (@intFromEnum(precedence) < @intFromEnum(tokenPrecedence(self.curr.tag))) {
        while (precedence.lessThan(tokenPrecedence(self.curr.tag))) {
            left = try self.parseInfix(self.curr.tag, left);
        }
        return left;
    }

    fn parsePrefix(self: *Parser, tag: Token.Tag) !Node.Index {
        switch (tag) {
            .ident => return self.parseIdentifier(),
            .int => return self.parseIntegerLiteral(),
            .kw_true,
            .kw_false,
            => return self.parseBoolLiteral(),
            .bang, .minus => return self.parsePrefixExpression(),
            .lparen => return self.parseGroupedExpression(),
            .kw_if => return self.parseIfExpression(),
            .kw_fn => return self.parseFunctionLiteral(),
            else => return error.UnexpectedToken,
        }
    }

    fn parseIdentifier(self: *Parser) !Node.Index {
        const name = self.lexer.bytes(&self.curr);
        const id = try self.ast.interner.intern(self.allocator, name);
        const loc: Loc = .{
            .start = @intCast(self.curr.loc.start),
            .end = @intCast(self.curr.loc.end),
        };
        self.nextToken();
        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .ident = .{ .id = id } },
        });
    }

    fn parseIntegerLiteral(self: *Parser) !Node.Index {
        const int_str = self.lexer.bytes(&self.curr);
        const value = std.fmt.parseInt(i64, int_str, 10) catch return error.InvalidInteger;
        const loc: Loc = .{
            .start = @intCast(self.curr.loc.start),
            .end = @intCast(self.curr.loc.end),
        };
        self.nextToken();
        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .int_lit = .{ .value = value } },
        });
    }

    fn parseBoolLiteral(self: *Parser) !Node.Index {
        const value = self.curr.tag == .kw_true;
        const loc: Loc = .{
            .start = @intCast(self.curr.loc.start),
            .end = @intCast(self.curr.loc.end),
        };
        self.nextToken();
        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .bool_lit = value },
        });
    }

    fn parsePrefixExpression(self: *Parser) !Node.Index {
        // const operator = try operatorFromTag(self.curr.tag);
        const operator = self.curr.tag;
        const start = self.curr.loc.start;
        self.nextToken();
        const right = try self.parseExpression(.prefix);
        const end = self.ast.get(right).loc.end;
        return self.ast.pushNode(self.allocator, .{
            .loc = .{ .start = @intCast(start), .end = end },
            .kind = .{ .prefix_expr = .{ .operator = operator, .right = right } },
        });
    }

    fn parseGroupedExpression(self: *Parser) !Node.Index {
        self.nextToken(); // eat '('
        const expr = try self.parseExpression(.lowest);
        if (self.curr.tag != .rparen) return error.ExpectingRParen;
        self.nextToken();
        return expr;
    }

    fn parseInfix(self: *Parser, tag: Token.Tag, left: Node.Index) !Node.Index {
        switch (tag) {
            .plus, .minus, .asterisk, .slash, .lt, .gt, .lte, .gte, .equal, .not_equal => {
                const prec = tokenPrecedence(tag); // also from tag
                self.nextToken(); // consume operator
                const right = try self.parseExpression(prec);
                const loc: Loc = .{
                    .start = self.ast.get(left).loc.start,
                    .end = self.ast.get(right).loc.end,
                };
                return self.ast.pushNode(self.allocator, .{
                    .loc = loc,
                    .kind = .{ .infix_expr = .{
                        .left = left,
                        .operator = tag,
                        .right = right,
                    } },
                });
            },
            .lparen => return self.parseCallExpression(left),
            else => return error.UnexpectedToken,
        }
    }

    fn parseCallExpression(self: *Parser, function: Node.Index) !Node.Index {
        self.nextToken(); // eat '('
        const args_start: u32 = @intCast(self.ast.children.items.len);
        if (self.curr.tag != .rparen) {
            while (true) {
                const arg = try self.parseExpression(.lowest);
                try self.ast.addChild(self.allocator, arg);
                if (self.curr.tag != .comma) break;
                self.nextToken();
            }
        }
        if (self.curr.tag != .rparen) return error.ExpectedRParen;
        const end = self.curr.loc.end;
        self.nextToken();
        const loc: Loc = .{
            .start = self.ast.get(function).loc.start,
            .end = @intCast(end),
        };
        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .call_expr = .{
                .function = function,
                .args_start = args_start,
                .args_len = @intCast(self.ast.children.items.len - args_start),
            } },
        });
    }

    fn parseIfExpression(self: *Parser) !Node.Index {
        const start = self.curr.loc.start;
        self.nextToken(); // eat 'if'
        if (self.curr.tag != .lparen) return error.ExpectedLParen;
        self.nextToken(); // eat '('
        const condition = try self.parseExpression(.lowest);
        if (self.curr.tag != .rparen) return error.ExpectedRParen;
        self.nextToken(); // eat ')'
        const consequence = try self.parseBlockStatement();
        var alternative: Node.Index = Node.NULL;
        var end = self.ast.get(consequence).loc.end;
        if (self.curr.tag == .kw_else) {
            self.nextToken();
            alternative = try self.parseBlockStatement();
            end = self.ast.get(alternative).loc.end;
        }
        const loc: Loc = .{ .start = @intCast(start), .end = end };
        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .if_expr = .{
                .condition = condition,
                .consequence = consequence,
                .alternative = alternative,
            } },
        });
    }

    fn parseFunctionLiteral(self: *Parser) !Node.Index {
        const start = self.curr.loc.start;
        self.nextToken(); // eat 'fn'
        if (self.curr.tag != .lparen) return error.ExpectedLParen;
        self.nextToken();
        const params_start: u32 = @intCast(self.ast.children.items.len);
        if (self.curr.tag != .rparen) {
            while (true) {
                const param = try self.parseIdentifier();
                try self.ast.addChild(self.allocator, param);
                if (self.curr.tag != .comma) break;
                self.nextToken();
            }
        }
        if (self.curr.tag != .rparen) return error.ExpectedRParen;
        self.nextToken();
        const body = try self.parseBlockStatement();
        const loc: Loc = .{
            .start = @intCast(start),
            .end = self.ast.get(body).loc.end,
        };
        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .fn_lit = .{
                .params_start = params_start,
                .params_len = @intCast(self.ast.children.items.len - params_start),
                .body = body,
            } },
        });
    }

    fn parseBlockStatement(self: *Parser) !Node.Index {
        const start = self.curr.loc.start;
        if (self.curr.tag != .lbrace) return error.ExpectedLBrace;
        self.nextToken();
        const stmts_start: u32 = @intCast(self.ast.children.items.len);
        while (self.curr.tag != .rbrace and self.curr.tag != .eof) {
            const stmt = try self.parseStatementInner();
            try self.ast.addChild(self.allocator, stmt);
            if (self.curr.tag == .semicolon) self.nextToken();
        }
        if (self.curr.tag != .rbrace) return error.ExpectedRBrace;
        const end = self.curr.loc.end;
        self.nextToken();
        const loc: Loc = .{
            .start = @intCast(start),
            .end = @intCast(end),
        };
        return self.ast.pushNode(self.allocator, .{
            .loc = loc,
            .kind = .{ .block_stmt = .{
                .stmts_start = stmts_start,
                .stmts_len = @intCast(self.ast.children.items.len - stmts_start),
            } },
        });
    }
};

// ----------------------------------------------------------------------------
// Testing
// ----------------------------------------------------------------------------
// fn expectParsedOutput(source: []const u8, expected: []const u8) !void {
//     var parser = try Parser.init(std.testing.allocator, source);
//     defer parser.deinit();
//
//     const prog_idx = parser.parseProgram();
//
//     // Allocating writer manages its own ArrayList internally
//     var writer = std.Io.Writer.Allocating.init(std.testing.allocator);
//     defer writer.deinit();
//
//     std.debug.print("\n--- AST dump ---\n", .{});
//     parser.ast.dumpAst(prog_idx, 0);
//
//     try parser.ast.formatNode(prog_idx, &writer.writer); // pass the writer
//     try std.testing.expectEqualStrings(expected, writer.written());
// }
//
// test "parse expressions" {
//     try expectParsedOutput("-a * b", "((-a) * b)");
//     try expectParsedOutput("!-a", "(!(-a))");
//     try expectParsedOutput("a + b + c", "((a + b) + c)");
//     try expectParsedOutput("a + b - c", "((a + b) - c)");
//     try expectParsedOutput("a + b * c", "(a + (b * c))");
//     try expectParsedOutput("a * b * c", "((a * b) * c)");
//     try expectParsedOutput("a + b / c", "(a + (b / c))");
//     try expectParsedOutput("3 + 4; -5 * 5", "(3 + 4)((-5) * 5)");
//     try expectParsedOutput("5 > 4 == 3 < 4", "((5 > 4) == (3 < 4))");
//     try expectParsedOutput("true == false", "(true == false)");
//     try expectParsedOutput("fn (x, y) { if (x < y) { x } else { y } }", "if (x < y) { x; }");
//     try expectParsedOutput("fn(x, y) { x + y; }", "fn(x, y) { (x + y); }");
// }
