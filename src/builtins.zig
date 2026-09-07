const std = @import("std");
const evaluator = @import("./evaluator.zig");
const object = @import("./object.zig");

const builtins = std.StaticStringMap(object.Builtin).initComptime(.{
    .{ "len", object.Builtin{ .fn_ptr = builtinLen } },
});

pub fn get(name: []const u8) ?object.Object {
    if (builtins.get(name)) |builtin| {
        return object.Object{ .builtin = builtin };
    }
    return null;
}

fn builtinLen(allocator: std.mem.Allocator, args: []const object.Object) std.mem.Allocator.Error!object.Object {
    if (args.len != 1) {
        return try evaluator.newError(allocator, "wrong number of arguments. got={d}, want=1", .{args.len});
    }

    return switch (args[0]) {
        .string => |s| object.Object{ .integer = object.Integer{ .value = @intCast(s.value.len) } },
        else => |arg| try evaluator.newError(allocator, "argument to `len` not supported, got {s}", .{arg.typeName()}),
    };
}
