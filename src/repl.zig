const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const prompt = ">> ";

pub fn start(stdin: *Io.Reader, stdout: *Io.Writer, allocator: Allocator) !void {
    var input_buf = std.Io.Writer.Allocating.init(allocator);
    defer input_buf.deinit();

    while (true) {
        try stdout.print("{s}", .{prompt});
        try stdout.flush();

        const bytes = try stdin.streamDelimiter(&input_buf.writer, '\n');
        const line = input_buf.written();

        if (std.mem.eql(u8, line, "exit")) {
            try stdout.print("exiting...\n", .{});
            try stdout.flush();
            break;
        }

        if (bytes == 0) {
            continue;
        }

        try stdout.print("Evaluated: '{s}'\n", .{line});
        stdin.toss(1);
    }
}
