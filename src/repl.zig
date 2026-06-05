const std = @import("std");
const token = @import("./token.zig");
const Lexer = @import("./lexer.zig").Lexer;

pub fn start(reader: anytype, writer: anytype) !void {
    while (true) {
        try writer.print(">> ", .{});
        try writer.flush();

        const line = (try reader.takeDelimiter('\n')) orelse {
            try writer.print("\nBye!\n", .{});
            try writer.flush();
            break;
        };

        const clean_line = if (line.len > 0 and line[line.len - 1] == '\n')
            line[0 .. line.len - 1]
        else
            line;

        if (clean_line.len == 0) continue;

        var l = Lexer.init(clean_line);

        while (true) {
            const tok = l.nextToken();
            try writer.print("Type: {s: <10} Literal: {s}\n", .{ @tagName(tok.type), tok.literal });
            try writer.flush();
            if (tok.type == .EOF) break;
        }
    }
}
