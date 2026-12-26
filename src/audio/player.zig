const std = @import("std");
const prop = @import("prop");
const core = @import("../core/mod.zig");
const lipsync = @import("../lipsync/mod.zig");
const pcm = @import("pcm.zig");

pub const StartedClip = struct {
    sample_rate: u32,
    samples: []const f32,
};

pub const PlaybackStep = struct {
    vowels: core.avatar.VowelWeights = .{},
    speaking: bool = false,
    volume: f32 = 0.0,
};

pub const QueuedClip = struct {
    audio: pcm.DecodedAudio,
    submitted_to_device: bool = false,
};

pub const PlaybackTimeline = struct {
    queue: std.ArrayList(QueuedClip) = .empty,
    cursor_samples: f64 = 0.0,
    started_front: bool = false,
    pending_notify: bool = false,
    driver: lipsync.vowel_driver.VowelDriver = .{},

    pub fn fromMotionSettings(motion: core.settings.MotionSettings) PlaybackTimeline {
        return .{
            .driver = lipsync.vowel_driver.VowelDriver.fromMotionSettings(motion),
        };
    }

    pub fn deinit(self: *PlaybackTimeline, gpa: std.mem.Allocator) void {
        self.clear(gpa);
        self.queue.deinit(gpa);
    }

    pub fn applyMotionSettings(self: *PlaybackTimeline, motion: core.settings.MotionSettings) void {
        self.driver.config.cap = core.avatar.clampRange(motion.lipsync_cap, 0.0, 1.0);
        self.driver.config.volume_scale = core.avatar.clampRange(motion.lipsync_gain, 0.0, 3.0);
    }

    pub fn clear(self: *PlaybackTimeline, gpa: std.mem.Allocator) void {
        for (self.queue.items) |*item| {
            item.audio.deinit(gpa);
        }
        self.queue.clearRetainingCapacity();
        self.cursor_samples = 0.0;
        self.started_front = false;
        self.pending_notify = false;
        self.driver.reset();
    }

    pub fn enqueueClip(self: *PlaybackTimeline, gpa: std.mem.Allocator, clip_in: pcm.DecodedAudio) !void {
        var clip = clip_in;
        if (clip.samples.len == 0 or clip.sample_rate == 0) {
            clip.deinit(gpa);
            return;
        }
        const was_empty = self.queue.items.len == 0;
        errdefer clip.deinit(gpa);
        try self.queue.append(gpa, .{ .audio = clip });
        if (was_empty) {
            self.cursor_samples = 0.0;
            self.started_front = true;
            self.pending_notify = true;
        }
    }

    pub fn takeNewlyStartedClip(self: *PlaybackTimeline) ?StartedClip {
        if (!self.pending_notify or self.queue.items.len == 0) return null;
        self.pending_notify = false;
        const front = &self.queue.items[0];
        front.submitted_to_device = true;
        return .{
            .sample_rate = front.audio.sample_rate,
            .samples = front.audio.samples,
        };
    }

    pub fn takeNextDeviceClip(self: *PlaybackTimeline, active_device_rate: u32) ?StartedClip {
        if (self.queue.items.len == 0) return null;
        const target_rate = if (active_device_rate != 0 and self.queue.items[0].submitted_to_device)
            active_device_rate
        else
            self.queue.items[0].audio.sample_rate;

        for (self.queue.items, 0..) |*item, idx| {
            if (idx > 0 and item.audio.sample_rate != target_rate) break;
            if (!item.submitted_to_device) {
                item.submitted_to_device = true;
                if (idx == 0) self.pending_notify = false;
                return .{
                    .sample_rate = item.audio.sample_rate,
                    .samples = item.audio.samples,
                };
            }
        }
        return null;
    }

    pub fn queuedCount(self: *const PlaybackTimeline) usize {
        return self.queue.items.len;
    }

    pub fn isActive(self: *const PlaybackTimeline) bool {
        if (self.queue.items.len > 0) return true;
        return self.driver.mouthOpen() > 0.005 or self.driver.currentWeights().maxWeight() > 0.0;
    }

    pub fn step(self: *PlaybackTimeline, gpa: std.mem.Allocator, delta_seconds: f32) PlaybackStep {
        const raw_dt = if (std.math.isFinite(delta_seconds) and delta_seconds > 0.0)
            delta_seconds
        else
            0.0;
        const smooth_dt = @min(raw_dt, 0.25);

        if (self.queue.items.len == 0) {
            const w = self.driver.update(.{}, smooth_dt);
            return .{
                .vowels = w,
                .speaking = w.maxWeight() > 0.0 or self.driver.mouthOpen() > 0.005,
                .volume = 0.0,
            };
        }

        if (!self.started_front) {
            self.cursor_samples = 0.0;
            self.started_front = true;
            self.pending_notify = !self.queue.items[0].submitted_to_device;
        }

        const front = &self.queue.items[0].audio;
        const sample_rate = @max(@as(u32, 8000), front.sample_rate);
        const start_idx: usize = @intFromFloat(@max(0.0, @floor(self.cursor_samples)));
        const win_len: usize = @max(@as(usize, 128), @min(@as(usize, 1024), sample_rate / 40));

        var frame: lipsync.vowel_driver.LipSyncFrame = .{};
        if (start_idx < front.samples.len) {
            const end_idx = @min(front.samples.len, start_idx + win_len);
            const slice = front.samples[start_idx..end_idx];
            const feats = pcm.extractFrameFeatures(slice, sample_rate);
            frame = .{
                .volume = feats.volume,
                .weights = .{
                    .a = feats.raw_visemes.a,
                    .e = feats.raw_visemes.e,
                    .i = feats.raw_visemes.i,
                    .o = feats.raw_visemes.o,
                    .u = feats.raw_visemes.u,
                    .s = feats.raw_visemes.s,
                },
            };
        }

        const vowels = self.driver.update(frame, smooth_dt);

        var rem_sec: f64 = @as(f64, raw_dt);
        while (rem_sec > 0.0 and self.queue.items.len > 0) {
            const cur_front = &self.queue.items[0].audio;
            const cur_sr: f64 = @floatFromInt(@max(@as(u32, 8000), cur_front.sample_rate));
            const cur_len: f64 = @floatFromInt(cur_front.samples.len);
            const rem_in_clip = @max(0.0, cur_len - self.cursor_samples);
            const advance_samples = rem_sec * cur_sr;
            if (advance_samples < rem_in_clip) {
                self.cursor_samples += advance_samples;
                rem_sec = 0.0;
            } else {
                rem_sec -= rem_in_clip / cur_sr;
                var finished = self.queue.orderedRemove(0);
                finished.audio.deinit(gpa);
                self.cursor_samples = 0.0;
                if (self.queue.items.len > 0) {
                    self.started_front = true;
                    self.pending_notify = !self.queue.items[0].submitted_to_device;
                } else {
                    self.started_front = false;
                    self.pending_notify = false;
                }
            }
        }

        return .{
            .vowels = vowels,
            .speaking = self.queue.items.len > 0 or vowels.maxWeight() > 0.0,
            .volume = frame.volume,
        };
    }
};

test "PlaybackTimeline advances audio clips, extracts formant lip-sync vowels, and drains to silence" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const sr: u32 = 16000;
            const n: usize = 3200;
            const samples = try gpa.alloc(f32, n);
            const amp = 0.35 + 0.4 * @as(f32, @floatFromInt(smith.valueRangeAtMost(u8, 0, 100))) / 100.0;
            for (samples, 0..) |*slot, idx| {
                const t = @as(f32, @floatFromInt(idx)) / @as(f32, @floatFromInt(sr));
                slot.* = amp * 0.45 * (@sin(2.0 * std.math.pi * 780.0 * t) + @sin(2.0 * std.math.pi * 1150.0 * t));
            }

            var timeline = PlaybackTimeline.fromMotionSettings(.{});
            defer timeline.deinit(gpa);

            try timeline.enqueueClip(gpa, .{
                .sample_rate = sr,
                .channels = 1,
                .samples = samples,
            });
            try std.testing.expectEqual(@as(usize, 1), timeline.queuedCount());
            const started = timeline.takeNewlyStartedClip() orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(sr, started.sample_rate);
            try std.testing.expect(timeline.takeNewlyStartedClip() == null);

            var peak_a: f32 = 0.0;
            for (0..30) |_| {
                const st = timeline.step(gpa, 0.02);
                peak_a = @max(peak_a, st.vowels.a);
                try std.testing.expect(st.vowels.maxWeight() <= 0.71);
            }
            try std.testing.expect(peak_a > 0.05);

            for (0..40) |_| {
                _ = timeline.step(gpa, 0.05);
            }
            try std.testing.expectEqual(@as(usize, 0), timeline.queuedCount());
            try std.testing.expect(!timeline.isActive());

            const c1 = try gpa.alloc(f32, 1600);
            @memset(c1, 0.2);
            const c2 = try gpa.alloc(f32, 1600);
            @memset(c2, 0.2);
            const c3 = try gpa.alloc(f32, 2400);
            @memset(c3, 0.2);
            try timeline.enqueueClip(gpa, .{ .sample_rate = 16000, .channels = 1, .samples = c1 });
            try timeline.enqueueClip(gpa, .{ .sample_rate = 16000, .channels = 1, .samples = c2 });
            try timeline.enqueueClip(gpa, .{ .sample_rate = 24000, .channels = 1, .samples = c3 });
            try std.testing.expectEqual(@as(u32, 16000), timeline.takeNextDeviceClip(0).?.sample_rate);
            try std.testing.expectEqual(@as(u32, 16000), timeline.takeNextDeviceClip(16000).?.sample_rate);
            try std.testing.expect(timeline.takeNextDeviceClip(16000) == null);
            _ = timeline.step(gpa, 0.25);
            try std.testing.expectEqual(@as(usize, 1), timeline.queuedCount());
            try std.testing.expectApproxEqAbs(@as(f64, 1200.0), timeline.cursor_samples, 1.0);
            try std.testing.expectEqual(@as(u32, 24000), timeline.takeNextDeviceClip(0).?.sample_rate);
        }
    }.property, .{});
}
