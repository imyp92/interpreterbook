const std = @import("std");

pub const Environment = struct {
    store: std.StringHashMap(Object),
    allocator: std.mem.Allocator,
    outer: ?*Environment = null,

    pub fn init(allocator: std.mem.Allocator) Environment {
        return Environment{
            .store = std.StringHashMap(Object).init(allocator),
            .allocator = allocator,
            .outer = null,
        };
    }

    pub fn deinit(self: *Environment) void {
        var it = self.store.keyIterator();
        while (it.next()) |k| {
            self.allocator.free(k.*);
        }
        self.store.deinit();
    }

    pub fn get(self: *Environment, name: []const u8) ?Object {
        const obj = self.store.get(name);
        if (obj == null and self.outer != null) {
            return self.outer.?.get(name);
        }
        return obj;
    }

    pub fn set(self: *Environment, name: []const u8, val: Object) !Object {
        if (self.store.getEntry(name)) |entry| {
            entry.value_ptr.* = val;
        } else {
            const key = try self.allocator.dupe(u8, name);
            errdefer self.allocator.free(key);
            try self.store.put(key, val);
        }
        return val;
    }
};

pub const ObjectType = enum {
    integer,
    boolean,
    return_value,
    null,
    error_object,
};

pub const Object = union(ObjectType) {
    integer: Integer,
    boolean: Boolean,
    return_value: ReturnValue,
    null: Null,
    error_object: Error,

    pub fn format(self: Object, writer: anytype) !void {
        switch (self) {
            inline else => |o| try o.format(writer),
        }
    }

    pub fn inspect(self: Object, writer: anytype) !void {
        try self.format(writer);
    }

    pub fn typeName(self: Object) []const u8 {
        return switch (self) {
            .integer => "INTEGER",
            .null => "NULL",
            .boolean => "BOOLEAN",
            .return_value => "RETURN_VALUE",
            .error_object => "ERROR",
        };
    }
};

pub const Integer = struct {
    value: i64,

    pub fn format(self: Integer, writer: anytype) !void {
        try writer.print("{d}", .{self.value});
    }
};

pub const Boolean = struct {
    value: bool,

    pub fn format(self: Boolean, writer: anytype) !void {
        try writer.writeAll(if (self.value) "true" else "false");
    }
};

pub const ReturnValue = struct {
    value: *const Object,

    pub fn format(self: ReturnValue, writer: anytype) !void {
        try writer.print("{f}", .{self.value});
    }
};

pub const Null = struct {
    pub fn format(self: Null, writer: anytype) !void {
        _ = self;
        try writer.writeAll("null");
    }
};

pub const Error = struct {
    message: []const u8,

    pub fn format(self: Error, writer: anytype) !void {
        try writer.print("ERROR: {s}", .{self.message});
    }
};

pub const TRUE = Object{ .boolean = Boolean{ .value = true } };
pub const FALSE = Object{ .boolean = Boolean{ .value = false } };
pub const NULL = Object{ .null = Null{} };
