# Wassel Zig guest SDK

`src/wassel.zig` implements the synchronous `wassel:guest/guest@0.1.0`
world for wasm32. It exports `application.handle` and binds
`wassel:database/sql@0.1.0`. The Wassel transport component supplies the
WASI HTTP 0.3 interface.

```zig
const wassel = @import("wassel");

comptime {
    wassel.serve(handle);
}

fn handle(req: wassel.Request) !wassel.Response {
    const result = try wassel.query("SELECT $1::text", &.{req.path});
    const rows = switch (result) {
        .rows => |rows| rows,
        .err => return error.Database,
    };
    return wassel.Response.json(req.allocator, .{ .path = rows[0][0] });
}
```

`Request` provides UTF-8 `method`, `path` and `body` slices. Use
`req.allocator` for response data and temporary storage. The SDK reclaims
the entire arena after the caller reads the response. Request data and SQL
rows expire then. Each row is a slice of nullable strings in column order;
SQL NULL maps to `null`. A handler error produces an empty 500 response.

## Build

Tested with Zig 0.17.1. Set `SDK` to this checkout and `SUPPLEMENT_ROOT` to
the article's `supplement` directory. From a directory containing `main.zig`:

```sh
export PATH="$SUPPLEMENT_ROOT/.tools/bin:$PATH"
zig build-exe -target wasm32-freestanding -O ReleaseSmall -fno-entry \
    --export-memory -rdynamic --dep wassel -Mroot=main.zig \
    -Mwassel="$SDK/src/wassel.zig" -femit-bin=core.wasm
wasm-tools component embed --world guest "$SUPPLEMENT_ROOT/wit" core.wasm -o embedded.wasm
wasm-tools component new embedded.wasm -o guest.wasm
wasm-tools component wit guest.wasm
"$SUPPLEMENT_ROOT/link.sh" guest.wasm app.wasm
```

The canonical ABI bindings are handwritten. Keep the import/export names
and record layouts in sync with `guest.wit` and `deps/database.wit`.
