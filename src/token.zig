const std = @import("std");

pub const TokenType = enum {
    illegal,
    eof,

    // 식별자 + 리터럴
    ident,
    int,
    string,

    // 연산자
    assign,
    plus,
    minus,
    bang,
    asterisk,
    slash,

    eq,
    not_eq,
    lt,
    gt,

    // 구분자
    comma,
    semicolon,
    colon,

    lparen,
    rparen,
    lbrace,
    rbrace,
    lbracket,
    rbracket,

    // 예약어
    @"fn",
    let,
    true,
    false,
    @"if",
    @"else",
    @"return",
};

pub const Token = struct {
    type: TokenType,
    literal: []const u8,
};

const keywords = std.StaticStringMap(TokenType).initComptime(.{
    .{ "fn", .@"fn" },
    .{ "let", .let },
    .{ "true", .true },
    .{ "false", .false },
    .{ "if", .@"if" },
    .{ "else", .@"else" },
    .{ "return", .@"return" },
});

pub fn lookupIdent(ident: []const u8) TokenType {
    return keywords.get(ident) orelse .ident;
}
