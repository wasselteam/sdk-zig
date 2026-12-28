//! Zig bindings for wassel:guest/guest@0.1.0 (wasm32, UTF-8).
const std = @import("std");

pub const Request = struct {
    /// Valid until the host has consumed the response, including SQL results.
    allocator: std.mem.Allocator,
    method: []const u8,
    path: []const u8,
    body: []const u8,
};

pub const Response = struct {
    status: u16 = 200,
    content_type: []const u8 = "text/plain",
    body: []const u8 = "",

    pub fn json(allocator: std.mem.Allocator, value: anytype) !Response {
        return .{
            .content_type = "application/json",
            .body = try std.json.Stringify.valueAlloc(allocator, value, .{}),
        };
    }
};

pub const Row = []const ?[]const u8;
pub const QueryResult = union(enum) {
    rows: []const Row,
    err: []const u8,
};

/// Bind PostgreSQL text parameters positionally. SQL NULL is distinct from "".
/// All returned slices borrow request memory.
pub fn query(statement: []const u8, params: []const []const u8) !QueryResult {
    const allocator = arena.allocator();
    const args = try allocator.alloc(abi.String, params.len);
    for (args, params) |*arg, text| arg.* = .from(text);

    var result: abi.Result = undefined;
    const sql = abi.String.from(statement);
    const bound = abi.List(abi.String).from(args);
    abi.query(sql.ptr, sql.len, bound.ptr, bound.len, &result);
    if (result.tag != 0) return .{ .err = result.payload.err.slice() };

    const source = result.payload.rows.slice();
    const rows = try allocator.alloc(Row, source.len);
    for (rows, source) |*row, raw| {
        const cells = try allocator.alloc(?[]const u8, raw.len);
        for (cells, raw.slice()) |*cell, value| {
            cell.* = if (value.present != 0) value.text.slice() else null;
        }
        row.* = cells;
    }
    return .{ .rows = rows };
}

/// Call once at comptime. Unhandled application errors become empty HTTP 500s.
pub fn serve(comptime handler: fn (Request) anyerror!Response) void {
    const Adapter = struct {
        var result: abi.Response = undefined;

        fn handle(
            method: [*]allowzero const u8,
            method_len: usize,
            path: [*]allowzero const u8,
            path_len: usize,
            body: [*]allowzero const u8,
            body_len: usize,
        ) callconv(.c) *const abi.Response {
            const response = handler(.{
                .allocator = arena.allocator(),
                .method = abi.String.lift(method, method_len),
                .path = abi.String.lift(path, path_len),
                .body = abi.String.lift(body, body_len),
            }) catch Response{ .status = 500 };
            result = .{
                .status = response.status,
                .content_type = .from(response.content_type),
                .body = .from(response.body),
            };
            return &result;
        }
    };

    const name = "wassel:guest/application@0.1.0#handle";
    @export(&Adapter.handle, .{ .name = name });
    @export(&abi.postReturn, .{ .name = "cabi_post_" ++ name });
    @export(&abi.realloc, .{ .name = "cabi_realloc" });
}

// The synchronous world has one active call per instance. The host can allocate
// input strings before handle and read output strings until post-return.
var arena = std.heap.ArenaAllocator.init(std.heap.wasm_allocator);

const abi = struct {
    fn List(comptime T: type) type {
        return extern struct {
            ptr: [*]allowzero const T,
            len: usize,

            fn from(items: []const T) @This() {
                // Empty Zig slices may point outside linear memory.
                return .{ .ptr = if (items.len == 0) @ptrFromInt(0) else items.ptr, .len = items.len };
            }

            fn lift(ptr: [*]allowzero const T, len: usize) []const T {
                return if (len == 0) &.{} else @ptrCast(ptr[0..len]);
            }

            fn slice(self: @This()) []const T {
                return lift(self.ptr, self.len);
            }
        };
    }

    const String = List(u8);
    const Cell = extern struct { present: u8, text: String };
    const Result = extern struct {
        tag: u8,
        payload: extern union { rows: List(List(Cell)), err: String },
    };
    const Response = extern struct {
        status: u16,
        content_type: String,
        body: String,
    };

    extern "wassel:database/sql@0.1.0" fn query(
        statement: [*]allowzero const u8,
        statement_len: usize,
        params: [*]allowzero const String,
        params_len: usize,
        result: *Result,
    ) void;

    fn realloc(old: usize, old_len: usize, alignment: usize, len: usize) callconv(.c) usize {
        if (len == 0) return alignment;
        const ptr = arena.allocator().rawAlloc(len, .fromByteUnits(alignment), @returnAddress()) orelse @trap();
        if (old_len > 0) {
            const src: [*]const u8 = @ptrFromInt(old);
            @memcpy(ptr, src[0..@min(old_len, len)]);
        }
        return @intFromPtr(ptr);
    }

    fn postReturn(_: *const abi.Response) callconv(.c) void {
        _ = arena.reset(.free_all);
    }
};
