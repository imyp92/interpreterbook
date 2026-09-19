const std = @import("std");
const ast = @import("./ast.zig");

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

    pub fn newEnclosedEnvironment(outer: *Environment, allocator: std.mem.Allocator) !*Environment {
        var env = try allocator.create(Environment);
        env.* = Environment.init(allocator);
        env.outer = outer;
        return env;
    }
};

pub const ObjectType = enum {
    integer,
    boolean,
    string,
    return_value,
    null,
    function,
    error_object,
    builtin,
    array,
};

pub const Object = union(ObjectType) {
    integer: Integer,
    boolean: Boolean,
    string: String,
    return_value: ReturnValue,
    null: Null,
    function: Function,
    error_object: Error,
    builtin: Builtin,
    array: Array,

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
            .boolean => "BOOLEAN",
            .string => "STRING",
            .return_value => "RETURN_VALUE",
            .null => "NULL",
            .function => "FUNCTION",
            .error_object => "ERROR",
            .builtin => "BUILTIN",
            .array => "ARRAY",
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

pub const String = struct {
    value: []const u8,

    pub fn format(self: String, writer: anytype) !void {
        try writer.print("{s}", .{self.value});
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

pub const Function = struct {
    parameters: []const ast.Identifier,
    body: *const ast.BlockStatement,
    env: *Environment,

    pub fn format(self: Function, writer: anytype) !void {
        try writer.writeAll("fn(");
        for (self.parameters, 0..) |p, i| {
            if (i > 0) {
                try writer.writeAll(", ");
            }
            try writer.print("{f}", .{p});
        }
        try writer.print(") {{\n{f}\n}}", .{self.body});
    }
};

pub const Error = struct {
    message: []const u8,

    pub fn format(self: Error, writer: anytype) !void {
        try writer.print("ERROR: {s}", .{self.message});
    }
};

pub const BuiltinFn = *const fn (allocator: std.mem.Allocator, args: []const Object) std.mem.Allocator.Error!Object;

pub const Builtin = struct {
    fn_ptr: BuiltinFn,

    pub fn format(self: Builtin, writer: anytype) !void {
        _ = self;
        try writer.writeAll("builtin function");
    }
};

pub const Array = struct {
    elements: []const Object,

    pub fn format(self: Array, writer: anytype) !void {
        try writer.writeAll("[");
        for (self.elements, 0..) |elm, i| {
            if (i > 0) {
                try writer.writeAll(", ");
            }
            try writer.print("{f}", .{elm});
        }
        try writer.writeAll("]");
    }
};

pub const TRUE = Object{ .boolean = Boolean{ .value = true } };
pub const FALSE = Object{ .boolean = Boolean{ .value = false } };
pub const NULL = Object{ .null = Null{} };

