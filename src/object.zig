const std = @import("std");

pub const ObjectType = enum {
    integer,
    boolean,
    return_value,
    null,
};

pub const Object = union(ObjectType) {
    integer: Integer,
    boolean: Boolean,
    return_value: ReturnValue,
    null: Null,

    pub fn inspect(self: Object, writer: anytype) !void {
        switch (self) {
            inline else => |o| try o.inspect(writer),
        }
    }

    pub fn format(self: Object, writer: anytype) !void {
        try self.inspect(writer);
    }
};

pub const Integer = struct {
    value: i64,

    pub fn inspect(self: Integer, writer: anytype) !void {
        try writer.print("{d}", .{self.value});
    }
};

pub const Boolean = struct {
    value: bool,

    pub fn inspect(self: Boolean, writer: anytype) !void {
        try writer.writeAll(if (self.value) "true" else "false");
    }
};

pub const ReturnValue = struct {
    value: *const Object,

    pub fn inspect(self: ReturnValue, writer: anytype) !void {
        try self.value.inspect(writer);
    }
};

pub const Null = struct {
    pub fn inspect(self: Null, writer: anytype) !void {
        _ = self;
        try writer.writeAll("null");
    }
};

pub const TRUE = Object{ .boolean = Boolean{ .value = true } };
pub const FALSE = Object{ .boolean = Boolean{ .value = false } };
pub const NULL = Object{ .null = Null{} };
