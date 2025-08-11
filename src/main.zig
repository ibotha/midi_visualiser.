const rl = @import("raylib");
const std = @import("std");

/// This imports the separate module containing `root.zig`. Take a look in `build.zig` for details.
const lib = @import("music_fighting_game_lib");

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

    var camera = rl.Camera2D{
        .target = .init(0, -total_height),
        .offset = .init(screenWidth / 2, 0),
        .rotation = 0,
        .zoom = 1,
    };
    const midi: []const u8 = @embedFile("assets/zombie.mid");
    var scale: f32 = 10;
    var progress: f32 = 0;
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
        const scaled_speed = speed * scale * slow_factor / @as(f32, @floatFromInt(midi.len));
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
            scale /= 1 + 1 * rl.getFrameTime();
            if (scale < 1) {
                scale = 1;
            }
        }
        if (rl.isKeyDown(.s)) {
            scale *= 1 + 1 * rl.getFrameTime();
            if (scale > 100) {
                scale = 100;
            }
        }
        camera.target.x = (@as(f32, @floatFromInt(midi.len)) / scale) * progress;

        // Draw
        //----------------------------------------------------------------------------------
        rl.beginDrawing();
        defer rl.endDrawing();

        rl.clearBackground(.{ .r = 28, .g = 35, .b = 30, .a = 255 });
        {
            camera.begin();
            defer camera.end();
            for (midi, 0..) |b, i| {
                const norm = @as(f32, @floatFromInt(b)) / 255.0;
                const height = norm * total_height;
                rl.drawRectangleRec(
                    .{ .x = @as(f32, @floatFromInt(i)) / scale, .y = -height, .width = 1 / scale, .height = height },
                    .{ .a = 255, .r = 255 - b, .g = 230, .b = 235 },
                );
            }
        }
        //rl.drawText("Hello there", 190, 200, 20, .light_gray);
        //----------------------------------------------------------------------------------
    }
}
