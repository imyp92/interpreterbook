const std = @import("std");
const ast = @import("./ast.zig");
const lexer = @import("./lexer.zig");
const token = @import("./token.zig");

const Precedence = enum(u8) {
    lowest = 1,
    equals,
    less_greater,
    sum,
    product,
    prefix,
    call,
    index,
};

pub const Parser = struct {
    l: *lexer.Lexer,
    errors: std.ArrayList([]const u8),

    allocator: std.mem.Allocator,

    cur_token: token.Token,
    peek_token: token.Token,

    pub const ParseError = error{
        ParseFailed,
        OutOfMemory,
    };

    pub const PrefixParseFn = *const fn (self: *Parser) ParseError!*const ast.Expression;
    pub const InfixParseFn = *const fn (self: *Parser, left: *const ast.Expression) ParseError!*const ast.Expression;

    pub fn init(l: *lexer.Lexer, allocator: std.mem.Allocator) Parser {
        var p = Parser{
            .l = l,
            .allocator = allocator,
            .cur_token = undefined,
            .peek_token = undefined,
            .errors = std.ArrayList([]const u8).empty,
        };

        p.nextToken();
        p.nextToken();
        return p;
    }

    pub fn deinit(self: *Parser) void {
        for (self.errors.items) |err_str| {
            self.allocator.free(err_str);
        }
        self.errors.deinit(self.allocator);
    }

    fn peekError(self: *Parser, t: token.TokenType) void {
        const msg = std.fmt.allocPrint(
            self.allocator,
            "expected next token to be {s}, got {s} instead",
            .{ @tagName(t), @tagName(self.peek_token.type) },
        ) catch return;
        self.errors.append(self.allocator, msg) catch {
            self.allocator.free(msg);
            return;
        };
    }

    pub fn getErrors(self: *const Parser) [][]const u8 {
        return self.errors.items;
    }

    fn nextToken(self: *Parser) void {
        self.cur_token = self.peek_token;
        self.peek_token = self.l.nextToken();
    }

    pub fn parseProgram(self: *Parser) ParseError!ast.Program {
        var statements = std.ArrayList(ast.Statement).empty;
        errdefer statements.deinit(self.allocator);

        while (!self.curTokenIs(.eof)) {
            const stmt = self.parseStatement() catch |err| {
                if (err == error.OutOfMemory) {
                    return error.OutOfMemory;
                }
                self.nextToken();
                continue;
            };

            try statements.append(self.allocator, stmt);

            self.nextToken();
        }

        // ArrayList를 고정 크기 슬라이스로 변환하여 반환
        const slice = try statements.toOwnedSlice(self.allocator);
        return ast.Program{ .statements = slice };
    }

    fn parseStatement(self: *Parser) ParseError!ast.Statement {
        return switch (self.cur_token.type) {
            .let => try self.parseLetStatement(),
            .@"return" => try self.parseReturnStatement(),
            else => try self.parseExpressionStatement(),
        };
    }

    fn parseLetStatement(self: *Parser) ParseError!ast.Statement {
        const tok = self.cur_token;

        if (!self.expectPeek(.ident)) {
            return error.ParseFailed;
        }

        const name = ast.Identifier{
            .token = self.cur_token,
            .value = self.cur_token.literal,
        };

        if (!self.expectPeek(.assign)) {
            return error.ParseFailed;
        }

        self.nextToken();

        const value_expr = try self.parseExpression(.lowest);

        if (self.peekTokenIs(.semicolon)) {
            self.nextToken();
        }

        return ast.Statement{ .let_statement = ast.LetStatement{ .token = tok, .name = name, .value = value_expr } };
    }

    fn parseReturnStatement(self: *Parser) ParseError!ast.Statement {
        const tok = self.cur_token;

        self.nextToken();

        const return_value_expr = try self.parseExpression(.lowest);

        if (self.peekTokenIs(.semicolon)) {
            self.nextToken();
        }

        return ast.Statement{ .return_statement = ast.ReturnStatement{
            .token = tok,
            .return_value = return_value_expr,
        } };
    }

    fn parseBlockStatement(self: *Parser) ParseError!*const ast.BlockStatement {
        const tok = self.cur_token;
        var statements = std.ArrayList(ast.Statement).empty;
        errdefer statements.deinit(self.allocator);

        self.nextToken();

        while (!self.curTokenIs(.rbrace) and !self.curTokenIs(.eof)) {
            const stmt = self.parseStatement() catch |err| {
                if (err == error.OutOfMemory) {
                    return error.OutOfMemory;
                }
                self.nextToken();
                continue;
            };
            try statements.append(self.allocator, stmt);

            self.nextToken();
        }

        const slice = try statements.toOwnedSlice(self.allocator);

        const block_ptr = self.allocator.create(ast.BlockStatement) catch {
            for (slice) |stmt| stmt.deinit(self.allocator);
            self.allocator.free(slice);
            return error.OutOfMemory;
        };
        block_ptr.* = ast.BlockStatement{
            .token = tok,
            .statements = slice,
        };

        return block_ptr;
    }

    fn parseExpressionStatement(self: *Parser) ParseError!ast.Statement {
        const tok = self.cur_token;
        const expr = try self.parseExpression(.lowest);

        if (self.peekTokenIs(.semicolon)) {
            self.nextToken();
        }

        return ast.Statement{ .expression_statement = ast.ExpressionStatement{
            .token = tok,
            .expression = expr,
        } };
    }

    fn getPrefixParseFn(t: token.TokenType) ?PrefixParseFn {
        return switch (t) {
            .ident => parseIdentifier,
            .int => parseIntegerLiteral,
            .true, .false => parseBoolean,
            .string => parseString,
            .lbracket => parseArrayLiteral,
            .lbrace => parseHashLiteral,
            .bang, .minus => parsePrefixExpression,
            .lparen => parseGroupedExpression,
            .@"if" => parseIfExpression,
            .@"fn" => parseFunctionLiteral,
            else => null,
        };
    }

    fn getInfixParseFn(t: token.TokenType) ?InfixParseFn {
        return switch (t) {
            .plus, .minus, .slash, .asterisk, .eq, .not_eq, .lt, .gt => parseInfixExpression,
            .lparen => parseCallExpression,
            .lbracket => parseIndexExpression,
            else => null,
        };
    }

    fn parseExpression(self: *Parser, precedence: Precedence) ParseError!*const ast.Expression {
        const prefix_fn = getPrefixParseFn(self.cur_token.type) orelse {
            self.noPrefixParseFnError(self.cur_token.type);
            return error.ParseFailed;
        };
        var left_expr = try prefix_fn(self);

        while (!self.peekTokenIs(.semicolon) and @intFromEnum(precedence) < @intFromEnum(self.peekPrecedence())) {
            const infix_fn = getInfixParseFn(self.peek_token.type) orelse return left_expr;

            self.nextToken();

            left_expr = try infix_fn(self, left_expr);
        }

        return left_expr;
    }

    fn getPrecedence(t: token.TokenType) Precedence {
        return switch (t) {
            .eq, .not_eq => .equals,
            .lt, .gt => .less_greater,
            .plus, .minus => .sum,
            .asterisk, .slash => .product,
            .lparen => .call,
            .lbracket => .index,
            else => .lowest,
        };
    }

    fn peekPrecedence(self: *Parser) Precedence {
        return getPrecedence(self.peek_token.type);
    }

    fn curPrecedence(self: *Parser) Precedence {
        return getPrecedence(self.cur_token.type);
    }

    fn parseIdentifier(self: *Parser) ParseError!*const ast.Expression {
        const expr_ptr = self.allocator.create(ast.Expression) catch return error.OutOfMemory;
        expr_ptr.* = ast.Expression{ .identifier = ast.Identifier{
            .token = self.cur_token,
            .value = self.cur_token.literal,
        } };
        return expr_ptr;
    }

    fn parseIntegerLiteral(self: *Parser) ParseError!*const ast.Expression {
        const value = std.fmt.parseInt(i64, self.cur_token.literal, 10) catch {
            const msg = std.fmt.allocPrint(
                self.allocator,
                "could not parse {s} as integer",
                .{self.cur_token.literal},
            ) catch return error.OutOfMemory;

            self.errors.append(self.allocator, msg) catch {
                self.allocator.free(msg);
                return error.OutOfMemory;
            };
            return ParseError.ParseFailed;
        };

        const expr_ptr = self.allocator.create(ast.Expression) catch return error.OutOfMemory;
        expr_ptr.* = ast.Expression{ .integer_literal = ast.IntegerLiteral{
            .token = self.cur_token,
            .value = value,
        } };
        return expr_ptr;
    }

    fn parseBoolean(self: *Parser) ParseError!*const ast.Expression {
        const expr_ptr = self.allocator.create(ast.Expression) catch return error.OutOfMemory;
        expr_ptr.* = ast.Expression{ .boolean_literal = ast.BooleanLiteral{
            .token = self.cur_token,
            .value = self.curTokenIs(.true),
        } };
        return expr_ptr;
    }

    fn parseString(self: *Parser) ParseError!*const ast.Expression {
        const expr_ptr = self.allocator.create(ast.Expression) catch return error.OutOfMemory;
        expr_ptr.* = ast.Expression{ .string_literal = ast.StringLiteral{
            .token = self.cur_token,
            .value = self.cur_token.literal,
        } };
        return expr_ptr;
    }

    fn parseArrayLiteral(self: *Parser) ParseError!*const ast.Expression {
        const tok = self.cur_token;
        const elements = try self.parseExpressionList(.rbracket);
        errdefer {
            for (elements) |elm| elm.deinit(self.allocator);
            self.allocator.free(elements);
        }
        const expr_ptr = self.allocator.create(ast.Expression) catch return error.OutOfMemory;
        expr_ptr.* = ast.Expression{ .array_literal = ast.ArrayLiteral{
            .token = tok,
            .elements = elements,
        } };

        return expr_ptr;
    }

    fn parseHashLiteral(self: *Parser) ParseError!*const ast.Expression {
        const tok = self.cur_token;
        const pairs = try self.parseHashPairs();
        errdefer {
            for (pairs) |pair| pair.deinit(self.allocator);
            self.allocator.free(pairs);
        }

        const expr_ptr = try self.allocator.create(ast.Expression);
        expr_ptr.* = ast.Expression{ .hash_literal = .{
            .token = tok,
            .pairs = pairs,
        } };

        return expr_ptr;
    }

    fn parseHashPairs(self: *Parser) ParseError![]const ast.HashPair {
        var list = std.ArrayList(ast.HashPair).empty;

        while (!self.peekTokenIs(.rbrace)) {
            self.nextToken();
            const key = try self.parseExpression(.lowest);
            defer self.allocator.destroy(key);

            if (!self.expectPeek(.colon)) {
                return error.ParseFailed;
            }

            self.nextToken();
            const val = try self.parseExpression(.lowest);
            defer self.allocator.destroy(val);

            try list.append(self.allocator, .{
                .key = key.*,
                .value = val.*,
            });

            if (!self.peekTokenIs(.rbrace) and !self.expectPeek(.comma)) {
                return error.ParseFailed;
            }
        }
        if (!self.expectPeek(.rbrace)) {
            return error.ParseFailed;
        }
        return try list.toOwnedSlice(self.allocator);
    }

    fn parseIndexExpression(self: *Parser, left: *const ast.Expression) ParseError!*const ast.Expression {
        const tok = self.cur_token;

        self.nextToken();
        const index = try self.parseExpression(.lowest);
        errdefer {
            index.deinit(self.allocator);
            self.allocator.destroy(index);
        }

        if (!self.expectPeek(.rbracket)) {
            index.deinit(self.allocator);
            self.allocator.destroy(index);
            return error.ParseFailed;
        }

        const expr_ptr = try self.allocator.create(ast.Expression);
        expr_ptr.* = ast.Expression{ .index_expression = ast.IndexExpression{
            .token = tok,
            .left = left,
            .index = index,
        } };

        return expr_ptr;
    }
    fn parseGroupedExpression(self: *Parser) ParseError!*const ast.Expression {
        self.nextToken();

        const exp = self.parseExpression(.lowest);

        if (!self.expectPeek(.rparen)) {
            return error.ParseFailed;
        }

        return exp;
    }

    fn parsePrefixExpression(self: *Parser) ParseError!*const ast.Expression {
        const tok = self.cur_token;
        const operator = self.cur_token.literal;

        self.nextToken();

        const right_expr = try self.parseExpression(.prefix);
        errdefer {
            right_expr.deinit(self.allocator);
            self.allocator.destroy(right_expr);
        }

        const expr_ptr = try self.allocator.create(ast.Expression);
        expr_ptr.* = ast.Expression{ .prefix_expression = ast.PrefixExpression{
            .token = tok,
            .operator = operator,
            .right = right_expr,
        } };

        return expr_ptr;
    }

    fn noPrefixParseFnError(self: *Parser, t: token.TokenType) void {
        const msg = std.fmt.allocPrint(
            self.allocator,
            "no prefix parse function for {s} found",
            .{@tagName(t)},
        ) catch return;
        self.errors.append(self.allocator, msg) catch {
            self.allocator.free(msg);
            return;
        };
    }

    fn parseInfixExpression(self: *Parser, left: *const ast.Expression) ParseError!*const ast.Expression {
        const tok = self.cur_token;
        const operator = self.cur_token.literal;

        const precedence = self.curPrecedence();
        self.nextToken();

        const right_expr = try self.parseExpression(precedence);
        errdefer {
            right_expr.deinit(self.allocator);
            self.allocator.destroy(right_expr);
        }

        const expr_ptr = try self.allocator.create(ast.Expression);
        expr_ptr.* = ast.Expression{ .infix_expression = ast.InfixExpression{
            .token = tok,
            .operator = operator,
            .left = left,
            .right = right_expr,
        } };

        return expr_ptr;
    }

    fn parseIfExpression(self: *Parser) ParseError!*const ast.Expression {
        const tok = self.cur_token;

        if (!self.expectPeek(.lparen)) {
            return error.ParseFailed;
        }

        self.nextToken();

        const condition = try self.parseExpression(.lowest);
        errdefer {
            condition.deinit(self.allocator);
            self.allocator.destroy(condition);
        }

        if (!self.expectPeek(.rparen)) {
            return error.ParseFailed;
        }

        if (!self.expectPeek(.lbrace)) {
            return error.ParseFailed;
        }

        const consequence = try self.parseBlockStatement();
        errdefer {
            consequence.deinit(self.allocator);
            self.allocator.destroy(consequence);
        }

        var alternative: ?*const ast.BlockStatement = null;

        if (self.peekTokenIs(.@"else")) {
            self.nextToken();

            if (!self.expectPeek(.lbrace)) {
                return error.ParseFailed;
            }

            alternative = try self.parseBlockStatement();
        }
        errdefer if (alternative) |alt| {
            alt.deinit(self.allocator);
            self.allocator.destroy(alt);
        };

        const expr_ptr = try self.allocator.create(ast.Expression);
        expr_ptr.* = ast.Expression{ .if_expression = ast.IfExpression{
            .token = tok,
            .condition = condition,
            .consequence = consequence,
            .alternative = alternative,
        } };

        return expr_ptr;
    }

    fn parseFunctionLiteral(self: *Parser) ParseError!*const ast.Expression {
        const tok = self.cur_token;

        if (!self.expectPeek(.lparen)) {
            return error.ParseFailed;
        }

        const parameters = try self.parseFunctionParameters();
        errdefer self.allocator.free(parameters);

        if (!self.expectPeek(.lbrace)) {
            return error.ParseFailed;
        }

        const body = try self.parseBlockStatement();
        errdefer {
            body.deinit(self.allocator);
            self.allocator.destroy(body);
        }

        const expr_ptr = try self.allocator.create(ast.Expression);
        expr_ptr.* = ast.Expression{ .function_literal = ast.FunctionLiteral{
            .token = tok,
            .parameters = parameters,
            .body = body,
        } };

        return expr_ptr;
    }

    fn parseFunctionParameters(self: *Parser) ParseError![]const ast.Identifier {
        var identifiers = std.ArrayList(ast.Identifier).empty;
        errdefer identifiers.deinit(self.allocator);

        if (self.peekTokenIs(.rparen)) {
            self.nextToken();
            return &[_]ast.Identifier{};
        }

        self.nextToken();

        const first_ident = ast.Identifier{
            .token = self.cur_token,
            .value = self.cur_token.literal,
        };
        try identifiers.append(self.allocator, first_ident);

        while (self.peekTokenIs(.comma)) {
            self.nextToken();
            self.nextToken();

            const ident = ast.Identifier{
                .token = self.cur_token,
                .value = self.cur_token.literal,
            };
            try identifiers.append(self.allocator, ident);
        }

        if (!self.expectPeek(.rparen)) {
            return error.ParseFailed;
        }

        return try identifiers.toOwnedSlice(self.allocator);
    }

    fn parseCallExpression(self: *Parser, left: *const ast.Expression) ParseError!*const ast.Expression {
        const tok = self.cur_token;

        const arguments = try self.parseCallArguments();
        errdefer {
            for (arguments) |arg| arg.deinit(self.allocator);
            self.allocator.free(arguments);
        }

        const expr_ptr = try self.allocator.create(ast.Expression);
        expr_ptr.* = ast.Expression{ .call_expression = ast.CallExpression{
            .token = tok,
            .function = left,
            .arguments = arguments,
        } };

        return expr_ptr;
    }

    fn parseCallArguments(self: *Parser) ParseError![]const ast.Expression {
        return self.parseExpressionList(.rparen);
    }

    fn parseExpressionList(self: *Parser, end: token.TokenType) ParseError![]const ast.Expression {
        var list = std.ArrayList(ast.Expression).empty;

        if (self.peekTokenIs(end)) {
            self.nextToken();
            return &[_]ast.Expression{};
        }

        self.nextToken();

        const first_elm = try self.parseExpression(.lowest);
        try list.append(self.allocator, first_elm.*);
        self.allocator.destroy(first_elm);

        while (self.peekTokenIs(.comma)) {
            self.nextToken();
            self.nextToken();

            const elm = try self.parseExpression(.lowest);
            try list.append(self.allocator, elm.*);
            self.allocator.destroy(elm);
        }

        if (!self.expectPeek(end)) {
            return error.ParseFailed;
        }

        return try list.toOwnedSlice(self.allocator);
    }

    fn curTokenIs(self: *Parser, t: token.TokenType) bool {
        return self.cur_token.type == t;
    }

    fn peekTokenIs(self: *Parser, t: token.TokenType) bool {
        return self.peek_token.type == t;
    }

    fn expectPeek(self: *Parser, t: token.TokenType) bool {
        if (self.peekTokenIs(t)) {
            self.nextToken();
            return true;
        } else {
            self.peekError(t);
            return false;
        }
    }
};

fn parseAndCheck(input: []const u8, allocator: std.mem.Allocator) !ast.Program {
    var l = lexer.Lexer.init(input);
    var p = Parser.init(&l, allocator);
    defer p.deinit();

    const program = try p.parseProgram();
    errdefer program.deinit(allocator);

    try checkParserErrors(&p);
    return program;
}

test "testLetStatements" {
    const Value = union(enum) {
        integer: i64,
        boolean: bool,
        identifier: []const u8,
    };
    const tests = [_]struct {
        input: []const u8,
        expected_identifier: []const u8,
        expected_value: Value,
    }{
        .{ .input = "let x = 5;", .expected_identifier = "x", .expected_value = .{ .integer = 5 } },
        .{ .input = "let y = true;", .expected_identifier = "y", .expected_value = .{ .boolean = true } },
        .{ .input = "let foobar = y;", .expected_identifier = "foobar", .expected_value = .{ .identifier = "y" } },
    };

    for (tests) |tt| {
        const program = try parseAndCheck(tt.input, std.testing.allocator);
        defer program.deinit(std.testing.allocator);

        if (program.statements.len != 1) {
            return error.StatementsCountMismatch;
        }

        const stmt = program.statements[0];

        try testLetStatement(stmt, tt.expected_identifier);

        const let_stmt = switch (stmt) {
            .let_statement => |ls| ls,
            else => unreachable,
        };

        switch (tt.expected_value) {
            inline else => |val| try testLiteralExpression(let_stmt.value, val),
        }
    }
}

pub fn checkParserErrors(p: *const Parser) !void {
    const errors = p.getErrors();

    if (errors.len == 0) {
        return;
    }

    std.debug.print("\nparser has {d} errors:\n", .{errors.len});
    for (errors) |msg| {
        std.debug.print("parser error: {s}\n", .{msg});
    }

    return error.ParserHasErrors;
}

fn testLetStatement(s: ast.Statement, name: []const u8) !void {
    try std.testing.expectEqualStrings("let", s.tokenLiteral());

    const let_stmt = switch (s) {
        .let_statement => |l| l,
        else => return error.NotALetStatement,
    };
    try std.testing.expectEqualStrings(name, let_stmt.name.value);
    try std.testing.expectEqualStrings(name, let_stmt.name.token.literal);
}

test "testReturnStatements" {
    const Value = union(enum) {
        integer: i64,
        boolean: bool,
        identifier: []const u8,
    };

    const tests = [_]struct {
        input: []const u8,
        expected_value: Value,
    }{
        .{ .input = "return 5;", .expected_value = .{ .integer = 5 } },
        .{ .input = "return true;", .expected_value = .{ .boolean = true } },
        .{ .input = "return foobar;", .expected_value = .{ .identifier = "foobar" } },
    };
    for (tests) |tt| {
        const program = try parseAndCheck(tt.input, std.testing.allocator);
        defer program.deinit(std.testing.allocator);

        if (program.statements.len != 1) {
            return error.StatementsCountMismatch;
        }

        const stmt = program.statements[0];
        try std.testing.expectEqualStrings("return", stmt.tokenLiteral());

        const return_stmt = switch (stmt) {
            .return_statement => |rs| rs,
            else => return error.NotAReturnStatement,
        };

        switch (tt.expected_value) {
            inline else => |val| try testLiteralExpression(return_stmt.return_value, val),
        }
    }
}

test "testIdentifierExpression" {
    const input = "foobar;";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.stastements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }
    const stmt = program.statements[0];
    const ident = switch (stmt) {
        .expression_statement => |es| switch (es.expression.*) {
            .identifier => |i| i.value,
            else => return error.NotAnIdentifier,
        },
        else => return error.NotAnExpressionStatement,
    };

    try std.testing.expectEqualStrings("foobar", ident);
}

test "testIntegerLiteralExpression" {
    const input = "5;";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.stastements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }

    const stmt = program.statements[0];
    const exp = switch (stmt) {
        .expression_statement => |es| es,
        else => return error.NotAnExpressionStatement,
    };

    try testIntegerLiteral(exp.expression, 5);
}

test "testBooleanLiteralExpression" {
    const input = "true";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.stastements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }

    const stmt = program.statements[0];
    const exp = switch (stmt) {
        .expression_statement => |es| es,
        else => return error.NotAnExpressionStatement,
    };

    try testBooleanLiteral(exp.expression, true);
}

test "testStringLiteralExpression" {
    const input = "\"hello world\";";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.statements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }

    const stmt = program.statements[0];
    const exp = switch (stmt) {
        .expression_statement => |es| es,
        else => return error.NotAnExpressionStatement,
    };

    try testStringLiteral(exp.expression, "hello world");
}

test "testParsingArrayLiterals" {
    const input = "[1, 2 * 2, 3 + 3]";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.statements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }
    const stmt = program.statements[0];
    const exp = switch (stmt) {
        .expression_statement => |es| es,
        else => return error.NotAnExpressionStatement,
    };

    const array = switch (exp.expression.*) {
        .array_literal => |al| al,
        else => return error.NotAnArrayLiteral,
    };

    try std.testing.expectEqual(@as(usize, 3), array.elements.len);
    try testIntegerLiteral(&array.elements[0], 1);
    try testInfixExpression(&array.elements[1], 2, "*", 2);
    try testInfixExpression(&array.elements[2], 3, "+", 3);
}

test "testParsingIndexExpressions" {
    const input = "myArray[1 + 1]";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.statements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }
    const stmt = program.statements[0];
    const exp = switch (stmt) {
        .expression_statement => |es| switch (es.expression.*) {
            .index_expression => |ie| ie,
            else => return error.NotAnIndexExpression,
        },
        else => return error.NotAnExpressionStatement,
    };

    try testIdentifier(exp.left, "myArray");
    try testInfixExpression(exp.index, 1, "+", 1);
}

test "testParsingHashLiteralsStringKey" {
    const input = "{\"one\": 1, \"two\": 2, \"three\": 3}";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.statements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }
    const exp = switch (program.statements[0]) {
        .expression_statement => |es| switch (es.expression.*) {
            .hash_literal => |hl| hl,
            else => return error.NotAnHashLiteral,
        },
        else => return error.NotAnExpressionStatement,
    };

    const expected = [_]struct {
        key: []const u8,
        value: i64,
    }{
        .{ .key = "one", .value = 1 },
        .{ .key = "two", .value = 2 },
        .{ .key = "three", .value = 3 },
    };

    try std.testing.expectEqual(@as(usize, 3), exp.pairs.len);
    for (expected, exp.pairs) |expected_pair, actual_pair| {
        try testStringLiteral(&actual_pair.key, expected_pair.key);
        try testIntegerLiteral(&actual_pair.value, expected_pair.value);
    }
}

test "testParsingHashLiteralsWithExpressions" {
    const input = "{\"one\": 0 + 1, \"two\": 10 - 8, \"three\": 15 / 5}";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.statements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }
    const exp = switch (program.statements[0]) {
        .expression_statement => |es| switch (es.expression.*) {
            .hash_literal => |hl| hl,
            else => return error.NotAnHashLiteral,
        },
        else => return error.NotAnExpressionStatement,
    };

    try std.testing.expectEqual(@as(usize, 3), exp.pairs.len);

    try testStringLiteral(&exp.pairs[0].key, "one");
    try testInfixExpression(&exp.pairs[0].value, 0, "+", 1);

    try testStringLiteral(&exp.pairs[1].key, "two");
    try testInfixExpression(&exp.pairs[1].value, 10, "-", 8);

    try testStringLiteral(&exp.pairs[2].key, "three");
    try testInfixExpression(&exp.pairs[2].value, 15, "/", 5);
}

test "testParsingEmptyHashLiteral" {
    const input = "{}";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.statements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }
    const exp = switch (program.statements[0]) {
        .expression_statement => |es| switch (es.expression.*) {
            .hash_literal => |hl| hl,
            else => return error.NotAnHashLiteral,
        },
        else => return error.NotAnExpressionStatement,
    };

    try std.testing.expectEqual(@as(usize, 0), exp.pairs.len);
}

test "testParsingPrefixExpressions" {
    const Value = union(enum) {
        integer: i64,
        boolean: bool,
    };
    const tests = [_]struct {
        input: []const u8,
        operator: []const u8,
        value: Value,
    }{
        .{ .input = "!5;", .operator = "!", .value = .{ .integer = 5 } },
        .{ .input = "-15;", .operator = "-", .value = .{ .integer = 15 } },
        .{ .input = "!true;", .operator = "!", .value = .{ .boolean = true } },
        .{ .input = "!false;", .operator = "!", .value = .{ .boolean = false } },
    };

    for (tests) |tt| {
        const program = try parseAndCheck(tt.input, std.testing.allocator);
        defer program.deinit(std.testing.allocator);

        if (program.statements.len != 1) {
            std.debug.print("program.stastements does not contain 1 statements. got {d}\n", .{program.statements.len});
            return error.StatementsCountMismatch;
        }
        const stmt = program.statements[0];
        const prefix_expression = switch (stmt) {
            .expression_statement => |es| switch (es.expression.*) {
                .prefix_expression => |pe| pe,
                else => return error.NotAPrefixExpression,
            },
            else => return error.NotAnExpressionStatement,
        };
        try std.testing.expectEqualStrings(tt.operator, prefix_expression.operator);

        switch (tt.value) {
            inline else => |val| try testLiteralExpression(prefix_expression.right, val),
        }
    }
}

test "testParsingInfixExpressions" {
    const Value = union(enum) {
        integer: i64,
        boolean: bool,
    };

    const tests = [_]struct {
        input: []const u8,
        left_value: Value,
        operator: []const u8,
        right_value: Value,
    }{
        .{ .input = "5 + 5;", .left_value = .{ .integer = 5 }, .operator = "+", .right_value = .{ .integer = 5 } },
        .{ .input = "5 - 5;", .left_value = .{ .integer = 5 }, .operator = "-", .right_value = .{ .integer = 5 } },
        .{ .input = "5 * 5;", .left_value = .{ .integer = 5 }, .operator = "*", .right_value = .{ .integer = 5 } },
        .{ .input = "5 / 5;", .left_value = .{ .integer = 5 }, .operator = "/", .right_value = .{ .integer = 5 } },
        .{ .input = "5 > 5;", .left_value = .{ .integer = 5 }, .operator = ">", .right_value = .{ .integer = 5 } },
        .{ .input = "5 < 5;", .left_value = .{ .integer = 5 }, .operator = "<", .right_value = .{ .integer = 5 } },
        .{ .input = "5 == 5;", .left_value = .{ .integer = 5 }, .operator = "==", .right_value = .{ .integer = 5 } },
        .{ .input = "5 != 5;", .left_value = .{ .integer = 5 }, .operator = "!=", .right_value = .{ .integer = 5 } },
        .{ .input = "true == true", .left_value = .{ .boolean = true }, .operator = "==", .right_value = .{ .boolean = true } },
        .{ .input = "true != false", .left_value = .{ .boolean = true }, .operator = "!=", .right_value = .{ .boolean = false } },
        .{ .input = "false == false", .left_value = .{ .boolean = false }, .operator = "==", .right_value = .{ .boolean = false } },
    };

    for (tests) |tt| {
        const program = try parseAndCheck(tt.input, std.testing.allocator);
        defer program.deinit(std.testing.allocator);

        if (program.statements.len != 1) {
            std.debug.print("program.stastements does not contain 1 statements. got {d}\n", .{program.statements.len});
            return error.StatementsCountMismatch;
        }
        const stmt = program.statements[0];
        const exp = switch (stmt) {
            .expression_statement => |es| es.expression,
            else => return error.NotAnExpressionStatement,
        };

        switch (tt.left_value) {
            .integer => |l_val| switch (tt.right_value) {
                .integer => |r_val| try testInfixExpression(exp, l_val, tt.operator, r_val),
                else => unreachable,
            },
            .boolean => |l_val| switch (tt.right_value) {
                .boolean => |r_val| try testInfixExpression(exp, l_val, tt.operator, r_val),
                else => unreachable,
            },
        }
    }
}

test "testIfExpression" {
    const input = "if (x < y) { x }";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.stastements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }

    const stmt = program.statements[0];
    const exp = switch (stmt) {
        .expression_statement => |es| switch (es.expression.*) {
            .if_expression => |ie| ie,
            else => return error.NotAnIfExpression,
        },
        else => return error.NotAnExpressionStatement,
    };

    try testInfixExpression(exp.condition, "x", "<", "y");
    if (exp.consequence.statements.len != 1) {
        std.debug.print("consequence is not 1 statements. got {d}\n", .{exp.consequence.statements.len});
    }

    const cons_exp = switch (exp.consequence.statements[0]) {
        .expression_statement => |es| es.expression,
        else => return error.NotAnExpressionStatement,
    };
    _ = switch (cons_exp.*) {
        .identifier => |i| i,
        else => return error.NotAnIdentifier,
    };

    try testIdentifier(cons_exp, "x");
    if (exp.alternative) |alt| {
        std.debug.print("exp.alternative was not null. got {f}\n", .{alt});
        return error.AlternativeNotNull;
    }
}

test "testFunctionLiteralParsing" {
    const input = "fn(x, y) { x + y; }";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.stastements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }

    const function = switch (program.statements[0]) {
        .expression_statement => |es| switch (es.expression.*) {
            .function_literal => |fl| fl,
            else => return error.NotAnFunctionLiteral,
        },
        else => return error.NotAnExpressionStatement,
    };

    try std.testing.expectEqual(@as(usize, 2), function.parameters.len);

    try std.testing.expectEqualStrings("x", function.parameters[0].value);
    try std.testing.expectEqualStrings("y", function.parameters[1].value);

    if (function.body.statements.len != 1) {
        std.debug.print("function.body.statements does not contain 1 statements. got {d}\n", .{function.body.statements.len});
        return error.StatementsCountMismatch;
    }

    const body_stmt = function.body.statements[0];
    const body_exp = switch (body_stmt) {
        .expression_statement => |es| es.expression,
        else => return error.NotAnExpressionStatement,
    };

    try testInfixExpression(body_exp, "x", "+", "y");
}

test "testFunctionParameterParsing" {
    const tests = [_]struct {
        input: []const u8,
        expectParams: []const []const u8,
    }{
        .{ .input = "fn() {};", .expectParams = &[_][]const u8{} },
        .{ .input = "fn(x) {};", .expectParams = &[_][]const u8{"x"} },
        .{ .input = "fn(x, y, z) {};", .expectParams = &[_][]const u8{ "x", "y", "z" } },
    };

    for (tests) |tt| {
        const program = try parseAndCheck(tt.input, std.testing.allocator);
        defer program.deinit(std.testing.allocator);

        if (program.statements.len != 1) {
            std.debug.print("program.stastements does not contain 1 statements. got {d}\n", .{program.statements.len});
            return error.StatementsCountMismatch;
        }

        const function = switch (program.statements[0]) {
            .expression_statement => |es| switch (es.expression.*) {
                .function_literal => |fl| fl,
                else => return error.NotAFunctionLiteral,
            },
            else => return error.NotAnExpressionStatement,
        };

        try std.testing.expectEqual(tt.expectParams.len, function.parameters.len);
        for (tt.expectParams, 0..) |ident, i| {
            try std.testing.expectEqualStrings(ident, function.parameters[i].value);
        }
    }
}

test "testCallExpressionParsing" {
    const input = "add(1, 2 * 3, 4 + 5);";

    const program = try parseAndCheck(input, std.testing.allocator);
    defer program.deinit(std.testing.allocator);

    if (program.statements.len != 1) {
        std.debug.print("program.stastements does not contain 1 statements. got {d}\n", .{program.statements.len});
        return error.StatementsCountMismatch;
    }

    const exp = switch (program.statements[0].expression_statement.expression.*) {
        .call_expression => |ce| ce,
        else => return error.NotAnCallExpression,
    };

    try testIdentifier(exp.function, "add");

    if (exp.arguments.len != 3) {
        std.debug.print("call expression's arguments does not contain 3 arguments. got {d}\n", .{exp.arguments.len});
        return error.ArgumentsCountMismatch;
    }

    try testLiteralExpression(&exp.arguments[0], 1);
    try testInfixExpression(&exp.arguments[1], 2, "*", 3);
    try testInfixExpression(&exp.arguments[2], 4, "+", 5);
}

test "testCallExpressionParameterParsing" {
    const tests = [_]struct {
        input: []const u8,
        expected_ident: []const u8,
        expected_args: []const []const u8,
    }{
        .{
            .input = "add();",
            .expected_ident = "add",
            .expected_args = &[_][]const u8{},
        },
        .{
            .input = "add(1);",
            .expected_ident = "add",
            .expected_args = &[_][]const u8{"1"},
        },
        .{
            .input = "add(1, 2, 3);",
            .expected_ident = "add",
            .expected_args = &[_][]const u8{ "1", "2", "3" },
        },
    };
    for (tests) |tt| {
        const program = try parseAndCheck(tt.input, std.testing.allocator);
        defer program.deinit(std.testing.allocator);

        if (program.statements.len != 1) {
            return error.StatementsCountMismatch;
        }

        const stmt = program.statements[0];
        const exp = switch (stmt) {
            .expression_statement => |es| switch (es.expression.*) {
                .call_expression => |ce| ce,
                else => return error.NotACallExpression,
            },
            else => return error.NotAnExpressionStatement,
        };

        try testIdentifier(exp.function, tt.expected_ident);
        try std.testing.expectEqual(tt.expected_args.len, exp.arguments.len);
        for (tt.expected_args, exp.arguments) |expected_arg, actual_arg| {
            const actual_arg_str = try std.fmt.allocPrint(std.testing.allocator, "{f}", .{actual_arg});
            defer std.testing.allocator.free(actual_arg_str);

            try std.testing.expectEqualStrings(expected_arg, actual_arg_str);
        }
    }
}

test "testOperatorPrecedenceParsing" {
    const tests = [_]struct {
        input: []const u8,
        expected: []const u8,
    }{
        .{ .input = "-a * b", .expected = "((-a) * b)" },
        .{ .input = "!-a", .expected = "(!(-a))" },
        .{ .input = "a + b + c", .expected = "((a + b) + c)" },
        .{ .input = "a + b - c", .expected = "((a + b) - c)" },
        .{ .input = "a * b * c", .expected = "((a * b) * c)" },
        .{ .input = "a * b / c", .expected = "((a * b) / c)" },
        .{ .input = "a + b / c", .expected = "(a + (b / c))" },
        .{ .input = "a + b * c + d / e - f", .expected = "(((a + (b * c)) + (d / e)) - f)" },
        .{ .input = "3 + 4; -5 * 5", .expected = "(3 + 4)((-5) * 5)" },
        .{ .input = "5 > 4 == 3 < 4", .expected = "((5 > 4) == (3 < 4))" },
        .{ .input = "5 < 4 != 3 > 4", .expected = "((5 < 4) != (3 > 4))" },
        .{ .input = "3 + 4 * 5 == 3 * 1 + 4 * 5", .expected = "((3 + (4 * 5)) == ((3 * 1) + (4 * 5)))" },
        .{ .input = "true", .expected = "true" },
        .{ .input = "false", .expected = "false" },
        .{ .input = "3 > 5 == false", .expected = "((3 > 5) == false)" },
        .{ .input = "3 < 5 == true", .expected = "((3 < 5) == true)" },
        .{ .input = "1 + (2 + 3) + 4", .expected = "((1 + (2 + 3)) + 4)" },
        .{ .input = "(5 + 5) * 2", .expected = "((5 + 5) * 2)" },
        .{ .input = "2 / (5 + 5)", .expected = "(2 / (5 + 5))" },
        .{ .input = "-(5 + 5)", .expected = "(-(5 + 5))" },
        .{ .input = "!(true == true)", .expected = "(!(true == true))" },
        .{ .input = "a * [1, 2, 3, 4][b * c] * d", .expected = "((a * ([1, 2, 3, 4][(b * c)])) * d)" },
        .{ .input = "add(a * b[2], b[1], 2 * [1, 2][1])", .expected = "add((a * (b[2])), (b[1]), (2 * ([1, 2][1])))" },
    };

    for (tests) |tt| {
        const program = try parseAndCheck(tt.input, std.testing.allocator);
        defer program.deinit(std.testing.allocator);

        const actual = try std.fmt.allocPrint(std.testing.allocator, "{f}", .{program});
        defer std.testing.allocator.free(actual);

        try std.testing.expectEqualStrings(tt.expected, actual);
    }
}

fn testIdentifier(exp: *const ast.Expression, value: []const u8) !void {
    const ident = switch (exp.*) {
        .identifier => |i| i,
        else => {
            std.debug.print("expected expression to be ast.Identifier, got {any}\n", .{exp.*});
            return error.NotAnIdentifier;
        },
    };

    try std.testing.expectEqualStrings(value, ident.value);
    try std.testing.expectEqualStrings(value, ident.tokenLiteral());
}

fn testIntegerLiteral(exp: *const ast.Expression, value: i64) !void {
    const il = switch (exp.*) {
        .integer_literal => |il| il,
        else => {
            std.debug.print("expected expression to be ast.IntegerLiteral, got {any}\n", .{exp.*});
            return error.NotAnIntegerLiteral;
        },
    };

    try std.testing.expectEqual(value, il.value);

    var buf: [20]u8 = undefined;
    const expected_literal = try std.fmt.bufPrint(&buf, "{d}", .{value});
    try std.testing.expectEqualStrings(expected_literal, il.tokenLiteral());
}

fn testBooleanLiteral(exp: *const ast.Expression, value: bool) !void {
    const bl = switch (exp.*) {
        .boolean_literal => |bl| bl,
        else => {
            std.debug.print("expected expression to be ast.BoolLiteral, got {any}\n", .{exp.*});
            return error.NotAnBoolLiteral;
        },
    };

    try std.testing.expectEqual(value, bl.value);
    try std.testing.expectEqualStrings(if (value) "true" else "false", bl.tokenLiteral());
}

fn testStringLiteral(exp: *const ast.Expression, value: []const u8) !void {
    const sl = switch (exp.*) {
        .string_literal => |sl| sl,
        else => {
            std.debug.print("expected expression to be ast.StringLiteral, got {any}\n", .{exp.*});
            return error.NotAStringLiteral;
        },
    };

    try std.testing.expectEqualStrings(value, sl.value);
}

fn testLiteralExpression(exp: *const ast.Expression, expected: anytype) !void {
    const T = @TypeOf(expected);
    switch (@typeInfo(T)) {
        .pointer => |info| {
            _ = info;
            const expected_slice: []const u8 = expected;
            try testIdentifier(exp, expected_slice);
        },
        .int, .comptime_int => {
            try testIntegerLiteral(exp, @as(i64, expected));
        },
        .bool => {
            try testBooleanLiteral(exp, expected);
        },
        else => @compileError("Unsupported expected type for testLiteralExpression"),
    }
}

fn testInfixExpression(exp: *const ast.Expression, left: anytype, operator: []const u8, right: anytype) !void {
    const infix = switch (exp.*) {
        .infix_expression => |ie| ie,
        else => {
            std.debug.print("expected expression to be ast.InfixExpression, got {any}\n", .{exp.*});
            return error.NotAnInfixExpression;
        },
    };

    try testLiteralExpression(infix.left, left);

    try std.testing.expectEqualStrings(operator, infix.operator);

    try testLiteralExpression(infix.right, right);
}
