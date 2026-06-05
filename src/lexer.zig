const std = @import("std");
const token = @import("./token.zig");

pub const Lexer = struct {
    input: []const u8,
    position: usize = 0,
    read_position: usize = 0,
    ch: u8 = 0,

    pub fn init(input: []const u8) Lexer {
        var l = Lexer{
            .input = input,
        };
        l.readChar();
        return l;
    }

    pub fn nextToken(self: *Lexer) token.Token {
        self.skipWhitespace();
        const tok = switch (self.ch) {
            '=' => blk: {
                if (self.peekChar() == '=') {
                    self.readChar();
                    break :blk token.Token{ .type = .EQ, .literal = "==" };
                } else {
                    break :blk token.Token{ .type = .ASSIGN, .literal = "=" };
                }
            },
            '+' => token.Token{ .type = .PLUS, .literal = "+" },
            '-' => token.Token{ .type = .MINUS, .literal = "-" },
            '!' => blk: {
                if (self.peekChar() == '=') {
                    self.readChar();
                    break :blk token.Token{ .type = .NOT_EQ, .literal = "!=" };
                } else {
                    break :blk token.Token{ .type = .BANG, .literal = "!" };
                }
            },
            '/' => token.Token{ .type = .SLASH, .literal = "/" },
            '*' => token.Token{ .type = .ASTERISK, .literal = "*" },
            '<' => token.Token{ .type = .LT, .literal = "<" },
            '>' => token.Token{ .type = .GT, .literal = ">" },
            ';' => token.Token{ .type = .SEMICOLON, .literal = ";" },
            ',' => token.Token{ .type = .COMMA, .literal = "," },
            '(' => token.Token{ .type = .LPAREN, .literal = "(" },
            ')' => token.Token{ .type = .RPAREN, .literal = ")" },
            '{' => token.Token{ .type = .LBRACE, .literal = "{" },
            '}' => token.Token{ .type = .RBRACE, .literal = "}" },
            0 => token.Token{ .type = .EOF, .literal = "" },
            else => {
                if (isLetter(self.ch)) {
                    const literal = self.readIdentifier();
                    return token.Token{ .type = token.lookupIdent(literal), .literal = literal };
                } else if (isDigit(self.ch)) {
                    return token.Token{ .type = .INT, .literal = self.readNumber() };
                } else {
                    return token.Token{ .type = .ILLEGAL, .literal = self.input[self.read_position .. self.read_position + 1] };
                }
            },
        };
        self.readChar();
        return tok;
    }
    fn peekChar(self: *Lexer) u8 {
        if (self.read_position >= self.input.len) {
            return 0;
        } else {
            return self.input[self.read_position];
        }
    }

    fn skipWhitespace(self: *Lexer) void {
        while (std.ascii.isWhitespace(self.ch)) {
            self.readChar();
        }
    }

    fn readNumber(self: *Lexer) []const u8 {
        const position = self.position;
        while (isDigit(self.ch)) {
            self.readChar();
        }
        return self.input[position..self.position];
    }

    fn isDigit(ch: u8) bool {
        return std.ascii.isDigit(ch);
    }

    fn readIdentifier(self: *Lexer) []const u8 {
        const position = self.position;
        while (isLetter(self.ch)) {
            self.readChar();
        }
        return self.input[position..self.position];
    }

    fn isLetter(ch: u8) bool {
        return std.ascii.isAlphabetic(ch) or ch == '_';
    }

    fn readChar(self: *Lexer) void {
        if (self.read_position >= self.input.len) {
            self.ch = 0;
        } else {
            self.ch = self.input[self.read_position];
        }
        self.position = self.read_position;
        self.read_position += 1;
    }
};

test "testNextToken" {
    const input =
        \\let five = 5; 
        \\let ten = 10; 
        \\let add = fn(x, y) { 
        \\  x + y; 
        \\};
        \\let result = add(five, ten);
        \\!-/*5;
        \\5 < 10 > 5;
        \\
        \\if (5 < 10) {
        \\  return true;
        \\} else {
        \\  return false;
        \\}
        \\
        \\ 10 == 10;
        \\ 10 != 9;
    ;

    const tests = [_]struct {
        expected_type: token.TokenType,
        expected_literal: []const u8,
    }{
        // let five = 5;
        .{ .expected_type = .LET, .expected_literal = "let" },
        .{ .expected_type = .IDENT, .expected_literal = "five" },
        .{ .expected_type = .ASSIGN, .expected_literal = "=" },
        .{ .expected_type = .INT, .expected_literal = "5" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },

        // let ten = 10;
        .{ .expected_type = .LET, .expected_literal = "let" },
        .{ .expected_type = .IDENT, .expected_literal = "ten" },
        .{ .expected_type = .ASSIGN, .expected_literal = "=" },
        .{ .expected_type = .INT, .expected_literal = "10" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },

        // let add = fn(x, y) {
        .{ .expected_type = .LET, .expected_literal = "let" },
        .{ .expected_type = .IDENT, .expected_literal = "add" },
        .{ .expected_type = .ASSIGN, .expected_literal = "=" },
        .{ .expected_type = .FUNCTION, .expected_literal = "fn" },
        .{ .expected_type = .LPAREN, .expected_literal = "(" },
        .{ .expected_type = .IDENT, .expected_literal = "x" },
        .{ .expected_type = .COMMA, .expected_literal = "," },
        .{ .expected_type = .IDENT, .expected_literal = "y" },
        .{ .expected_type = .RPAREN, .expected_literal = ")" },
        .{ .expected_type = .LBRACE, .expected_literal = "{" },

        //     x + y;
        .{ .expected_type = .IDENT, .expected_literal = "x" },
        .{ .expected_type = .PLUS, .expected_literal = "+" },
        .{ .expected_type = .IDENT, .expected_literal = "y" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },

        // };
        .{ .expected_type = .RBRACE, .expected_literal = "}" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },

        // let result = add(five, ten);
        .{ .expected_type = .LET, .expected_literal = "let" },
        .{ .expected_type = .IDENT, .expected_literal = "result" },
        .{ .expected_type = .ASSIGN, .expected_literal = "=" },
        .{ .expected_type = .IDENT, .expected_literal = "add" },
        .{ .expected_type = .LPAREN, .expected_literal = "(" },
        .{ .expected_type = .IDENT, .expected_literal = "five" },
        .{ .expected_type = .COMMA, .expected_literal = "," },
        .{ .expected_type = .IDENT, .expected_literal = "ten" },
        .{ .expected_type = .RPAREN, .expected_literal = ")" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },

        .{ .expected_type = .BANG, .expected_literal = "!" },
        .{ .expected_type = .MINUS, .expected_literal = "-" },
        .{ .expected_type = .SLASH, .expected_literal = "/" },
        .{ .expected_type = .ASTERISK, .expected_literal = "*" },
        .{ .expected_type = .INT, .expected_literal = "5" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },
        .{ .expected_type = .INT, .expected_literal = "5" },
        .{ .expected_type = .LT, .expected_literal = "<" },
        .{ .expected_type = .INT, .expected_literal = "10" },
        .{ .expected_type = .GT, .expected_literal = ">" },
        .{ .expected_type = .INT, .expected_literal = "5" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },

        .{ .expected_type = .IF, .expected_literal = "if" },
        .{ .expected_type = .LPAREN, .expected_literal = "(" },
        .{ .expected_type = .INT, .expected_literal = "5" },
        .{ .expected_type = .LT, .expected_literal = "<" },
        .{ .expected_type = .INT, .expected_literal = "10" },
        .{ .expected_type = .RPAREN, .expected_literal = ")" },
        .{ .expected_type = .LBRACE, .expected_literal = "{" },
        .{ .expected_type = .RETURN, .expected_literal = "return" },
        .{ .expected_type = .TRUE, .expected_literal = "true" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },
        .{ .expected_type = .RBRACE, .expected_literal = "}" },
        .{ .expected_type = .ELSE, .expected_literal = "else" },
        .{ .expected_type = .LBRACE, .expected_literal = "{" },
        .{ .expected_type = .RETURN, .expected_literal = "return" },
        .{ .expected_type = .FALSE, .expected_literal = "false" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },
        .{ .expected_type = .RBRACE, .expected_literal = "}" },
        .{ .expected_type = .INT, .expected_literal = "10" },
        .{ .expected_type = .EQ, .expected_literal = "==" },
        .{ .expected_type = .INT, .expected_literal = "10" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },
        .{ .expected_type = .INT, .expected_literal = "10" },
        .{ .expected_type = .NOT_EQ, .expected_literal = "!=" },
        .{ .expected_type = .INT, .expected_literal = "9" },
        .{ .expected_type = .SEMICOLON, .expected_literal = ";" },
        // EOF (파일 끝)
        .{ .expected_type = .EOF, .expected_literal = "" },
    };

    var l = Lexer.init(input);

    for (tests, 0..) |tt, i| {
        const tok = l.nextToken();
        std.debug.print("testing index {d}\n", .{i});
        try std.testing.expectEqual(tt.expected_type, tok.type);
        try std.testing.expectEqualStrings(tt.expected_literal, tok.literal);
    }
}
