const rl = @import("raylib");
const std = @import("std");

/// This imports the separate module containing `root.zig`. Take a look in `build.zig` for details.
const lib = @import("music_fighting_game_lib");

const ChunkType = enum(u32) {
    HEADER = std.mem.bytesToValue(u32, "MThd"),
    TRACK = std.mem.bytesToValue(u32, "MTrk"),
    _,
};

const ChunkDesc = struct {
    chunk_type: ChunkType,
    length: u32,
};

const Format = enum(u16) {
    SINGLE_TRACK = 0,
    MULTI_TRACK = 1,
    SINGLE_TRACK_SEQUENCE = 2,
    _,
};

const Division = packed union {
    ticks_per_quarter_note: u16,
    time_code: packed struct {
        neg_smpte: i8,
        ticks_per_frame: u8,
    },
};

const Header = packed struct {
    format: Format,
    number_of_tracks: u16,
    division: Division,

    pub fn from_bytes(bytes: []const u8) Header {
        var header: Header = std.mem.bytesToValue(Header, bytes);
        header.number_of_tracks = std.mem.bigToNative(u16, header.number_of_tracks);
        header.format = @enumFromInt(std.mem.bigToNative(u16, @intFromEnum(header.format)));
        if ((header.division.time_code.neg_smpte >> 7) == 0) {
            header.division.ticks_per_quarter_note = std.mem.bigToNative(u16, header.division.ticks_per_quarter_note);
        } else {}
        return header;
    }
};

const MidiData = struct {
    raw_data: []const u8,
    tempo: i32 = 120 * 60 * 1000, // uS per quarter note
    division: i32, // ticks per quarter note
    tracks: [2][]const u8,
    num_tracks: usize,

    pub fn ticks_to_seconds(self: *MidiData, ticks: u32) f32 {
        const micro_seconds: f32 = @floatFromInt(ticks * (self.tempo / self.division));
        return micro_seconds / 1000.0;
    }

    pub fn parse_file(comptime name: []const u8) MidiData {
        var data: MidiData = .{ .raw_data = @embedFile(name), .tracks = undefined, .num_tracks = 0, .division = 0 };
        var cursor: u32 = 0;
        var current_track: u32 = 0;
        while (cursor < data.raw_data.len) {
            var chunk_description = std.mem.bytesToValue(ChunkDesc, data.raw_data[cursor..(cursor + @sizeOf(ChunkDesc))]);
            chunk_description.length = std.mem.bigToNative(u32, chunk_description.length);
            switch (chunk_description.chunk_type) {
                ChunkType.HEADER => {
                    const header = Header.from_bytes(data.raw_data[(cursor + 8)..(cursor + 8 + 6)]);
                    data.num_tracks = header.number_of_tracks;
                    switch (header.division.ticks_per_quarter_note >> 15) {
                        0 => {
                            data.division = header.division.ticks_per_quarter_note;
                        },
                        1 => {
                            @panic("We don't support time-code-based time.");
                        },
                        else => unreachable,
                    }
                },
                ChunkType.TRACK => {
                    data.tracks[current_track] = data.raw_data[(cursor + 8) .. cursor + 8 + chunk_description.length];
                    current_track += 1;
                },
                else => {
                    @panic("Encountered unknown chunk type");
                },
            }
            cursor += @sizeOf(ChunkDesc) + chunk_description.length;
        }
        return data;
    }
};

pub fn draw_file_graph(midi: *const MidiData, graph_height: f32, width: f32) !void {
    var current_track: i32 = -1;
    var track_end: i32 = -1;
    const scale: f32 = @as(f32, @floatFromInt(midi.raw_data.len)) / width;
    for (midi.raw_data, 0..) |*b, i| {
        var color: rl.Color = .{ .r = 48, .g = 55, .b = 50, .a = 255 };
        const norm = @as(f32, @floatFromInt(b.*)) / 255.0;
        const height = norm * graph_height;
        if (current_track < (midi.num_tracks - 1) and @as(*const u8, @ptrCast(midi.tracks[@intCast(current_track + 1)])) == b) {
            current_track += 1;
            track_end = @intCast(i + midi.tracks[@intCast(current_track)].len);
        }
        if (current_track >= 0 and i < track_end) {
            const col_balance: u8 = @intFromFloat(255.0 * ((@as(f32, @floatFromInt(current_track + 1))) / @as(f32, @floatFromInt(midi.num_tracks))));
            switch (current_track) {
                0 => {
                    color.r = col_balance;
                },
                1 => {
                    color.g = col_balance;
                },
                else => {
                    color = .white;
                },
            }
        }
        color.a = @as(u8, @intFromFloat(norm * 128)) + 127;
        rl.drawRectangleRec(
            .{ .x = @as(f32, @floatFromInt(i)) / scale, .y = -height, .width = 1 / scale, .height = height },
            color,
        );
    }
}

const MidiEvent = union(enum) {
    note_off: struct {
        note: u8,
        vel: u8,
    },
    note_on: struct {
        note: u8,
        vel: u8,
    },
    control_change: struct {
        control: u8,
        vel: u8,
    },
    unknown: void,
};

const TrackParseState = union(enum) {
    reading_delta: u128,
    reading_data_len: u128,
    reading_status_byte: void,
    reading_meta_type: void,
    reading_midi_data: u128,
    reading_exclusive: void,
    err: void,
};

pub fn draw_track_graph(track: []const u8, graph_height: f32, width: f32, total_ticks: u128) !u128 {
    const scale: f32 = @as(f32, @floatFromInt(total_ticks)) / width;
    var idx: usize = 0;
    var parsed_state = TrackParseState{ .reading_delta = 0 };
    var current_ticks: u128 = 0;
    const border_width = 0.2;
    rl.drawRectangleLinesEx(.{
        .x = -border_width,
        .y = -graph_height - border_width,
        .width = width + border_width * 2,
        .height = graph_height + border_width * 2,
    }, border_width, .white);
    var last_message_len: u128 = 0;
    var event = MidiEvent{ .unknown = undefined };
    var waiting: bool = true;
    var pressed_notes = [_]u128{0} ** 128;
    outer_loop: while (idx < track.len) {
        var color: rl.Color = .{ .r = 48, .g = 55, .b = 50, .a = 255 };
        const byte = track[idx];
        switch (parsed_state) {
            .reading_delta, .reading_data_len => |*delta| {
                delta.* <<= 8;
                delta.* += byte & 0x7f;
                if (byte >> 7 == 0) {
                    switch (parsed_state) {
                        .reading_delta => {
                            current_ticks += delta.*;
                            parsed_state = .{ .reading_status_byte = undefined };
                        },
                        .reading_data_len => {
                            parsed_state = .{ .reading_midi_data = delta.* };
                        },
                        else => unreachable,
                    }
                }
            },
            .reading_status_byte => {
                const first_four_bits = byte >> 4;
                switch (first_four_bits) {
                    0b1000 => {
                        last_message_len = 2;
                        waiting = true;
                        event = .{ .note_off = .{ .note = track[idx + 1], .vel = track[idx + 2] } };
                        parsed_state = .{ .reading_midi_data = 2 };
                    },
                    0b1001 => {
                        last_message_len = 2;
                        waiting = true;
                        event = .{ .note_on = .{ .note = track[idx + 1], .vel = track[idx + 2] } };
                        parsed_state = .{ .reading_midi_data = 2 };
                    },
                    0b1011 => {
                        last_message_len = 2;
                        waiting = true;
                        event = .{ .control_change = .{ .control = track[idx + 1], .vel = track[idx + 2] } };
                        parsed_state = .{ .reading_midi_data = 2 };
                    },
                    0b1010, 0b1110 => {
                        last_message_len = 2;
                        parsed_state = .{ .reading_midi_data = 2 };
                    },
                    0b1100, 0b1101 => {
                        last_message_len = 1;
                        parsed_state = .{ .reading_midi_data = 1 };
                    },
                    0b1111 => {
                        switch (byte & 0b1111) {
                            0b0000, 0b0111 => {
                                parsed_state = .{ .reading_data_len = undefined };
                            },
                            0b1111 => {
                                parsed_state = .{ .reading_meta_type = undefined };
                            },
                            else => {
                                parsed_state = .{ .err = undefined };
                            },
                        }
                    },
                    else => {
                        waiting = true;
                        parsed_state = .{ .reading_midi_data = last_message_len };
                        continue :outer_loop;
                    },
                }
            },
            .reading_midi_data => {
                if (waiting) {
                    switch (event) {
                        .note_on => {
                            event = .{ .note_on = .{ .note = track[idx], .vel = track[idx + 1] } };
                        },
                        .note_off => {
                            event = .{ .note_off = .{ .note = track[idx], .vel = track[idx + 1] } };
                        },
                        .control_change => {
                            event = .{ .control_change = .{ .control = track[idx], .vel = track[idx + 1] } };
                        },
                        .unknown => {},
                    }
                }
                parsed_state.reading_midi_data -= 1;
                if (parsed_state.reading_midi_data == 0) {
                    waiting = false;
                    parsed_state = .{ .reading_delta = 0 };
                }
            },
            .reading_exclusive => {
                if ((byte & 0b1111) == 0b0111)
                    parsed_state = .{ .reading_delta = 0 };
            },
            .reading_meta_type => {
                parsed_state = .{ .reading_data_len = undefined };
            },
            .err => {},
        }
        if (waiting) {
            var note_start: f32 = @floatFromInt(current_ticks);
            waiting = false;
            const note: u8 = note_select: switch (event) {
                .note_on => |n| {
                    pressed_notes[event.note_on.note] = current_ticks;
                    break :note_select n.note;
                },
                .note_off => |n| {
                    color.r = 195;
                    if (pressed_notes[event.note_off.note] != 0)
                        note_start = @floatFromInt(pressed_notes[event.note_off.note]);
                    pressed_notes[event.note_off.note] = 0;
                    break :note_select n.note;
                },
                .control_change => |n| {
                    color.g = 205;
                    if (n.vel == 0) {
                        if (pressed_notes[0] != 0)
                            note_start = @floatFromInt(pressed_notes[0]);
                        pressed_notes[0] = 0;
                    } else {
                        pressed_notes[0] = current_ticks;
                    }
                    break :note_select @as(u8, 2);
                },
                .unknown => {
                    color.a = 0;
                    break :note_select @as(u8, 0);
                },
            };
            const norm = @as(f32, @floatFromInt(note)) / 90.0;
            const height = norm * graph_height;
            rl.drawRectangleRec(
                .{ .x = note_start / scale, .y = -height, .width = ((@as(f32, @floatFromInt(current_ticks)) - note_start) / scale), .height = 0.2 },
                color,
            );
        }
        idx += 1;
    }
    return current_ticks;
}

pub fn main() anyerror!void {
    // Initialization
    //--------------------------------------------------------------------------------------
    const screenWidth = 800;
    const screenHeight = 450;
    const total_height = 20;
    const speed = 50;

    rl.initWindow(screenWidth, screenHeight, "raylib-zig [core] example - basic window");
    rl.setWindowState(rl.ConfigFlags{ .window_resizable = true });
    defer rl.closeWindow(); // Close window and OpenGL context

    rl.setTargetFPS(60); // Set our game to run at 60 frames-per-second
    //--------------------------------------------------------------------------------------

    std.debug.print("Size of division {}\n", .{@bitSizeOf(Division)});
    std.debug.print("Size of header {}\n", .{@bitSizeOf(Header)});
    var camera = rl.Camera2D{
        .target = .init(0, -total_height),
        .offset = .init(screenWidth / 2, 0),
        .rotation = 0,
        .zoom = 1,
    };
    const midi = MidiData.parse_file("./assets/zombie.mid");
    var width: f32 = total_height;
    var progress: f32 = 0;
    var track = midi.tracks[0];
    var track_num: usize = 0;
    var total_ticks: u128 = 0;
    // Main game loop
    while (!rl.windowShouldClose()) { // Detect window close button or ESC key
        // Update
        const render_height: f32 = @floatFromInt(rl.getRenderHeight());
        const render_width: f32 = @floatFromInt(rl.getRenderWidth());
        camera.zoom = render_height / total_height;
        camera.offset = .init(render_width / 2, 0);
        const slow_factor: f32 = if (rl.isKeyDown(.left_shift))
            0.1
        else
            1;
        const scaled_speed = speed * (1 / width) * slow_factor;
        if (rl.isKeyPressed(.space)) {
            track_num = (track_num + 1) % midi.num_tracks;
            track = midi.tracks[track_num];
        }
        if (rl.isKeyDown(.d)) {
            progress += scaled_speed * rl.getFrameTime();
            if (progress > 1) {
                progress = 1;
            }
        }
        if (rl.isKeyDown(.a)) {
            progress -= scaled_speed * rl.getFrameTime();
            if (progress < 0) {
                progress = 0;
            }
        }
        if (rl.isKeyDown(.w)) {
            width *= 1 + 1 * rl.getFrameTime();
            const max_width: f32 = @floatFromInt(track.len);
            if (width > max_width) {
                width = max_width;
            }
        }
        if (rl.isKeyDown(.s)) {
            width /= 1 + 1 * rl.getFrameTime();
            if (width < 10) {
                width = 10;
            }
        }
        camera.target.x = width * progress;

        // Draw
        //----------------------------------------------------------------------------------
        rl.beginDrawing();
        defer rl.endDrawing();

        rl.clearBackground(.{ .r = 28, .g = 35, .b = 30, .a = 255 });
        {
            camera.begin();
            defer camera.end();
            total_ticks = try draw_track_graph(track, total_height, width, total_ticks);
        }

        //----------------------------------------------------------------------------------
    }
}
