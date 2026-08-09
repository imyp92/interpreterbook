const std = @import("std");
const ast = @import("./ast.zig");
const object = @import("./object.zig");

pub fn evalProgram(program: ast.Program, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    var result = object.NULL;
    for (program.statements) |stmt| {
        result = try evalStatement(stmt, allocator);

        if (result == .return_value) {
            const ret_val = result.return_value.value.*;
            allocator.destroy(result.return_value.value);
            return ret_val;
        }
    }
    return result;
}

pub fn evalStatement(stmt: ast.Statement, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    return switch (stmt) {
        .expression_statement => |es| try evalExpression(es.expression.*, allocator),
        .block_statement => |bs| try evalBlockStatement(bs, allocator),
        .return_statement => |rs| {
            const val = try evalExpression(rs.return_value.*, allocator);

            const val_ptr = try allocator.create(object.Object);
            val_ptr.* = val;
            return object.Object{ .return_value = object.ReturnValue{ .value = val_ptr } };
        },
        else => object.NULL,
    };
}

fn evalExpression(expr: ast.Expression, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    return switch (expr) {
        .integer_literal => |il| object.Object{ .integer = object.Integer{ .value = il.value } },
        .boolean_literal => |bl| if (bl.value) object.TRUE else object.FALSE,
        .prefix_expression => |pe| {
            const right = try evalExpression(pe.right.*, allocator);
            return try evalPrefixExpression(pe.operator, right);
        },
        .infix_expression => |ie| {
            const left = try evalExpression(ie.left.*, allocator);
            const right = try evalExpression(ie.right.*, allocator);
            return try evalInfixExpression(ie.operator, left, right);
        },
        .if_expression => |ie| evalIfExpression(ie, allocator),
        else => object.NULL,
    };
}

fn evalPrefixExpression(operator: []const u8, right: object.Object) std.mem.Allocator.Error!object.Object {
    if (std.mem.eql(u8, operator, "!")) {
        return evalBangOperatorExpression(right);
    } else if (std.mem.eql(u8, operator, "-")) {
        return try evalMinusOperatorExpression(right);
    } else {
        return object.NULL;
    }
}

fn evalInfixExpression(operator: []const u8, left: object.Object, right: object.Object) !object.Object {
    if (left == .integer and right == .integer) {
        return try evalIntegerInfixExpression(operator, left.integer, right.integer);
    } else if (left == .boolean and right == .boolean) {
        if (std.mem.eql(u8, operator, "==")) {
            return if (left.boolean.value == right.boolean.value) object.TRUE else object.FALSE;
        } else if (std.mem.eql(u8, operator, "!=")) {
            return if (left.boolean.value != right.boolean.value) object.TRUE else object.FALSE;
        }
    }
    return object.NULL;
}

fn evalIntegerInfixExpression(operator: []const u8, left: object.Integer, right: object.Integer) !object.Object {
    const left_val = left.value;
    const right_val = right.value;

    if (std.mem.eql(u8, operator, "+")) {
        return object.Object{ .integer = object.Integer{ .value = left_val + right_val } };
    } else if (std.mem.eql(u8, operator, "-")) {
        return object.Object{ .integer = object.Integer{ .value = left_val - right_val } };
    } else if (std.mem.eql(u8, operator, "*")) {
        return object.Object{ .integer = object.Integer{ .value = left_val * right_val } };
    } else if (std.mem.eql(u8, operator, "/")) {
        return object.Object{ .integer = object.Integer{ .value = @divTrunc(left_val, right_val) } };
    } else if (std.mem.eql(u8, operator, "<")) {
        return if (left_val < right_val) object.TRUE else object.FALSE;
    } else if (std.mem.eql(u8, operator, ">")) {
        return if (left_val > right_val) object.TRUE else object.FALSE;
    } else if (std.mem.eql(u8, operator, "==")) {
        return if (left_val == right_val) object.TRUE else object.FALSE;
    } else if (std.mem.eql(u8, operator, "!=")) {
        return if (left_val != right_val) object.TRUE else object.FALSE;
    } else {
        return object.NULL;
    }
}

fn evalBangOperatorExpression(right: object.Object) object.Object {
    return switch (right) {
        .boolean => |b| if (b.value) object.FALSE else object.TRUE,
        .null => object.TRUE,
        else => object.FALSE,
    };
}

fn evalMinusOperatorExpression(right: object.Object) std.mem.Allocator.Error!object.Object {
    if (right != .integer) {
        return object.NULL;
    }
    return object.Object{ .integer = .{ .value = -right.integer.value } };
}

fn evalIfExpression(ie: ast.IfExpression, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    const condition = try evalExpression(ie.condition.*, allocator);

    if (isTruthy(condition)) {
        return try evalBlockStatement(ie.consequence.*, allocator);
    } else if (ie.alternative) |alt| {
        return try evalBlockStatement(alt.*, allocator);
    } else {
        return object.NULL;
    }
}

fn isTruthy(obj: object.Object) bool {
    return switch (obj) {
        .boolean => |b| b.value,
        .null => false,
        else => true,
    };
}

fn evalBlockStatement(block: ast.BlockStatement, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    var result = object.NULL;
    for (block.statements) |stmt| {
        result = try evalStatement(stmt, allocator);

        if (result == .return_value) {
            return result;
        }
    }
    return result;
}

test "testEvalIntegerExpression" {
    const tests = [_]struct {
        input: []const u8,
        expected: i64,
    }{
        .{ .input = "5", .expected = 5 },
        .{ .input = "10", .expected = 10 },
        .{ .input = "-5", .expected = -5 },
        .{ .input = "-10", .expected = -10 },
        .{ .input = "5 + 5 + 5 + 5 - 10", .expected = 10 },
        .{ .input = "-50 + 100 + -50", .expected = 0 },
        .{ .input = "5 * 2 + 10", .expected = 20 },
        .{ .input = "5 + 2 * 10", .expected = 25 },
        .{ .input = "20 + 2 * -10", .expected = 0 },
        .{ .input = "50 / 2 * 2 + 10", .expected = 60 },
        .{ .input = "2 * (5 + 10)", .expected = 30 },
        .{ .input = "3 * 3 * 3 + 10", .expected = 37 },
        .{ .input = "3 * (3 * 3) + 10", .expected = 37 },
        .{ .input = "(5 + 10 * 2 + 15  / 3) * 2 + -10", .expected = 50 },
    };
    for (tests) |tt| {
        const evaluated = try testEval(tt.input, std.testing.allocator);
        try testIntegerObject(evaluated, tt.expected);
    }
}

test "testEvalBooleanExpression" {
    const tests = [_]struct {
        input: []const u8,
        expected: bool,
    }{
        .{ .input = "true", .expected = true },
        .{ .input = "false", .expected = false },
        .{ .input = "1 < 2", .expected = true },
        .{ .input = "1 > 2", .expected = false },
        .{ .input = "1 < 1", .expected = false },
        .{ .input = "1 > 1", .expected = false },
        .{ .input = "1 == 1", .expected = true },
        .{ .input = "1 != 1", .expected = false },
        .{ .input = "1 == 2", .expected = false },
        .{ .input = "1 != 2", .expected = true },
        .{ .input = "true == true", .expected = true },
        .{ .input = "false == false", .expected = true },
        .{ .input = "true == false", .expected = false },
        .{ .input = "true != false", .expected = true },
        .{ .input = "false != true", .expected = true },
        .{ .input = "(1 < 2) == true", .expected = true },
        .{ .input = "(1 < 2) == false", .expected = false },
        .{ .input = "(1 > 2) == true", .expected = false },
        .{ .input = "(1 > 2) == false", .expected = true },
    };

    for (tests) |tt| {
        const evaluated = try testEval(tt.input, std.testing.allocator);
        try testBooleanObject(evaluated, tt.expected);
    }
}

test "testEvalBangOperator" {
    const tests = [_]struct {
        input: []const u8,
        expected: bool,
    }{
        .{ .input = "!true", .expected = false },
        .{ .input = "!false", .expected = true },
        .{ .input = "!5", .expected = false },
        .{ .input = "!!true", .expected = true },
        .{ .input = "!!false", .expected = false },
        .{ .input = "!!5", .expected = true },
    };

    for (tests) |tt| {
        const evaluated = try testEval(tt.input, std.testing.allocator);
        try testBooleanObject(evaluated, tt.expected);
    }
}

test "testEvalMinusPrefixOperator" {
    const tests = [_]struct {
        input: []const u8,
        expected: i64,
    }{
        .{ .input = "5", .expected = 5 },
        .{ .input = "10", .expected = 10 },
        .{ .input = "-5", .expected = -5 },
        .{ .input = "-10", .expected = -10 },
    };

    for (tests) |tt| {
        const evaluated = try testEval(tt.input, std.testing.allocator);
        try testIntegerObject(evaluated, tt.expected);
    }
}

test "testEvalIfElseExpression" {
    const tests = [_]struct {
        input: []const u8,
        expected: ?i64,
    }{
        .{ .input = "if (true) { 10 }", .expected = 10 },
        .{ .input = "if (false) { 10 }", .expected = null },
        .{ .input = "if (1) { 10 }", .expected = 10 },
        .{ .input = "if (1 < 2) { 10 }", .expected = 10 },
        .{ .input = "if (1 > 2) { 10 }", .expected = null },
        .{ .input = "if (1 > 2) { 10 } else { 20 }", .expected = 20 },
        .{ .input = "if (1 < 2) { 10 } else { 20 }", .expected = 10 },
    };

    for (tests) |tt| {
        const evaluated = try testEval(tt.input, std.testing.allocator);
        if (tt.expected) |expected_val| {
            try testIntegerObject(evaluated, expected_val);
        } else {
            try testNullObject(evaluated);
        }
    }
}

test "testEvalReturnStatements" {
    const tests = [_]struct {
        input: []const u8,
        expected: i64,
    }{
        .{ .input = "return 10;", .expected = 10 },
        .{ .input = "return 10; 9;", .expected = 10 },
        .{ .input = "return 2 * 5; 9;", .expected = 10 },
        .{ .input = "9; return 2 * 5; 9;", .expected = 10 },
        .{ .input = 
        \\if (10 > 1) {
        \\  if (10 > 1 ) {
        \\    return 10;
        \\  }
        \\  return 1;
        \\}
        , .expected = 10 },
    };

    for (tests) |tt| {
        const evaluated = try testEval(tt.input, std.testing.allocator);
        try testIntegerObject(evaluated, tt.expected);
    }
}

fn testEval(input: []const u8, allocator: std.mem.Allocator) !object.Object {
    const lexer = @import("./lexer.zig");
    const parser = @import("./parser.zig");

    var l = lexer.Lexer.init(input);
    var p = parser.Parser.init(&l, allocator);
    defer p.deinit();

    const program = try p.parseProgram();
    defer program.deinit(allocator);
    try parser.checkParserErrors(&p);

    return try evalProgram(program, allocator);
}

fn testIntegerObject(obj: object.Object, expected: i64) !void {
    const int_obj = switch (obj) {
        .integer => |i| i,
        else => {
            std.debug.print("expected object to be Integer, got {any}\n", .{obj});
            return error.NotAnIntegerObject;
        },
    };
    try std.testing.expectEqual(expected, int_obj.value);
}

fn testBooleanObject(obj: object.Object, expected: bool) !void {
    const bool_obj = switch (obj) {
        .boolean => |b| b,
        else => {
            std.debug.print("expected object to be Boolean, got {any}\n", .{obj});
            return error.NotAnBooleanObject;
        },
    };
    try std.testing.expectEqual(expected, bool_obj.value);
}

fn testNullObject(obj: object.Object) !void {
    switch (obj) {
        .null => {},
        else => {
            std.debug.print("expected object to be NULL, got {any}\n", .{obj});
            return error.NotANullObject;
        },
    }
}
