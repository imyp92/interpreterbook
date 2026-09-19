const std = @import("std");
const evaluator = @import("./evaluator.zig");
const object = @import("./object.zig");

const builtins = std.StaticStringMap(object.Builtin).initComptime(.{
    .{ "len", object.Builtin{ .fn_ptr = builtinLen } },
    .{ "first", object.Builtin{ .fn_ptr = builtinFirst } },
    .{ "last", object.Builtin{ .fn_ptr = builtinLast } },
    .{ "rest", object.Builtin{ .fn_ptr = builtinRest } },
    .{ "push", object.Builtin{ .fn_ptr = builtinPush } },
    .{ "puts", object.Builtin{ .fn_ptr = builtinPuts } },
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
        .array => |a| object.Object{ .integer = .{ .value = @intCast(a.elements.len) } },
        .string => |s| object.Object{ .integer = object.Integer{ .value = @intCast(s.value.len) } },
        else => |arg| try evaluator.newError(allocator, "argument to `len` not supported, got {s}", .{arg.typeName()}),
    };
}

fn builtinFirst(allocator: std.mem.Allocator, args: []const object.Object) std.mem.Allocator.Error!object.Object {
    if (args.len != 1) {
        return try evaluator.newError(allocator, "wrong number of arguments. got={d}, want=1", .{args.len});
    }
    if (args[0] != .array) {
        return try evaluator.newError(allocator, "argument to `first` must be ARRAY, got {s}", .{args[0].typeName()});
    }

    const arr = args[0].array;
    if (arr.elements.len > 0) {
        return arr.elements[0];
    }
    return object.NULL;
}

fn builtinLast(allocator: std.mem.Allocator, args: []const object.Object) std.mem.Allocator.Error!object.Object {
    if (args.len != 1) {
        return try evaluator.newError(allocator, "wrong number of arguments. got={d}, want=1", .{args.len});
    }
    if (args[0] != .array) {
        return try evaluator.newError(allocator, "argument to `first` must be ARRAY, got {s}", .{args[0].typeName()});
    }

    const arr = args[0].array;
    if (arr.elements.len > 0) {
        return arr.elements[arr.elements.len - 1];
    }
    return object.NULL;
}

fn builtinRest(allocator: std.mem.Allocator, args: []const object.Object) std.mem.Allocator.Error!object.Object {
    if (args.len != 1) {
        return try evaluator.newError(allocator, "wrong number of arguments. got={d}, want=1", .{args.len});
    }
    if (args[0] != .array) {
        return try evaluator.newError(allocator, "argument to `rest` must be ARRAY, got {s}", .{args[0].typeName()});
    }

    const arr = args[0].array;
    const length = arr.elements.len;
    if (length > 0) {
        const new_elements = try allocator.alloc(object.Object, length - 1);
        @memcpy(new_elements, arr.elements[1..length]);
        return object.Object{ .array = .{ .elements = new_elements } };
    }
    return object.NULL;
}

fn builtinPush(allocator: std.mem.Allocator, args: []const object.Object) std.mem.Allocator.Error!object.Object {
    if (args.len != 2) {
        return try evaluator.newError(allocator, "wrong number of arguments. got={d}, want=2", .{args.len});
    }
    if (args[0] != .array) {
        return try evaluator.newError(allocator, "argument to `push` must be ARRAY, got {s}", .{args[0].typeName()});
    }

    const arr = args[0].array;
    const length = arr.elements.len;

    const new_elements = try allocator.alloc(object.Object, length + 1);
    @memcpy(new_elements[0..length], arr.elements);
    new_elements[length] = args[1];
    return object.Object{ .array = .{ .elements = new_elements } };
}

fn builtinPuts(allocator: std.mem.Allocator, args: []const object.Object) std.mem.Allocator.Error!object.Object {
    _ = allocator;
    for (args) |arg| {
        std.debug.print("{f}\n", .{arg});
    }

    return object.NULL;
}
