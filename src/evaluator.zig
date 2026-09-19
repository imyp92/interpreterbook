const std = @import("std");
const ast = @import("./ast.zig");
const object = @import("./object.zig");
const builtins = @import("./builtins.zig");

pub fn evalProgram(program: ast.Program, env: *object.Environment, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    var result = object.NULL;
    for (program.statements) |stmt| {
        result = try evalStatement(stmt, env, allocator);

        if (result == .return_value) {
            const ret_val = result.return_value.value.*;
            allocator.destroy(result.return_value.value);
            return ret_val;
        } else if (result == .error_object) {
            return result;
        }
    }
    return result;
}

pub fn evalStatement(stmt: ast.Statement, env: *object.Environment, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    return switch (stmt) {
        .expression_statement => |es| try evalExpression(es.expression.*, env, allocator),
        .block_statement => |bs| try evalBlockStatement(bs, env, allocator),
        .return_statement => |rs| {
            const val = try evalExpression(rs.return_value.*, env, allocator);
            if (isError(val)) return val;

            const val_ptr = try allocator.create(object.Object);
            val_ptr.* = val;
            return object.Object{ .return_value = object.ReturnValue{ .value = val_ptr } };
        },
        .let_statement => |ls| {
            const val = try evalExpression(ls.value.*, env, allocator);
            if (isError(val)) return val;

            _ = env.set(ls.name.value, val) catch return std.mem.Allocator.Error.OutOfMemory;
            return object.NULL;
        },
    };
}

fn evalExpression(expr: ast.Expression, env: *object.Environment, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    return switch (expr) {
        .integer_literal => |il| object.Object{ .integer = object.Integer{ .value = il.value } },
        .boolean_literal => |bl| if (bl.value) object.TRUE else object.FALSE,
        .string_literal => |sl| object.Object{ .string = object.String{ .value = sl.value } },
        .array_literal => |al| {
            const elements = try evalExpressions(al.elements, env, allocator);
            if (elements.len == 1 and isError(elements[0])) {
                return elements[0];
            }
            return object.Object{ .array = .{ .elements = elements } };
        },
        .hash_literal => |hl| try evalHashLiteral(hl, env, allocator),
        .identifier => |ident| evalIdentifier(ident, env, allocator),
        .prefix_expression => |pe| {
            const right = try evalExpression(pe.right.*, env, allocator);
            if (isError(right)) return right;
            return try evalPrefixExpression(pe.operator, right, allocator);
        },
        .infix_expression => |ie| {
            const left = try evalExpression(ie.left.*, env, allocator);
            if (isError(left)) return left;
            const right = try evalExpression(ie.right.*, env, allocator);
            if (isError(right)) return right;
            return try evalInfixExpression(ie.operator, left, right, allocator);
        },
        .if_expression => |ie| evalIfExpression(ie, env, allocator),
        .function_literal => |fl| object.Object{
            .function = object.Function{
                .parameters = fl.parameters,
                .body = fl.body,
                .env = env,
            },
        },
        .call_expression => |ce| {
            const function = try evalExpression(ce.function.*, env, allocator);
            if (isError(function)) return function;
            const args = try evalExpressions(ce.arguments, env, allocator);
            defer allocator.free(args);
            if (args.len == 1 and isError(args[0])) return args[0];

            return try applyFunction(function, args, allocator);
        },
        .index_expression => |ie| {
            const left = try evalExpression(ie.left.*, env, allocator);
            if (isError(left)) return left;
            const index = try evalExpression(ie.index.*, env, allocator);
            if (isError(index)) return index;

            return try evalIndexExpression(left, index, allocator);
        },
    };
}

fn evalExpressions(exps: []const ast.Expression, env: *object.Environment, allocator: std.mem.Allocator) ![]object.Object {
    var list = try allocator.alloc(object.Object, exps.len);
    for (exps, 0..) |exp, i| {
        const evaluated = try evalExpression(exp, env, allocator);
        if (isError(evaluated)) {
            allocator.free(list);
            var err_slice = try allocator.alloc(object.Object, 1);
            err_slice[0] = evaluated;
            return err_slice;
        }
        list[i] = evaluated;
    }
    return list;
}

fn applyFunction(fn_obj: object.Object, args: []const object.Object, allocator: std.mem.Allocator) !object.Object {
    return switch (fn_obj) {
        .function => |f| {
            const extendedEnv = try extendFunctionEnv(f, args, allocator);
            const evaluated = try evalBlockStatement(f.body.*, extendedEnv, allocator);
            return unwrapReturnValue(evaluated, allocator);
        },
        .builtin => |builtin| try builtin.fn_ptr(allocator, args),
        else => return try newError(allocator, "not a function: {s}", .{fn_obj.typeName()}),
    };
}

fn extendFunctionEnv(function: object.Function, args: []const object.Object, allocator: std.mem.Allocator) !*object.Environment {
    const env = try object.Environment.newEnclosedEnvironment(function.env, allocator);

    for (function.parameters, 0..) |param, i| {
        if (i < args.len) {
            _ = try env.set(param.value, args[i]);
        }
    }

    return env;
}

fn unwrapReturnValue(obj: object.Object, allocator: std.mem.Allocator) object.Object {
    if (obj == .return_value) {
        const val = obj.return_value.value.*;
        allocator.destroy(obj.return_value.value);
        return val;
    }
    return obj;
}

fn evalHashLiteral(hl: ast.HashLiteral, env: *object.Environment, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    var pairs = std.AutoHashMap(object.HashKey, object.HashPair).init(allocator);
    for (hl.pairs) |pair| {
        const key = try evalExpression(pair.key, env, allocator);
        if (isError(key)) {
            pairs.deinit();
            return key;
        }

        const hashed = key.hashKey() orelse {
            pairs.deinit();
            return try newError(allocator, "unusable as hash key: {s}", .{key.typeName()});
        };

        const value = try evalExpression(pair.value, env, allocator);
        if (isError(value)) {
            pairs.deinit();
            return value;
        }

        try pairs.put(hashed, object.HashPair{ .key = key, .value = value });
    }

    return object.Object{ .hash = .{ .pairs = pairs } };
}

fn evalIdentifier(ident: ast.Identifier, env: *object.Environment, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    if (env.get(ident.value)) |val| {
        return val;
    }

    if (builtins.get(ident.value)) |builtin| {
        return builtin;
    }
    return try newError(allocator, "identifier not found: {s}", .{ident.value});
}

fn evalPrefixExpression(operator: []const u8, right: object.Object, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    if (std.mem.eql(u8, operator, "!")) {
        return evalBangOperatorExpression(right);
    } else if (std.mem.eql(u8, operator, "-")) {
        return try evalMinusOperatorExpression(right, allocator);
    } else {
        return try newError(allocator, "unknown operator: {s}{s}", .{ operator, right.typeName() });
    }
}

fn evalInfixExpression(operator: []const u8, left: object.Object, right: object.Object, allocator: std.mem.Allocator) !object.Object {
    if (std.meta.activeTag(left) != std.meta.activeTag(right)) {
        return try newError(allocator, "type mismatch: {s} {s} {s}", .{ left.typeName(), operator, right.typeName() });
    }
    if (left == .integer and right == .integer) {
        return try evalIntegerInfixExpression(operator, left.integer, right.integer, allocator);
    } else if (left == .boolean and right == .boolean) {
        if (std.mem.eql(u8, operator, "==")) {
            return if (left.boolean.value == right.boolean.value) object.TRUE else object.FALSE;
        } else if (std.mem.eql(u8, operator, "!=")) {
            return if (left.boolean.value != right.boolean.value) object.TRUE else object.FALSE;
        }
    } else if (left == .string and right == .string) {
        return try evalStringInfixExpression(operator, left.string, right.string, allocator);
    }
    return try newError(allocator, "unknown operator: {s} {s} {s}", .{ left.typeName(), operator, right.typeName() });
}

fn evalIntegerInfixExpression(operator: []const u8, left: object.Integer, right: object.Integer, allocator: std.mem.Allocator) !object.Object {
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
        return try newError(allocator, "unknown operator: INTEGER {s} INTEGER", .{operator});
    }
}

fn evalStringInfixExpression(operator: []const u8, left: object.String, right: object.String, allocator: std.mem.Allocator) !object.Object {
    if (!std.mem.eql(u8, operator, "+")) {
        return try newError(allocator, "unknown operator: STRING {s} STRING", .{operator});
    }

    const concatenated = try std.fmt.allocPrint(allocator, "{s}{s}", .{ left.value, right.value });
    return object.Object{ .string = object.String{ .value = concatenated } };
}

fn evalBangOperatorExpression(right: object.Object) object.Object {
    return switch (right) {
        .boolean => |b| if (b.value) object.FALSE else object.TRUE,
        .null => object.TRUE,
        else => object.FALSE,
    };
}

fn evalMinusOperatorExpression(right: object.Object, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    if (right != .integer) {
        return try newError(allocator, "unknown operator: -{s}", .{right.typeName()});
    }
    return object.Object{ .integer = .{ .value = -right.integer.value } };
}

fn evalIfExpression(ie: ast.IfExpression, env: *object.Environment, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    const condition = try evalExpression(ie.condition.*, env, allocator);
    if (isError(condition)) return condition;

    if (isTruthy(condition)) {
        return try evalBlockStatement(ie.consequence.*, env, allocator);
    } else if (ie.alternative) |alt| {
        return try evalBlockStatement(alt.*, env, allocator);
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

fn evalBlockStatement(block: ast.BlockStatement, env: *object.Environment, allocator: std.mem.Allocator) std.mem.Allocator.Error!object.Object {
    var result = object.NULL;
    for (block.statements) |stmt| {
        result = try evalStatement(stmt, env, allocator);

        if (result == .return_value or result == .error_object) {
            return result;
        }
    }
    return result;
}

fn evalIndexExpression(left: object.Object, index: object.Object, allocator: std.mem.Allocator) !object.Object {
    if (left == .array and index == .integer) {
        return evalArrayIndexExpression(left.array, index.integer);
    } else if (left == .hash) {
        return evalHashIndexExpression(left.hash, index, allocator);
    }
    return try newError(allocator, "index operator not supported|: {s}", .{left.typeName()});
}

fn evalArrayIndexExpression(array: object.Array, index: object.Integer) object.Object {
    const idx = index.value;
    const max: i64 = @intCast(array.elements.len);

    if (idx < 0 or idx >= max) {
        return object.NULL;
    }
    return array.elements[@intCast(idx)];
}

fn evalHashIndexExpression(hash: object.Hash, index: object.Object, allocator: std.mem.Allocator) !object.Object {
    const key = index.hashKey() orelse {
        return try newError(allocator, "unusable as hash key: {s}", .{index.typeName()});
    };

    const pair = hash.pairs.get(key) orelse return object.NULL;
    return pair.value;
}

fn isError(obj: object.Object) bool {
    return obj == .error_object;
}

pub fn newError(allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) std.mem.Allocator.Error!object.Object {
    const msg = try std.fmt.allocPrint(allocator, fmt, args);
    return object.Object{ .error_object = object.Error{ .message = msg } };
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

test "testStringLiteral" {
    const input = "\"Hello World!\"";

    var ctx = TestContext.init();
    defer ctx.deinit();

    const evaluated = try ctx.eval(input);
    try testStringObject(evaluated, "Hello World!");
}

test "testStringConcatenation" {
    const input = "\"Hello\" + \" \" + \"World!\"";

    var ctx = TestContext.init();
    defer ctx.deinit();

    const evaluated = try ctx.eval(input);
    try testStringObject(evaluated, "Hello World!");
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

test "testErrorHandling" {
    const tests = [_]struct {
        input: []const u8,
        expected_message: []const u8,
    }{
        .{
            .input = "5 + true;",
            .expected_message = "type mismatch: INTEGER + BOOLEAN",
        },
        .{
            .input = "5 + true; 5;",
            .expected_message = "type mismatch: INTEGER + BOOLEAN",
        },
        .{
            .input = "-true",
            .expected_message = "unknown operator: -BOOLEAN",
        },
        .{
            .input = "true + false;",
            .expected_message = "unknown operator: BOOLEAN + BOOLEAN",
        },
        .{
            .input = "5; true + false; 5",
            .expected_message = "unknown operator: BOOLEAN + BOOLEAN",
        },
        .{
            .input = "if (10 > 1) { true + false; }",
            .expected_message = "unknown operator: BOOLEAN + BOOLEAN",
        },
        .{
            .input =
            \\if (10 > 1) {
            \\  if (10 > 1) {
            \\    return true + false;
            \\  }
            \\  return 1;
            \\}
            ,
            .expected_message = "unknown operator: BOOLEAN + BOOLEAN",
        },
        .{
            .input = "foobar",
            .expected_message = "identifier not found: foobar",
        },
        .{
            .input = "\"Hello\" - \"World\"",
            .expected_message = "unknown operator: STRING - STRING",
        },
        .{
            .input = "len(1)",
            .expected_message = "argument to `len` not supported, got INTEGER",
        },
        .{
            .input = "len(\"one\", \"two\")",
            .expected_message = "wrong number of arguments. got=2, want=1",
        },
    };

    for (tests) |tt| {
        const evaluated = try testEval(tt.input, std.testing.allocator);
        try testErrorObject(evaluated, tt.expected_message);
    }
}

test "testLetStatements" {
    const tests = [_]struct {
        input: []const u8,
        expected: i64,
    }{
        .{ .input = "let a = 5; a;", .expected = 5 },
        .{ .input = "let a = 5 * 5; a;", .expected = 25 },
        .{ .input = "let a = 5; let b = a; b;", .expected = 5 },
        .{ .input = "let a = 5; let b = a; let c = a + b + 5; c;", .expected = 15 },
    };

    for (tests) |tt| {
        const evaluated = try testEval(tt.input, std.testing.allocator);
        try testIntegerObject(evaluated, tt.expected);
    }
}

test "testFunctionObject" {
    const input = "fn(x) { x + 2; };";
    var ctx = TestContext.init();
    defer ctx.deinit();

    const evaluated = try ctx.eval(input);

    const fn_obj = switch (evaluated) {
        .function => |f| f,
        else => {
            std.debug.print("expected object to be Function, got {any}\n", .{evaluated});
            return error.NotAFunctionObject;
        },
    };

    try std.testing.expectEqual(@as(usize, 1), fn_obj.parameters.len);
    try std.testing.expectEqualStrings("x", fn_obj.parameters[0].value);

    const expected_body = "(x + 2)";
    const body_string = try std.fmt.allocPrint(ctx.arena.allocator(), "{f}", .{fn_obj.body});
    try std.testing.expectEqualStrings(expected_body, body_string);
}

test "testFunctionApplication" {
    const tests = [_]struct {
        input: []const u8,
        expected: i64,
    }{
        .{
            .input = "let identity = fn(x) { x; }; identity(5);",
            .expected = 5,
        },
        .{
            .input = "let identity = fn(x) { return x; }; identity(5);",
            .expected = 5,
        },
        .{
            .input = "let double = fn(x) { x * 2; }; double(5);",
            .expected = 10,
        },
        .{
            .input = "let add = fn(x, y) { x + y; }; add(5, 5);",
            .expected = 10,
        },
        .{
            .input = "let add = fn(x, y) { x + y; }; add(5 + 5, add(5, 5));",
            .expected = 20,
        },
        .{
            .input = "fn(x) { x; }(5)",
            .expected = 5,
        },
    };

    for (tests) |tt| {
        var ctx = TestContext.init();
        defer ctx.deinit();

        const evaluated = try ctx.eval(tt.input);

        try testIntegerObject(evaluated, tt.expected);
    }
}

test "testClosures" {
    var ctx = TestContext.init();
    defer ctx.deinit();

    const input =
        \\let newAdder = fn(x) {
        \\  fn(y) {x + y};
        \\};
        \\
        \\let addTwo = newAdder(2);
        \\addTwo(2);
    ;

    const evaluated = try ctx.eval(input);

    try testIntegerObject(evaluated, 4);
}

test "testArrayIndexExpressions" {
    const tests = [_]struct {
        input: []const u8,
        expected: ?i64,
    }{
        .{ .input = "[1, 2, 3][0]", .expected = 1 },
        .{ .input = "[1, 2, 3][1]", .expected = 2 },
        .{ .input = "[1, 2, 3][2]", .expected = 3 },
        .{ .input = "let i = 0; [1][i]", .expected = 1 },
        .{ .input = "[1, 2, 3][1 + 1]", .expected = 3 },
        .{ .input = "let myArray = [1, 2, 3]; myArray[2]", .expected = 3 },
        .{ .input = "let myArray = [1, 2, 3]; myArray[0] + myArray[1] + myArray[2]", .expected = 6 },
        .{ .input = "let myArray = [1, 2, 3]; let i = myArray[0]; myArray[i]", .expected = 2 },
        .{ .input = "[1, 2, 3][3]", .expected = null },
        .{ .input = "[1, 2, 3][-1]", .expected = null },
    };

    for (tests) |tt| {
        var ctx = TestContext.init();
        defer ctx.deinit();

        const evaluated = try ctx.eval(tt.input);

        if (tt.expected) |expected_val| {
            try testIntegerObject(evaluated, expected_val);
        } else {
            try testNullObject(evaluated);
        }
    }
}

test "testBuiltinFunctions" {
    const tests = [_]struct {
        input: []const u8,
        expected: i64,
    }{ .{
        .input = "len(\"\")",
        .expected = 0,
    }, .{
        .input = "len(\"four\")",
        .expected = 4,
    }, .{
        .input = "len(\"hello world\")",
        .expected = 11,
    } };

    for (tests) |tt| {
        var ctx = TestContext.init();
        defer ctx.deinit();

        const evaluated = try ctx.eval(tt.input);
        try testIntegerObject(evaluated, tt.expected);
    }
}

test "testFirstAndLastBuiltin" {
    const tests = [_]struct {
        input: []const u8,
        expected: ?i64,
    }{
        .{ .input = "first([1, 2, 3])", .expected = 1 },
        .{ .input = "first([])", .expected = null },
        .{ .input = "last([1, 2, 3])", .expected = 3 },
        .{ .input = "last([])", .expected = null },
    };

    for (tests) |tt| {
        var ctx = TestContext.init();
        defer ctx.deinit();

        const evaluated = try ctx.eval(tt.input);
        if (tt.expected) |expected_val| {
            try testIntegerObject(evaluated, expected_val);
        } else {
            try testNullObject(evaluated);
        }
    }
}

test "testRestBuiltin" {
    var ctx = TestContext.init();
    defer ctx.deinit();

    // rest([1, 2, 3]) -> [2, 3]
    const evaluated = try ctx.eval("rest([1, 2, 3])");
    const arr = switch (evaluated) {
        .array => |a| a,
        else => return error.NotAnArrayObject,
    };
    try std.testing.expectEqual(@as(usize, 2), arr.elements.len);
    try testIntegerObject(arr.elements[0], 2);
    try testIntegerObject(arr.elements[1], 3);

    // rest([]) -> null
    const empty_evaluated = try ctx.eval("rest([])");
    try testNullObject(empty_evaluated);
}

test "testPushBuiltin" {
    var ctx = TestContext.init();
    defer ctx.deinit();

    // push([1, 2], 3) -> [1, 2, 3]
    const evaluated = try ctx.eval("push([1, 2], 3)");
    const arr = switch (evaluated) {
        .array => |a| a,
        else => return error.NotAnArrayObject,
    };
    try std.testing.expectEqual(@as(usize, 3), arr.elements.len);
    try testIntegerObject(arr.elements[0], 1);
    try testIntegerObject(arr.elements[1], 2);
    try testIntegerObject(arr.elements[2], 3);

    // 원본 배열 불변성 검증: a는 여전히 [1]이어야 함
    const immutability_test =
        \\let a = [1];
        \\push(a, 2);
        \\a;
    ;
    const original = try ctx.eval(immutability_test);
    const orig_arr = switch (original) {
        .array => |a| a,
        else => return error.NotAnArrayObject,
    };
    try std.testing.expectEqual(@as(usize, 1), orig_arr.elements.len);
    try testIntegerObject(orig_arr.elements[0], 1);
}

test "testArrayLiteral" {
    const input = "[1, 2 * 2, 3 + 3]";

    var ctx = TestContext.init();
    defer ctx.deinit();

    const evaluated = try ctx.eval(input);
    const arr = switch (evaluated) {
        .array => |a| a,
        else => return error.NotAnArrayObject,
    };

    try std.testing.expectEqual(@as(usize, 3), arr.elements.len);
    try testIntegerObject(arr.elements[0], 1);
    try testIntegerObject(arr.elements[1], 4);
    try testIntegerObject(arr.elements[2], 6);
}

test "testHashLiterals" {
    const input =
        \\let two = "two";
        \\{
        \\  "one": 10 - 9,
        \\  two: 1 + 1,
        \\  "thr" + "ee" : 6 / 2,
        \\  4: 4,
        \\  true: 5,
        \\  false: 6,
        \\}
    ;
    var ctx = TestContext.init();
    defer ctx.deinit();

    const evaluated = try ctx.eval(input);
    const result = switch (evaluated) {
        .hash => |h| h,
        else => return error.NotAHashObject,
    };

    const expected = [_]struct {
        key: object.HashKey,
        value: i64,
    }{
        .{ .key = (object.String{ .value = "one" }).hashKey(), .value = 1 },
        .{ .key = (object.String{ .value = "two" }).hashKey(), .value = 2 },
        .{ .key = (object.String{ .value = "three" }).hashKey(), .value = 3 },
        .{ .key = (object.Integer{ .value = 4 }).hashKey(), .value = 4 },
        .{ .key = (object.Boolean{ .value = true }).hashKey(), .value = 5 },
        .{ .key = (object.Boolean{ .value = false }).hashKey(), .value = 6 },
    };

    try std.testing.expectEqual(expected.len, result.pairs.count());

    for (expected) |tt| {
        const pair = result.pairs.get(tt.key) orelse {
            std.debug.print("no pair for given key in pairs\n", .{});
            return error.NoPairForKey;
        };
        try testIntegerObject(pair.value, tt.value);
    }
}

test "testHashIndexExpressions" {
    const tests = [_]struct {
        input: []const u8,
        expected: ?i64,
    }{
        .{ .input = "{\"foo\": 5}[\"foo\"]", .expected = 5 },
        .{ .input = "{\"foo\": 5}[\"bar\"]", .expected = null },
        .{ .input = "let key = \"foo\"; {\"foo\": 5}[key]", .expected = 5 },
        .{ .input = "{}[\"foo\"]", .expected = null },
        .{ .input = "{5: 5}[5]", .expected = 5 },
        .{ .input = "{true: 5}[true]", .expected = 5 },
        .{ .input = "{false: 5}[false]", .expected = 5 },
    };

    for (tests) |tt| {
        var ctx = TestContext.init();
        defer ctx.deinit();

        const evaluated = try ctx.eval(tt.input);
        if (tt.expected) |expected_val| {
            try testIntegerObject(evaluated, expected_val);
        } else {
            try testNullObject(evaluated);
        }
    }
}

test "testUnusableHashKeyError" {
    const input = "{\"name\": \"Monkey\"}[fn(x) { x }];";
    var ctx = TestContext.init();
    defer ctx.deinit();

    const evaluated = try ctx.eval(input);
    if (isError(evaluated)) {
        try std.testing.expectEqualStrings("unusable as hash key: FUNCTION", evaluated.error_object.message);
    } else {
        std.debug.print("expected object to be Error, got {f}\n", .{evaluated});
        return error.NotAnErrorObject;
    }
}

const TestContext = struct {
    arena: std.heap.ArenaAllocator,
    env: ?object.Environment = null,

    pub fn init() TestContext {
        return .{
            .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
            .env = null,
        };
    }

    pub fn deinit(self: *TestContext) void {
        self.arena.deinit();
    }

    pub fn eval(self: *TestContext, input: []const u8) !object.Object {
        const allocator = self.arena.allocator();
        if (self.env == null) {
            self.env = object.Environment.init(allocator);
        }
        const lexer = @import("./lexer.zig");
        const parser = @import("./parser.zig");

        var l = lexer.Lexer.init(input);
        var p = parser.Parser.init(&l, allocator);
        defer p.deinit();

        const program = try p.parseProgram();
        try parser.checkParserErrors(&p);

        return try evalProgram(program, &self.env.?, allocator);
    }
};

fn testEval(input: []const u8, allocator: std.mem.Allocator) !object.Object {
    const lexer = @import("./lexer.zig");
    const parser = @import("./parser.zig");

    var l = lexer.Lexer.init(input);
    var p = parser.Parser.init(&l, allocator);
    defer p.deinit();

    const program = try p.parseProgram();
    defer program.deinit(allocator);
    try parser.checkParserErrors(&p);

    var env = object.Environment.init(allocator);
    defer env.deinit();

    return try evalProgram(program, &env, allocator);
}

fn testIntegerObject(obj: object.Object, expected: i64) !void {
    const int_obj = switch (obj) {
        .integer => |i| i,
        else => {
            std.debug.print("expected object to be Integer, got {f}\n", .{obj});
            return error.NotAnIntegerObject;
        },
    };
    try std.testing.expectEqual(expected, int_obj.value);
}

fn testBooleanObject(obj: object.Object, expected: bool) !void {
    const bool_obj = switch (obj) {
        .boolean => |b| b,
        else => {
            std.debug.print("expected object to be Boolean, got {f}\n", .{obj});
            return error.NotAnBooleanObject;
        },
    };
    try std.testing.expectEqual(expected, bool_obj.value);
}

fn testStringObject(obj: object.Object, expected: []const u8) !void {
    const string_obj = switch (obj) {
        .string => |s| s,
        else => {
            std.debug.print("expected object to be String, got {f}\n", .{obj});
            return error.NotAnStringObject;
        },
    };
    try std.testing.expectEqualStrings(expected, string_obj.value);
}

fn testNullObject(obj: object.Object) !void {
    switch (obj) {
        .null => {},
        else => {
            std.debug.print("expected object to be NULL, got {f}\n", .{obj});
            return error.NotANullObject;
        },
    }
}

fn testErrorObject(obj: object.Object, expected: []const u8) !void {
    const err_obj = switch (obj) {
        .error_object => |e| e,
        else => {
            std.debug.print("expected object to be Error, got {f}\n", .{obj});
            return error.NotAnErrorObject;
        },
    };
    defer std.testing.allocator.free(err_obj.message);
    try std.testing.expectEqualStrings(expected, err_obj.message);
}
