const std = @import("std");
const token = @import("./token.zig");

pub const Program = struct {
    statements: []const Statement,

    pub fn deinit(self: Program, allocator: std.mem.Allocator) void {
        for (self.statements) |stmt| {
            stmt.deinit(allocator);
        }
        allocator.free(self.statements);
    }

    pub fn tokenLiteral(self: Program) []const u8 {
        if (self.statements.len > 0) {
            return self.statements[0].tokenLiteral();
        } else {
            return "";
        }
    }

    pub fn format(
        self: Program,
        writer: anytype,
    ) !void {
        for (self.statements) |stmt| {
            try writer.print("{f}", .{stmt});
        }
    }
};

pub const Statement = union(enum) {
    let_statement: LetStatement,
    return_statement: ReturnStatement,
    expression_statement: ExpressionStatement,
    block_statement: BlockStatement,

    pub fn deinit(self: Statement, allocator: std.mem.Allocator) void {
        switch (self) {
            inline else => |s| s.deinit(allocator),
        }
    }

    pub fn tokenLiteral(self: *const Statement) []const u8 {
        return switch (self.*) {
            inline else => |s| s.token.literal,
        };
    }

    pub fn format(
        self: Statement,
        writer: anytype,
    ) !void {
        switch (self) {
            inline else => |s| try s.format(writer),
        }
    }
};

pub const Expression = union(enum) {
    identifier: Identifier,
    integer_literal: IntegerLiteral,
    boolean_literal: BooleanLiteral,
    string_literal: StringLiteral,
    array_literal: ArrayLiteral,
    hash_literal: HashLiteral,
    index_expression: IndexExpression,
    prefix_expression: PrefixExpression,
    infix_expression: InfixExpression,
    if_expression: IfExpression,
    function_literal: FunctionLiteral,
    call_expression: CallExpression,

    pub fn deinit(self: Expression, allocator: std.mem.Allocator) void {
        switch (self) {
            .identifier => {},
            .integer_literal => {},
            .boolean_literal => {},
            .string_literal => {},
            .array_literal => |al| al.deinit(allocator),
            .hash_literal => |hl| hl.deinit(allocator),
            .index_expression => |ie| ie.deinit(allocator),
            .prefix_expression => |pe| pe.deinit(allocator),
            .infix_expression => |ie| ie.deinit(allocator),
            .if_expression => |ie| ie.deinit(allocator),
            .function_literal => |fl| fl.deinit(allocator),
            .call_expression => |ce| ce.deinit(allocator),
        }
    }

    pub fn tokenLiteral(self: *const Expression) []const u8 {
        return switch (self) {
            inline else => |e| e.token.literal,
        };
    }
    pub fn format(
        self: Expression,
        writer: anytype,
    ) !void {
        switch (self) {
            inline else => |e| try e.format(writer),
        }
    }
};

pub const LetStatement = struct {
    token: token.Token,
    name: Identifier,
    value: *const Expression,

    pub fn deinit(self: LetStatement, allocator: std.mem.Allocator) void {
        self.value.deinit(allocator);
        allocator.destroy(self.value);
    }

    pub fn format(
        self: LetStatement,
        writer: anytype,
    ) !void {
        try writer.print("{s} {f} = ", .{ self.token.literal, self.name });
        try writer.print("{f}", .{self.value});
        try writer.writeAll(";");
    }
};

pub const ReturnStatement = struct {
    token: token.Token,
    return_value: *const Expression,

    pub fn deinit(self: ReturnStatement, allocator: std.mem.Allocator) void {
        self.return_value.deinit(allocator);
        allocator.destroy(self.return_value);
    }

    pub fn format(
        self: ReturnStatement,
        writer: anytype,
    ) !void {
        try writer.print("{s} ", .{self.token.literal});
        try writer.print("{f}", .{self.return_value});
        try writer.writeAll(";");
    }
};

pub const ExpressionStatement = struct {
    token: token.Token,
    expression: *const Expression,

    pub fn deinit(self: ExpressionStatement, allocator: std.mem.Allocator) void {
        self.expression.deinit(allocator);
        allocator.destroy(self.expression);
    }

    pub fn format(
        self: ExpressionStatement,
        writer: anytype,
    ) !void {
        try writer.print("{f}", .{self.expression});
    }
};

pub const BlockStatement = struct {
    token: token.Token,
    statements: []const Statement,

    pub fn deinit(self: BlockStatement, allocator: std.mem.Allocator) void {
        for (self.statements) |stmt| {
            stmt.deinit(allocator);
        }
        allocator.free(self.statements);
    }

    pub fn format(self: BlockStatement, writer: anytype) !void {
        for (self.statements) |stmt| {
            try writer.print("{f}", .{stmt});
        }
    }
};

pub const Identifier = struct {
    token: token.Token,
    value: []const u8,

    pub fn tokenLiteral(self: Identifier) []const u8 {
        return self.token.literal;
    }

    pub fn format(
        self: Identifier,
        writer: anytype,
    ) !void {
        try writer.writeAll(self.value);
    }
};

pub const IntegerLiteral = struct {
    token: token.Token,
    value: i64,

    pub fn tokenLiteral(self: IntegerLiteral) []const u8 {
        return self.token.literal;
    }

    pub fn format(
        self: IntegerLiteral,
        writer: anytype,
    ) !void {
        try writer.print("{d}", .{self.value});
    }
};

pub const BooleanLiteral = struct {
    token: token.Token,
    value: bool,

    pub fn deinit(self: BooleanLiteral, allocator: std.mem.Allocator) void {
        _ = self;
        _ = allocator;
    }

    pub fn tokenLiteral(self: BooleanLiteral) []const u8 {
        return self.token.literal;
    }

    pub fn format(
        self: BooleanLiteral,
        writer: anytype,
    ) !void {
        try writer.print("{}", .{self.value});
    }
};

pub const StringLiteral = struct {
    token: token.Token,
    value: []const u8,

    pub fn deinit(self: StringLiteral, allocator: std.mem.Allocator) void {
        _ = self;
        _ = allocator;
    }

    pub fn tokenLiteral(self: StringLiteral) []const u8 {
        return self.token.literal;
    }

    pub fn format(
        self: StringLiteral,
        writer: anytype,
    ) !void {
        try writer.print("{s}", .{self.value});
    }
};

pub const ArrayLiteral = struct {
    token: token.Token,
    elements: []const Expression,

    pub fn deinit(self: ArrayLiteral, allocator: std.mem.Allocator) void {
        for (self.elements) |elm| {
            elm.deinit(allocator);
        }
        allocator.free(self.elements);
    }

    pub fn tokenLiteral(self: ArrayLiteral) []const u8 {
        return self.token.literal;
    }

    pub fn format(
        self: ArrayLiteral,
        writer: anytype,
    ) !void {
        try writer.writeAll("[");
        for (self.elements, 0..) |elm, i| {
            if (i > 0) {
                try writer.writeAll(", ");
            }
            try writer.print("{f}", .{elm});
        }
        try writer.writeAll("]");
    }
};

pub const HashPair = struct {
    key: Expression,
    value: Expression,

    pub fn deinit(self: HashPair, allocator: std.mem.Allocator) void {
        self.key.deinit(allocator);
        self.value.deinit(allocator);
    }

    pub fn format(self: HashPair, writer: anytype) !void {
        try writer.print("{f}: {f}", .{ self.key, self.value });
    }
};

pub const HashLiteral = struct {
    token: token.Token,
    pairs: []const HashPair,

    pub fn deinit(self: HashLiteral, allocator: std.mem.Allocator) void {
        for (self.pairs) |pair| {
            pair.deinit(allocator);
        }
        allocator.free(self.pairs);
    }

    pub fn format(self: HashLiteral, writer: anytype) !void {
        try writer.writeAll("{");
        for (self.pairs, 0..) |pair, i| {
            if (i > 0) {
                try writer.writeAll(", ");
            }
            try writer.print("{f}", .{pair});
        }
        try writer.writeAll("}");
    }
};

pub const IndexExpression = struct {
    token: token.Token,
    left: *const Expression,
    index: *const Expression,

    pub fn deinit(self: IndexExpression, allocator: std.mem.Allocator) void {
        self.left.deinit(allocator);
        self.index.deinit(allocator);
        allocator.destroy(self.left);
        allocator.destroy(self.index);
    }

    pub fn tokenLiteral(self: IndexExpression) []const u8 {
        return self.token.literal;
    }

    pub fn format(
        self: IndexExpression,
        writer: anytype,
    ) !void {
        try writer.writeAll("(");
        try writer.print("{f}[{f}]", .{ self.left, self.index });
        try writer.writeAll(")");
    }
};

pub const PrefixExpression = struct {
    token: token.Token,
    operator: []const u8,
    right: *const Expression,

    pub fn deinit(self: PrefixExpression, allocator: std.mem.Allocator) void {
        self.right.deinit(allocator);
        allocator.destroy(self.right);
    }

    pub fn tokenLiteral(self: PrefixExpression) []const u8 {
        return self.token.literal;
    }

    pub fn format(
        self: PrefixExpression,
        writer: anytype,
    ) !void {
        try writer.writeAll("(");
        try writer.writeAll(self.operator);
        try writer.print("{f}", .{self.right});
        try writer.writeAll(")");
    }
};

pub const InfixExpression = struct {
    token: token.Token,
    left: *const Expression,
    operator: []const u8,
    right: *const Expression,

    pub fn deinit(self: InfixExpression, allocator: std.mem.Allocator) void {
        self.left.deinit(allocator);
        self.right.deinit(allocator);
        allocator.destroy(self.left);
        allocator.destroy(self.right);
    }

    pub fn tokenLiteral(self: InfixExpression) []const u8 {
        return self.token.literal;
    }

    pub fn format(
        self: InfixExpression,
        writer: anytype,
    ) !void {
        try writer.writeAll("(");
        try writer.print("{f}", .{self.left});
        try writer.print(" {s} ", .{self.operator});
        try writer.print("{f}", .{self.right});
        try writer.writeAll(")");
    }
};

pub const IfExpression = struct {
    token: token.Token,
    condition: *const Expression,
    consequence: *const BlockStatement,
    alternative: ?*const BlockStatement,

    pub fn deinit(self: IfExpression, allocator: std.mem.Allocator) void {
        self.condition.deinit(allocator);
        allocator.destroy(self.condition);

        self.consequence.deinit(allocator);
        allocator.destroy(self.consequence);

        if (self.alternative) |alt| {
            alt.deinit(allocator);
            allocator.destroy(alt);
        }
    }

    pub fn format(self: IfExpression, writer: anytype) !void {
        try writer.print("if {f} {f}", .{ self.condition, self.consequence });
        if (self.alternative) |alt| {
            try writer.print(" else {f}", .{alt});
        }
    }

    pub fn tokenLiteral(self: IfExpression) []const u8 {
        return self.token.literal;
    }
};

pub const FunctionLiteral = struct {
    token: token.Token,
    parameters: []const Identifier,
    body: *const BlockStatement,

    pub fn deinit(self: FunctionLiteral, allocator: std.mem.Allocator) void {
        allocator.free(self.parameters);

        self.body.deinit(allocator);
        allocator.destroy(self.body);
    }

    pub fn format(self: FunctionLiteral, writer: anytype) !void {
        try writer.print("{s}(", .{self.tokenLiteral()});
        for (self.parameters, 0..) |p, i| {
            if (i > 0) {
                try writer.writeAll(", ");
            }
            try writer.print("{f}", .{p});
        }
        try writer.print(") {f}", .{self.body});
    }

    pub fn tokenLiteral(self: FunctionLiteral) []const u8 {
        return self.token.literal;
    }
};

pub const CallExpression = struct {
    token: token.Token,
    function: *const Expression,
    arguments: []const Expression,

    pub fn deinit(self: CallExpression, allocator: std.mem.Allocator) void {
        self.function.deinit(allocator);
        allocator.destroy(self.function);

        for (self.arguments) |arg| {
            arg.deinit(allocator);
        }
        allocator.free(self.arguments);
    }

    pub fn tokenLiteral(self: CallExpression) []const u8 {
        return self.token.literal;
    }

    pub fn format(self: CallExpression, writer: anytype) !void {
        try writer.print("{f}(", .{self.function});
        for (self.arguments, 0..) |arg, i| {
            if (i > 0) {
                try writer.writeAll(", ");
            }
            try writer.print("{f}", .{arg});
        }
        try writer.writeAll(")");
    }
};

test "testFormat" {
    const program = Program{
        .statements = &[_]Statement{
            Statement{
                .let_statement = LetStatement{
                    .token = token.Token{ .type = .let, .literal = "let" },
                    .name = Identifier{
                        .token = token.Token{ .type = .ident, .literal = "myVar" },
                        .value = "myVar",
                    },
                    .value = &Expression{ .identifier = Identifier{
                        .token = token.Token{ .type = .ident, .literal = "anotherVar" },
                        .value = "anotherVar",
                    } },
                },
            },
        },
    };
    const result = try std.fmt.allocPrint(std.testing.allocator, "{f}", .{program});
    defer std.testing.allocator.free(result);

    try std.testing.expectEqualStrings("let myVar = anotherVar;", result);
}
