const std = @import("std");
const lexer = @import("lexer.zig");

pub const Ast = @This();

source: []const u8, // references externally managed source code
tokens: TokenList.Slice,
nodes: NodeList.Slice,
extra_data: []const u32,
errors: []const Error,

pub const TokenList = std.MultiArrayList(Token);
pub const NodeList = std.MultiArrayList(Node);

pub const TokenIndex = u32;

pub const Token = struct {
    tag: Tag,
    loc: Loc,

    pub const Tag = lexer.Token.Tag;

    pub const Loc = struct {
        start: u32,
        end: u32,
    };
};

pub const Node = struct {
    tag: Tag,
    main_token: TokenIndex,
    data: Data,

    pub const Index = u32;

    pub const null_index: Index = std.math.maxInt(Index);

    /// Type-safe optional node reference. `Data` words store these as raw
    /// u32 bit patterns; decode with `unwrap`.
    pub const OptionalIndex = enum(u32) {
        none = std.math.maxInt(u32),
        _,

        pub fn unwrap(oi: OptionalIndex) ?Index {
            return if (oi == .none) null else @intFromEnum(oi);
        }

        pub fn fromIndex(index: Index) OptionalIndex {
            return @enumFromInt(index);
        }

        pub fn fromNullable(maybe: ?Index) OptionalIndex {
            return if (maybe) |index| @enumFromInt(index) else .none;
        }
    };

    pub const Data = extern struct {
        lhs: u32,
        rhs: u32,
    };

    pub const Tag = enum {
        /// data: extra range of top-level statement `Node.Index`es.
        root,
        /// main_token: `let`; name ident is main_token + 1; lhs: value node.
        let_stmt,
        /// main_token: `return`; lhs: `OptionalIndex` of value.
        return_stmt,
        /// main_token: `;` if present, else first token of the expression;
        /// lhs: expression node.
        expr_stmt,
        /// A block with 0–2 statements. lhs/rhs: `OptionalIndex` of statements.
        block_two,
        /// A block with 3+ statements. data: extra range of statements.
        block,
        /// main_token: the identifier token.
        ident_expr,
        /// main_token: the integer token; value parsed lazily from source.
        int_expr,
        /// main_token: `true` or `false`.
        bool_expr,
        /// main_token: operator; lhs: operand.
        prefix_expr,
        /// main_token: operator; lhs/rhs: left and right operands.
        infix_expr,
        /// `if` without `else`. lhs: condition; rhs: consequence block.
        if_simple,
        /// `if` with `else`. lhs: condition;
        /// rhs: extra index of `[consequence, alternative]`.
        if_else,
        /// main_token: `fn`; data: extra range `[param tokens..., body]`.
        fn_lit,
        /// main_token: `(`; data: extra range `[function, args...]`.
        call_expr,
    };
};

pub const Error = struct {
    tag: Tag,
    token: TokenIndex,

    pub const Tag = enum {
        expected_token,
        expected_expression,
        invalid_integer,
    };
};

pub fn deinit(tree: *Ast, gpa: std.mem.Allocator) void {
    tree.tokens.deinit(gpa);
    tree.nodes.deinit(gpa);
    gpa.free(tree.extra_data);
    gpa.free(tree.errors);
    tree.* = undefined;
}

pub fn tokenTag(tree: *const Ast, tok: TokenIndex) Token.Tag {
    return tree.tokens.items(.tag)[tok];
}

pub fn tokenLoc(tree: *const Ast, tok: TokenIndex) Token.Loc {
    return tree.tokens.items(.loc)[tok];
}

pub fn tokenSlice(tree: *const Ast, tok: TokenIndex) []const u8 {
    const loc = tree.tokenLoc(tok);
    return tree.source[loc.start..loc.end];
}

pub fn nodeTag(tree: *const Ast, node: Node.Index) Node.Tag {
    return tree.nodes.items(.tag)[node];
}

pub fn nodeMainToken(tree: *const Ast, node: Node.Index) TokenIndex {
    return tree.nodes.items(.main_token)[node];
}

pub fn nodeData(tree: *const Ast, node: Node.Index) Node.Data {
    return tree.nodes.items(.data)[node];
}

// ----------------------------------------------------------------------------
// Span helpers
// ----------------------------------------------------------------------------
// reinterpret a slice of extra_data words as typed enum indicies - all index
// types are u32-sized so this is just a type-level cast
fn wordsAs(comptime T: type, words: []const u32) []const T {
    return @alignCast(std.mem.bytesAsSlice(T, std.mem.sliceAsBytes(words)));
}

pub fn rootStmts(tree: *const Ast) []const Node.Index {
    const data = tree.nodeData(0);
    return wordsAs(Node.Index, tree.extra_data[data.lhs..data.rhs]);
}

// ----------------------------------------------------------------------------
// Statement decoders
// ----------------------------------------------------------------------------
pub const LetStmt = struct {
    let_token: TokenIndex,
    name: TokenIndex,
    value: Node.Index,
};

pub fn letStmt(tree: *const Ast, node: Node.Index) LetStmt {
    assertTag(tree, node, .let_stmt);
    const let_token = tree.nodeMainToken(node);
    return .{
        .let_token = let_token,
        .name = let_token + 1, // guaranteed by grammar
        .value = tree.nodeData(node).lhs,
    };
}

pub fn returnValue(tree: *const Ast, node: Node.Index) ?Node.Index {
    assertTag(tree, node, .return_stmt);
    const word = Node.OptionalIndex.fromIndex(tree.nodeData(node).lhs);
    return word.unwrap();
}

pub fn blockStmts(tree: *const Ast, node: Node.Index) []const Node.Index {
    const data = tree.nodeData(node);
    switch (tree.nodeTag(node)) {
        .block_two => {
            const data_items = tree.nodes.items(.data);
            // data is an extern struct of two u32s, so lhs/rhs are adjacent
            // in memory and can be viewed as a slice
            const words: [*]const u32 = @ptrCast(&data_items[node]);
            var len: usize = 2;
            if (words[1] == Node.null_index) len = 1;
            if (words[0] == Node.null_index) len = 0;
            return wordsAs(Node.Index, words[0..len]);
        },
        .block => return wordsAs(Node.Index, tree.extra_data[data.lhs..data.rhs]),
        else => unreachable,
    }
}

pub fn identName(tree: *const Ast, node: Node.Index) []const u8 {
    assertTag(tree, node, .ident_expr);
    return tree.tokenSlice(tree.nodeMainToken(node));
}

// assumes the parser already validated the literal token
pub fn intValue(tree: *const Ast, node: Node.Index) i64 {
    assertTag(tree, node, .int_expr);
    const text = tree.tokenSlice(tree.nodeMainToken(node));
    return std.fmt.parseInt(i64, text, 10) catch unreachable;
}

pub fn boolValue(tree: *const Ast, node: Node.Index) bool {
    assertTag(tree, node, .bool_expr);
    return tree.tokenTag(tree.nodeMainToken(node)) == .kw_true;
}

pub const PrefixExpr = struct {
    op_token: TokenIndex,
    operand: Node.Index,
};

pub fn prefixExpr(tree: *const Ast, node: Node.Index) PrefixExpr {
    assertTag(tree, node, .bool_expr);
    return .{
        .op_token = tree.nodeMainToken(node),
        .operand = tree.nodeData(node).lhs,
    };
}

pub const InfixExpr = struct {
    left: Node.Index,
    op_token: TokenIndex,
    right: Node.Index,
};

pub fn infixExpr(tree: *const Ast, node: Node.Index) InfixExpr {
    assertTag(tree, node, .infix_expr);
    const data = tree.nodeData(node);
    return .{
        .left = data.lhs,
        .op_token = tree.nodeMainToken(node),
        .right = data.rhs,
    };
}

pub const IfExpr = struct {
    condition: Node.Index,
    consequence: Node.Index,
    alternative: ?Node.Index,
};

pub fn ifExpr(tree: *const Ast, node: Node.Index) IfExpr {
    const data = tree.nodeData(node);
    return switch (tree.nodeTag(node)) {
        .if_simple => .{
            .condition = data.lhs,
            .consequence = data.rhs,
            .alternative = null,
        },
        .if_else => .{
            .condition = data.lhs,
            .consequence = tree.extra_data[data.rhs],
            .alternative = tree.extra_data[data.rhs + 1],
        },
        else => unreachable,
    };
}

pub const FnLit = struct {
    fn_token: TokenIndex,
    params: []const TokenIndex,
    body: Node.Index,
};

pub fn fnLit(tree: *const Ast, node: Node.Index) FnLit {
    // assertTag(tree, node, .fn_lit);
    const data = tree.nodeData(node);
    const words = tree.extra_data[data.lhs..data.rhs];
    return .{
        .fn_token = tree.nodeMainToken(node),
        .params = wordsAs(TokenIndex, words[0 .. words.len - 1]),
        .body = words[words.len - 1],
    };
}

pub const CallExpr = struct {
    function: Node.Index,
    args: []const Node.Index,
};

pub fn callExpr(tree: *const Ast, node: Node.Index) CallExpr {
    // assertTag(tree, node, .call_expr);
    const data = tree.nodeData(node);
    const words = tree.extra_data[data.lhs..data.rhs];
    return .{
        .function = words[0],
        .args = wordsAs(Node.Index, words[1..]),
    };
}

fn assertTag(tree: *const Ast, node: Node.Index, tag: Node.Tag) void {
    std.debug.assert(tree.nodeTag(node) == tag);
}

// source text convered by a node: from it's main token to the end of
// the next token. for operators/keywords this is just the token itself.
fn nodeSlice(tree: *const Ast, node: Node.Index) []const u8 {
    const tok = tree.nodeMainToken(node);
    const tag = tree.tokenTag(tok);
    if (tag.lexeme()) |fixed| return fixed;
    return tree.tokenSlice(tok);
}

pub fn renderError(tree: *const Ast, err: Error, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    const loc = tree.tokenLoc(err.token);
    const tag = tree.tokenTag(err.token);
    const found: []const u8 = tag.lexeme() orelse tree.tokenSlice(err.token);
    switch (err.tag) {
        .expected_token => try writer.print("error: unexpected '{s}'", .{found}),
        .expected_expression => try writer.print("error: expected expression, found '{s}'", .{found}),
        .invalid_integer => try writer.print("error: invalid integer literal '{s}'", .{found}),
    }
    try writer.print(" at byte {d}\n", .{loc.start});
}

pub fn dump(tree: *const Ast, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    for (tree.rootStmts()) |stmt| try tree.dumpNode(stmt, writer, 0);
}

fn dumpNode(tree: *const Ast, node: Node.Index, writer: *std.Io.Writer, indent: usize) std.Io.Writer.Error!void {
    try writer.splatByteAll(' ', indent);
    switch (tree.nodeTag(node)) {
        .root => unreachable,
        .let_stmt => {
            const let = tree.letStmt(node);
            try writer.print("let {s} =\n", .{tree.tokenSlice(let.name)});
            try tree.dumpNode(let.value, writer, indent + 2);
        },
        .return_stmt => {
            try writer.writeAll("return\n");
            if (tree.returnValue(node)) |value| try tree.dumpNode(value, writer, indent + 2);
        },
        .expr_stmt => try tree.dumpNode(tree.nodeData(node).lhs, writer, indent),
        .block_two, .block => {
            try writer.writeAll("{\n");
            for (tree.blockStmts(node)) |stmt| try tree.dumpNode(stmt, writer, indent + 2);
            try writer.splatByteAll(' ', indent);
            try writer.writeAll("}\n");
        },
        .ident_expr => try writer.print("ident `{s}`\n", .{tree.identName(node)}),
        .int_expr => try writer.print("int {d}\n", .{tree.intValue(node)}),
        .bool_expr => try writer.print("bool {}\n", .{tree.boolValue(node)}),
        .prefix_expr => {
            const prefix = tree.prefixExpr(node);
            try writer.print("prefix {s}\n", .{tree.tokenSlice(prefix.op_token)});
            try tree.dumpNode(prefix.operand, writer, indent + 2);
        },
        .infix_expr => {
            const infix = tree.infixExpr(node);
            try writer.print("infix {s}\n", .{tree.tokenSlice(infix.op_token)});
            try tree.dumpNode(infix.left, writer, indent + 2);
            try tree.dumpNode(infix.right, writer, indent + 2);
        },
        .if_simple, .if_else => {
            const if_expr = tree.ifExpr(node);
            try writer.writeAll("if\n");
            try tree.dumpNode(if_expr.condition, writer, indent + 2);
            try tree.dumpNode(if_expr.consequence, writer, indent + 2);
            if (if_expr.alternative) |alt| {
                try writer.splatByteAll(' ', indent);
                try writer.writeAll("else\n");
                try tree.dumpNode(alt, writer, indent + 2);
            }
        },
        .fn_lit => {
            const func = tree.fnLit(node);
            try writer.writeAll("fn(");
            for (func.params, 0..) |param, i| {
                if (i > 0) try writer.writeAll(", ");
                try writer.writeAll(tree.tokenSlice(param));
            }
            try writer.writeAll(")\n");
            try tree.dumpNode(func.body, writer, indent + 2);
        },
        .call_expr => {
            const call = tree.callExpr(node);
            try writer.writeAll("call\n");
            try tree.dumpNode(call.function, writer, indent + 2);
            for (call.args) |arg| try tree.dumpNode(arg, writer, indent + 2);
        },
    }
}
