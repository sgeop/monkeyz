//! Pratt parser for Monkey language that constructs flattened AST arrays
//!
//! the input is tokenized up front into a flat table (comments dropped)
//! so parsing itself performs no lexing and lookahead is free. node children
//! are collected in a reusable `scratch` buffer and copied to `extra_data` in one
//! shot, which keeps `extra_data` contiguous per node (see `listToSpan`).

const std = @import("std");
const Ast = @import("Ast.zig");
const Lexer = @import("lexer.zig").Lexer;

const Parser = @This();

pub const Error = error{
    OutOfMemory,
    ParseError,
};

gpa: std.mem.Allocator,
source: []const u8,
tokens: Ast.TokenList,
nodes: Ast.NodeList,
extra_data: std.ArrayList(u32),
scratch: std.ArrayList(u32),
errors: std.ArrayList(Ast.Error),
cur: u32,

const Span = struct { start: u32, end: u32 };

pub fn parse(gpa: std.mem.Allocator, source: []const u8) Error!Ast {
    var p: Parser = .{
        .gpa = gpa,
        .source = source,
        .tokens = .empty,
        .nodes = .empty,
        .extra_data = .empty,
        .errors = .empty,
        .scratch = .empty,
        .cur = 0,
    };
    defer p.scratch.deinit(gpa);
    errdefer {
        p.tokens.deinit(gpa);
        p.nodes.deinit(gpa);
        p.extra_data.deinit(gpa);
        p.errors.deinit(gpa);
    }

    // tokenize the input up front
    var lexer = Lexer.init(source);
    while (true) {
        const tok = lexer.next();
        try p.tokens.append(gpa, .{
            .tag = tok.tag,
            .loc = .{ .start = @intCast(tok.loc.start), .end = @intCast(tok.loc.end) },
        });
        if (tok.tag == .eof) break;
    }

    // seed the root node at index 0, it's data is patched below.
    try p.nodes.append(gpa, .{
        .tag = .root,
        .main_token = 0,
        .data = .{ .lhs = 0, .rhs = 0 },
    });

    const stmts = try p.parseStatements(.eof);
    p.nodes.items(.data)[0] = .{ .lhs = stmts.start, .rhs = stmts.end };

    return .{
        .source = source,
        .tokens = p.tokens.toOwnedSlice(),
        .nodes = p.nodes.toOwnedSlice(),
        .extra_data = try p.extra_data.toOwnedSlice(gpa),
        .errors = try p.errors.toOwnedSlice(gpa),
    };
}

const Precedence = enum(u8) {
    lowest,
    or_,
    and_,
    equals,
    less_greater,
    sum,
    product,
    prefix,
    call,

    fn fromTag(tag: Ast.Token.Tag) Precedence {
        return switch (tag) {
            .kw_or => .or_,
            .kw_and => .and_,
            .equal, .not_equal => .equals,
            .lt, .gt, .lte, .gte => .less_greater,
            .plus, .minus => .sum,
            .asterisk, .slash => .product,
            .lparen => .call,
            else => .lowest,
        };
    }

    /// Returns true if `a` binds less tightly than `b`
    fn lowerThan(a: Precedence, b: Precedence) bool {
        const ai: u8 = @intFromEnum(a);
        const bi: u8 = @intFromEnum(b);
        return ai < bi;
    }
};

fn advance(p: *Parser) void {
    if (p.cur + 1 < p.tokens.len) p.cur += 1; // never walk past eof
}

fn curTag(p: *const Parser) Ast.Token.Tag {
    return p.tokens.items(.tag)[p.cur];
}

fn peekTag(p: *const Parser) Ast.Token.Tag {
    const i = @min(p.cur + 1, p.tokens.len - 1);
    return p.tokens.intems(.tag)[i];
}

fn curLoc(p: *Parser) Ast.Token.Loc {
    return p.tokens.items(.loc)[p.cur];
}

fn eat(p: *Parser, tag: Ast.Token.Tag) ?u32 {
    if (p.curTag() != tag) return null;
    defer p.advance();
    return p.cur;
}

fn expect(p: *Parser, tag: Ast.Token.Tag) Error!u32 {
    return p.eat(tag) orelse p.fail(.expected_token);
}

fn fail(p: *Parser, tag: Ast.Error.Tag) Error {
    return p.failAt(tag, p.cur);
}

fn failAt(p: *Parser, tag: Ast.Error.Tag, token: Ast.TokenIndex) Error {
    p.errors.append(p.gpa, .{ .tag = tag, .token = token }) catch return error.OutOfMemory;
    return error.ParseError;
}

fn addNode(p: *Parser, node: Ast.Node) error{OutOfMemory}!Ast.Node.Index {
    const index: Ast.Node.Index = @intCast(p.nodes.len);
    try p.nodes.append(p.gpa, node);
    return index;
}

fn addExtra(p: *Parser, words: []const u32) error{OutOfMemory}!Span {
    const start: u32 = @intCast(p.extra_data.items.len);
    try p.extra_data.appendSlice(p.gpa, words);
    return .{
        .start = start,
        .end = start + @as(u32, @intCast(words.len)),
    };
}

/// Copy the scratch entries appended since `scratch_top` into `extra_data`
/// as one contiguous span, then release the scratch space. This keeps each
/// node's extra data contiguous even when variadic nodes nest.
fn listToSpan(p: *Parser, scratch_top: usize) error{OutOfMemory}!Span {
    defer p.scratch.shrinkRetainingCapacity(scratch_top);
    return p.addExtra(p.scratch.items[scratch_top..]);
}

fn parseStatements(p: *Parser, end_tag: Ast.Token.Tag) Error!Span {
    const scratch_top = p.scratch.items.len;
    while (p.curTag() != end_tag and p.curTag() != .eof) {
        const stmt = try p.parseStatement();
        try p.scratch.append(p.gpa, stmt);
    }
    return p.listToSpan(scratch_top);
}

fn parseStatement(p: *Parser) Error!Ast.Node.Index {
    switch (p.curTag()) {
        .kw_let => return p.parseLet(),
        .kw_return => return p.parseReturn(),
        else => {},
    }
    const start_token = p.cur;
    const expr = try p.parseExpression(.lowest);
    const semi = p.eat(.semicolon);
    return p.addNode(.{
        .tag = .expr_stmt,
        .main_token = semi orelse start_token,
        .data = .{ .lhs = expr, .rhs = 0 },
    });
}

fn parseLet(p: *Parser) Error!Ast.Node.Index {
    const let_token = try p.expect(.kw_let);
    _ = try p.expect(.ident); // recovered via `let_token + 1`
    _ = try p.expect(.assign);
    const value = try p.parseExpression(.lowest);
    _ = p.eat(.semicolon);
    return p.addNode(.{
        .tag = .let_stmt,
        .main_token = let_token,
        .data = .{ .lhs = value, .rhs = 0 },
    });
}

fn parseReturn(p: *Parser) Error!Ast.Node.Index {
    const return_token = try p.expect(.kw_return);
    const value: ?Ast.Node.Index = switch (p.curTag()) {
        .semicolon, .rbrace, .eof => null,
        else => try p.parseExpression(.lowest),
    };
    _ = p.eat(.semicolon);
    return p.addNode(.{
        .tag = .return_stmt,
        .main_token = return_token,
        .data = .{
            .lhs = @intFromEnum(Ast.Node.OptionalIndex.fromNullable(value)),
            .rhs = 0,
        },
    });
}

fn parseBlock(p: *Parser) Error!Ast.Node.Index {
    const lbrace = try p.expect(.lbrace);
    const stmts = try p.parseStatements(.rbrace);
    _ = try p.expect(.rbrace);

    const len = stmts.end - stmts.start;
    if (len <= 2) {
        // Small block: store the statements directly in the node and
        // reclaim the extra_data space.
        const words = p.extra_data.items[stmts.start..stmts.end];
        const none: u32 = @intFromEnum(Ast.Node.OptionalIndex.none);
        const first: u32 = if (len >= 1) words[0] else none;
        const second: u32 = if (len >= 2) words[1] else none;
        p.extra_data.shrinkRetainingCapacity(stmts.start);
        return p.addNode(.{
            .tag = .block_two,
            .main_token = lbrace,
            .data = .{ .lhs = first, .rhs = second },
        });
    }
    return p.addNode(.{
        .tag = .block,
        .main_token = lbrace,
        .data = .{ .lhs = stmts.start, .rhs = stmts.end },
    });
}

fn parseExpression(p: *Parser, precedence: Precedence) Error!Ast.Node.Index {
    var left = try p.parsePrimary();
    while (precedence.lowerThan(.fromTag(p.curTag()))) {
        left = switch (p.curTag()) {
            .lparen => try p.parseCall(left),
            .plus,
            .minus,
            .asterisk,
            .slash,
            .lt,
            .gt,
            .lte,
            .gte,
            .equal,
            .not_equal,
            .kw_and,
            .kw_or,
            => try p.parseInfix(left),
            else => return left,
        };
    }
    return left;
}

fn parsePrimary(p: *Parser) Error!Ast.Node.Index {
    const token = p.cur;
    switch (p.curTag()) {
        .ident => {
            p.advance();
            return p.addNode(.{
                .tag = .ident_expr,
                .main_token = token,
                .data = .{ .lhs = 0, .rhs = 0 },
            });
        },
        .int => {
            p.advance();
            // Validate eagerly; afterwards `Ast.intValue` can assume success.
            const loc = p.tokens.items(.loc)[token];
            _ = std.fmt.parseInt(i64, p.source[loc.start..loc.end], 10) catch {
                return p.failAt(.invalid_integer, token);
            };
            return p.addNode(.{
                .tag = .int_expr,
                .main_token = token,
                .data = .{ .lhs = 0, .rhs = 0 },
            });
        },
        .kw_true, .kw_false => {
            p.advance();
            return p.addNode(.{
                .tag = .bool_expr,
                .main_token = token,
                .data = .{ .lhs = 0, .rhs = 0 },
            });
        },
        .bang, .minus => {
            p.advance();
            const operand = try p.parseExpression(.prefix);
            return p.addNode(.{
                .tag = .prefix_expr,
                .main_token = token,
                .data = .{ .lhs = operand, .rhs = 0 },
            });
        },
        .lparen => {
            p.advance(); // '('
            const expr = try p.parseExpression(.lowest);
            _ = try p.expect(.rparen);
            return expr; // grouping: no node allocated
        },
        .kw_if => return p.parseIf(),
        .kw_fn => return p.parseFn(),
        else => return p.fail(.expected_expression),
    }
}

fn parseInfix(p: *Parser, left: Ast.Node.Index) Error!Ast.Node.Index {
    const op_token = p.cur;
    const precedence = Precedence.fromTag(p.curTag());
    p.advance();
    // Same precedence on the right => left associative.
    const right = try p.parseExpression(precedence);
    return p.addNode(.{
        .tag = .infix_expr,
        .main_token = op_token,
        .data = .{ .lhs = left, .rhs = right },
    });
}

fn parseIf(p: *Parser) Error!Ast.Node.Index {
    const if_token = try p.expect(.kw_if);
    const condition = try p.parseExpression(.lowest);
    const consequence = try p.parseBlock();

    if (p.eat(.kw_else)) |_| {
        const alternative = switch (p.curTag()) {
            .kw_if => try p.parseIf(), // `else if` chains
            else => try p.parseBlock(),
        };
        // Fixed-size payload: the node stores an offset into extra_data,
        // not a range; the two words live at rhs and rhs + 1.
        const payload = try p.addExtra(&.{ consequence, alternative });
        return p.addNode(.{
            .tag = .if_else,
            .main_token = if_token,
            .data = .{ .lhs = condition, .rhs = payload.start },
        });
    }
    return p.addNode(.{
        .tag = .if_simple,
        .main_token = if_token,
        .data = .{ .lhs = condition, .rhs = consequence },
    });
}

fn parseFn(p: *Parser) Error!Ast.Node.Index {
    const fn_token = try p.expect(.kw_fn);
    _ = try p.expect(.lparen);

    // Parameter name tokens, then the body, in one extra_data span:
    //   [param0, param1, ..., body]
    const scratch_top = p.scratch.items.len;
    if (p.curTag() != .rparen) {
        while (true) {
            const param = try p.expect(.ident);
            try p.scratch.append(p.gpa, param);
            if (p.eat(.comma) == null) break;
        }
    }
    _ = try p.expect(.rparen);
    const body = try p.parseBlock();
    try p.scratch.append(p.gpa, body);
    const span = try p.listToSpan(scratch_top);

    return p.addNode(.{
        .tag = .fn_lit,
        .main_token = fn_token,
        .data = .{ .lhs = span.start, .rhs = span.end },
    });
}

fn parseCall(p: *Parser, function: Ast.Node.Index) Error!Ast.Node.Index {
    const lparen = p.cur;
    p.advance(); // '('

    // The callee, then the arguments, in one extra_data span:
    //   [function, arg0, arg1, ...]
    const scratch_top = p.scratch.items.len;
    try p.scratch.append(p.gpa, function);
    if (p.curTag() != .rparen) {
        while (true) {
            const arg = try p.parseExpression(.lowest);
            try p.scratch.append(p.gpa, arg);
            if (p.eat(.comma) == null) break;
        }
    }
    _ = try p.expect(.rparen);
    const span = try p.listToSpan(scratch_top);

    return p.addNode(.{
        .tag = .call_expr,
        .main_token = lparen,
        .data = .{ .lhs = span.start, .rhs = span.end },
    });
}

test "operator precedence" {
    var tree = try parse(std.testing.allocator, "a + b * c == d and e;");

    // Allocating writer manages its own ArrayList internally
    var writer = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer writer.deinit();

    std.debug.print("\n--- AST dump ---\n", .{});
    try tree.dump(&writer.writer);

    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(0, tree.errors.len);
    const stmt = tree.rootStmts()[0];
    const and_expr = tree.infixExpr(tree.nodeData(stmt).lhs);
    try std.testing.expectEqual(.kw_and, tree.tokenTag(and_expr.op_token));
    const eq = tree.infixExpr(and_expr.left);
    try std.testing.expectEqual(.equal, tree.tokenTag(eq.op_token));
    const add = tree.infixExpr(eq.left);
    try std.testing.expectEqual(.plus, tree.tokenTag(add.op_token));
    const mul = tree.infixExpr(add.right);
    try std.testing.expectEqual(.asterisk, tree.tokenTag(mul.op_token));
}

test "parse smoke test" {
    const source =
        \\let add = fn(x, y) { x + y };
        \\let result = add(1, 2 * 3);
        \\if (result > 5) { return result; } else { return 0; }
    ;
    var tree = try parse(std.testing.allocator, source);
    defer tree.deinit(std.testing.allocator);

    const io = std.testing.io;

    // 2. Open the stdout handle
    const stdout_file = std.Io.File.stdout();
    // Do not defer close() on standard handles unless you intend to shut them down

    // 3. Create a writer with a buffer (Zig 0.16 writers require a buffer)
    var buf: [512]u8 = undefined;
    var writer = stdout_file.writer(io, &buf);
    const my_writer = &writer.interface;

    // // 4. Extract the generic interface pointer to pass into your functions
    // const my_writer = &writer.interface;

    // // Allocating writer manages its own ArrayList internally
    // var writer = std.Io.Writer.Allocating.init(std.testing.allocator);
    // defer writer.deinit();

    std.debug.print("\n--- AST dump ---\n", .{});
    try tree.dump(my_writer);
    try writer.flush();

    try std.testing.expectEqual(0, tree.errors.len);

    const stmts = tree.rootStmts();
    try std.testing.expectEqual(3, stmts.len);

    // let add = fn(x, y) { x + y };
    try std.testing.expectEqual(.let_stmt, tree.nodeTag(stmts[0]));
    const let_add = tree.letStmt(stmts[0]);
    try std.testing.expectEqualStrings("add", tree.tokenSlice(let_add.name));
    const func = tree.fnLit(let_add.value);
    try std.testing.expectEqual(2, func.params.len);
    try std.testing.expectEqualStrings("x", tree.tokenSlice(func.params[0]));
    try std.testing.expectEqualStrings("y", tree.tokenSlice(func.params[1]));

    // let result = add(1, 2 * 3);
    const let_result = tree.letStmt(stmts[1]);
    const call = tree.callExpr(let_result.value);
    try std.testing.expectEqualStrings("add", tree.identName(call.function));
    try std.testing.expectEqual(2, call.args.len);
    try std.testing.expectEqual(1, tree.intValue(call.args[0]));
    const mul = tree.infixExpr(call.args[1]);
    try std.testing.expectEqual(.asterisk, tree.tokenTag(mul.op_token));

    // if (result > 5) ... else ...
    // const if_expr = tree.ifExpr(stmts[2]);
}
