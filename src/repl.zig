const std = @import("std");
const token = @import("./token.zig");
const Lexer = @import("./lexer.zig").Lexer;
const Parser = @import("./parser.zig").Parser;
const evaluator = @import("./evaluator.zig");
const object = @import("./object.zig");

pub fn start(reader: anytype, writer: anytype, allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const arena_allocator = arena.allocator();

    var env = object.Environment.init(allocator);
    defer env.deinit();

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

        const owned_line = try arena_allocator.dupe(u8, clean_line);

        var l = Lexer.init(owned_line);
        var p = Parser.init(&l, arena_allocator);

        const program = p.parseProgram() catch |err| {
            if (err == error.OutOfMemory) {
                return error.OutOfMemory;
            }
            const errors = p.getErrors();
            if (errors.len > 0) {
                try printParserErrors(writer, errors);
            }
            continue;
        };
        const errors = p.getErrors();
        if (errors.len > 0) {
            try printParserErrors(writer, errors);
            continue;
        }
        const evaluated = try evaluator.evalProgram(program, &env, arena_allocator);

        if (evaluated != .null) {
            try writer.print("{f}\n", .{evaluated});
            try writer.flush();
        }
    }
}

fn printParserErrors(writer: anytype, errors: []const []const u8) !void {
    try writer.writeAll(
        \\            __,__
        \\   .--.  .-"     "-.  .--.
        \\  / .. \/  .-. .-.  \/ .. \
        \\ | |  '|  /   Y   \  |'  | |
        \\ | \   \  \ 0 | 0 /  /   / |
        \\  \ '- ,\.-"""""""-./, -' /
        \\   ''-' /_   ^ ^   _\ '-''
        \\       |  \._   _./  |
        \\       \   \ '~' /   /
        \\        '._ '-=-' _.'
        \\           '-----'
        \\      Woops! We ran into some monkey business here!
        \\        parser errors:
        \\
    );
    for (errors) |err_msg| {
        try writer.print("          - {s}\n", .{err_msg});
    }
    try writer.flush();
}
