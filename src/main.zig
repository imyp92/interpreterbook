const std = @import("std");
const Io = std.Io;

const interpreter = @import("interpreterbook");

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    const env_map = init.environ_map;

    const username = env_map.get("USER") orelse env_map.get("USERNAME") orelse "friend";

    var stdin_buffer: [1024]u8 = undefined;
    var stdin_file_reader: Io.File.Reader = .init(.stdin(), io, &stdin_buffer);
    const stdin_reader = &stdin_file_reader.interface;

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout_writer = &stdout_file_writer.interface;

    try stdout_writer.print("Hello {s}! This is the Monkey programming language!\n", .{username});
    try stdout_writer.print("Feel free to type in commands\n", .{});
    try stdout_writer.flush();

    try interpreter.repl.start(stdin_reader, stdout_writer, std.heap.page_allocator);
}
