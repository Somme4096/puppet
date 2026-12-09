const std = @import("std");
const prop = @import("prop");

pub fn Batcher(comptime T: type) type {
    return struct {
        const Self = @This();

        max_wait_ms: u64,
        max_items: usize,
        items: std.ArrayList(T) = .empty,
        deadline_ms: u64 = 0,
        timer_active: bool = false,
        closed: bool = false,

        pub fn init(max_wait_ms: u64, max_items: usize) !Self {
            if (max_items < 1) return error.InvalidBatchMaxItems;
            return .{
                .max_wait_ms = max_wait_ms,
                .max_items = max_items,
            };
        }

        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            self.items.deinit(gpa);
        }

        pub fn pendingCount(self: *const Self) usize {
            return self.items.items.len;
        }

        pub fn isClosed(self: *const Self) bool {
            return self.closed;
        }

        pub fn push(self: *Self, gpa: std.mem.Allocator, item: T, now_ms: u64, out_batch: *std.ArrayList(T)) !bool {
            if (self.closed) return false;
            var flushed = false;
            if (self.items.items.len > 0 and now_ms >= self.deadline_ms) {
                flushed = (try self.flush(gpa, out_batch)) > 0;
            }
            try self.items.append(gpa, item);
            if (self.items.items.len >= self.max_items) {
                if ((try self.flush(gpa, out_batch)) > 0) flushed = true;
                return flushed;
            }
            if (self.items.items.len == 1) {
                self.deadline_ms = now_ms +| self.max_wait_ms;
                self.timer_active = true;
            }
            return flushed;
        }

        pub fn tick(self: *Self, gpa: std.mem.Allocator, now_ms: u64, out_batch: *std.ArrayList(T)) !bool {
            if (self.items.items.len == 0) return false;
            if (now_ms < self.deadline_ms) return false;
            return (try self.flush(gpa, out_batch)) > 0;
        }

        pub fn flush(self: *Self, gpa: std.mem.Allocator, out_batch: *std.ArrayList(T)) !usize {
            self.timer_active = false;
            const count = self.items.items.len;
            if (count == 0) return 0;
            try out_batch.appendSlice(gpa, self.items.items);
            self.items.clearRetainingCapacity();
            return count;
        }

        pub fn close(self: *Self, gpa: std.mem.Allocator, out_batch: *std.ArrayList(T)) !usize {
            self.closed = true;
            return self.flush(gpa, out_batch);
        }
    };
}

pub const Cooldown = struct {
    window_ms: u64,
    acquired_at: std.StringHashMapUnmanaged(u64) = .empty,

    pub fn init(window_ms: u64) Cooldown {
        return .{ .window_ms = window_ms };
    }

    pub fn deinit(self: *Cooldown, gpa: std.mem.Allocator) void {
        var it = self.acquired_at.keyIterator();
        while (it.next()) |key_ptr| {
            gpa.free(key_ptr.*);
        }
        self.acquired_at.deinit(gpa);
    }

    pub fn tryAcquire(self: *Cooldown, gpa: std.mem.Allocator, key: []const u8, now_ms: u64) !bool {
        if (self.acquired_at.getPtr(key)) |last_ptr| {
            if (now_ms < last_ptr.*) return false;
            if (now_ms - last_ptr.* < self.window_ms) return false;
            last_ptr.* = now_ms;
            return true;
        }
        const owned = try gpa.dupe(u8, key);
        errdefer gpa.free(owned);
        try self.acquired_at.put(gpa, owned, now_ms);
        return true;
    }

    pub fn resetKey(self: *Cooldown, gpa: std.mem.Allocator, key: []const u8) void {
        if (self.acquired_at.fetchRemove(key)) |kv| {
            gpa.free(kv.key);
        }
    }
};

pub fn Latest(comptime T: type) type {
    return struct {
        const Self = @This();

        pub const RunToken = struct {
            value: T,
            generation: u64,
        };

        pub const PushResult = union(enum) {
            ignored_closed,
            deduped,
            debouncing,
            start: RunToken,
        };

        debounce_ms: u64,
        key_fn: *const fn (T) u64,
        has_last_key: bool = false,
        last_key: u64 = 0,
        pending_value: ?T = null,
        pending_ready_at_ms: u64 = 0,
        active_generation: u64 = 0,
        active_running: bool = false,
        closed: bool = false,

        pub fn init(debounce_ms: u64, key_fn: *const fn (T) u64) Self {
            return .{
                .debounce_ms = debounce_ms,
                .key_fn = key_fn,
            };
        }

        pub fn push(self: *Self, value: T, now_ms: u64) PushResult {
            if (self.closed) return .ignored_closed;
            const next_key = self.key_fn(value);
            if (self.has_last_key and next_key == self.last_key) return .deduped;

            self.last_key = next_key;
            self.has_last_key = true;
            if (self.active_running) {
                self.active_generation += 1;
                self.active_running = false;
            }

            if (self.debounce_ms > 0) {
                self.pending_value = value;
                self.pending_ready_at_ms = now_ms +| self.debounce_ms;
                return .debouncing;
            }

            self.pending_value = null;
            self.active_generation += 1;
            self.active_running = true;
            return .{ .start = .{ .value = value, .generation = self.active_generation } };
        }

        pub fn pollReady(self: *Self, now_ms: u64) ?RunToken {
            if (self.closed) return null;
            const value = self.pending_value orelse return null;
            if (now_ms < self.pending_ready_at_ms) return null;
            self.pending_value = null;
            self.active_generation += 1;
            self.active_running = true;
            return .{ .value = value, .generation = self.active_generation };
        }

        pub fn complete(self: *Self, generation: u64) void {
            if (generation == self.active_generation) {
                self.active_running = false;
            }
        }

        pub fn isSuperseded(self: *const Self, generation: u64) bool {
            return self.closed or generation != self.active_generation;
        }

        pub fn cancelPending(self: *Self) void {
            if (self.pending_value == null or self.active_running) return;
            self.pending_value = null;
            self.has_last_key = false;
        }

        pub fn isIdle(self: *const Self) bool {
            return self.pending_value == null and !self.active_running;
        }

        pub fn close(self: *Self) void {
            if (self.closed) return;
            self.closed = true;
            self.pending_value = null;
            self.active_running = false;
            self.active_generation += 1;
        }
    };
}

pub fn BoundedQueue(comptime T: type) type {
    return struct {
        const Self = @This();

        pub const DropPolicy = enum {
            drop_oldest,
            reject_newest,
        };

        items: std.ArrayList(T) = .empty,
        head: usize = 0,
        max_len: usize,
        policy: DropPolicy,
        draining: bool = false,
        dropped_count: usize = 0,

        pub fn init(max_len: usize, policy: DropPolicy) Self {
            return .{
                .max_len = @max(@as(usize, 1), max_len),
                .policy = policy,
            };
        }

        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            self.items.deinit(gpa);
        }

        pub fn len(self: *const Self) usize {
            return self.items.items.len - self.head;
        }

        pub fn enqueue(self: *Self, gpa: std.mem.Allocator, item: T) !bool {
            if (self.len() >= self.max_len) {
                switch (self.policy) {
                    .reject_newest => {
                        self.dropped_count += 1;
                        return false;
                    },
                    .drop_oldest => {
                        _ = self.dequeue();
                        self.dropped_count += 1;
                    },
                }
            }
            try self.items.append(gpa, item);
            return true;
        }

        pub fn dequeue(self: *Self) ?T {
            if (self.head >= self.items.items.len) return null;
            const item = self.items.items[self.head];
            self.head += 1;
            self.maybeCompact();
            return item;
        }

        pub fn peek(self: *const Self) ?T {
            if (self.head >= self.items.items.len) return null;
            return self.items.items[self.head];
        }

        pub fn clear(self: *Self) void {
            self.items.clearRetainingCapacity();
            self.head = 0;
        }

        pub fn beginDrain(self: *Self) bool {
            if (self.draining) return false;
            self.draining = true;
            return true;
        }

        pub fn endDrain(self: *Self) void {
            self.draining = false;
        }

        fn maybeCompact(self: *Self) void {
            if (self.head == self.items.items.len) {
                self.items.clearRetainingCapacity();
                self.head = 0;
                return;
            }
            if (self.head >= 64 and self.head * 2 >= self.items.items.len) {
                const remaining = self.items.items.len - self.head;
                for (0..remaining) |idx| {
                    self.items.items[idx] = self.items.items[self.head + idx];
                }
                self.items.shrinkRetainingCapacity(remaining);
                self.head = 0;
            }
        }
    };
}

pub const SequenceTracker = struct {
    next_seq: u64,
    ahead: std.AutoHashMapUnmanaged(u64, void) = .empty,

    pub fn init(first_seq: u64) SequenceTracker {
        return .{ .next_seq = first_seq };
    }

    pub fn deinit(self: *SequenceTracker, gpa: std.mem.Allocator) void {
        self.ahead.deinit(gpa);
    }

    pub fn nextSeq(self: *const SequenceTracker) u64 {
        return self.next_seq;
    }

    pub fn unbrokenPrefixEnd(self: *const SequenceTracker) ?u64 {
        if (self.next_seq == 0) return null;
        return self.next_seq - 1;
    }

    pub fn accept(self: *SequenceTracker, gpa: std.mem.Allocator, seq: u64) !bool {
        if (seq < self.next_seq or self.ahead.contains(seq)) return false;
        try self.ahead.put(gpa, seq, {});
        while (self.ahead.remove(self.next_seq)) {
            self.next_seq += 1;
        }
        return true;
    }
};

pub fn RetentionBuffer(comptime T: type) type {
    return struct {
        const Self = @This();
        const compact_after: usize = 1024;

        pub const Entry = struct {
            item: T,
            bytes: usize,
            observed_at_ms: u64,
        };

        entries: std.ArrayList(Entry) = .empty,
        head: usize = 0,
        total_bytes: usize = 0,
        max_bytes: usize,
        max_age_ms: u64,

        pub fn init(max_bytes: usize, max_age_ms: u64) Self {
            return .{
                .max_bytes = max_bytes,
                .max_age_ms = max_age_ms,
            };
        }

        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            self.entries.deinit(gpa);
        }

        pub fn len(self: *const Self) usize {
            return self.entries.items.len - self.head;
        }

        pub fn bytes(self: *const Self) usize {
            return self.total_bytes;
        }

        pub fn at(self: *const Self, index: usize) T {
            return self.entries.items[self.head + index].item;
        }

        pub fn clear(self: *Self) void {
            self.entries.clearRetainingCapacity();
            self.head = 0;
            self.total_bytes = 0;
        }

        pub fn push(
            self: *Self,
            gpa: std.mem.Allocator,
            item: T,
            item_bytes: usize,
            observed_at_ms: u64,
            evicted_out: ?*std.ArrayList(T),
        ) !void {
            try self.entries.append(gpa, .{
                .item = item,
                .bytes = item_bytes,
                .observed_at_ms = observed_at_ms,
            });
            self.total_bytes += item_bytes;
            _ = try self.evictWhile(gpa, null, evicted_out);
        }

        pub fn evict(self: *Self, gpa: std.mem.Allocator, now_ms: u64, evicted_out: ?*std.ArrayList(T)) !usize {
            return self.evictWhile(gpa, now_ms, evicted_out);
        }

        fn evictWhile(self: *Self, gpa: std.mem.Allocator, now_ms: ?u64, evicted_out: ?*std.ArrayList(T)) !usize {
            var dropped: usize = 0;
            while (self.head < self.entries.items.len) {
                const entry = self.entries.items[self.head];
                const too_old = if (now_ms) |now|
                    now > entry.observed_at_ms and (now - entry.observed_at_ms) > self.max_age_ms
                else
                    false;
                const over_bytes = self.total_bytes > self.max_bytes;
                if (!too_old and !over_bytes) break;

                self.total_bytes -= entry.bytes;
                if (evicted_out) |out| {
                    try out.append(gpa, entry.item);
                }
                self.head += 1;
                dropped += 1;
            }

            if (dropped > 0 and self.head >= compact_after and self.head * 2 >= self.entries.items.len) {
                const remaining = self.entries.items.len - self.head;
                for (0..remaining) |idx| {
                    self.entries.items[idx] = self.entries.items[self.head + idx];
                }
                self.entries.shrinkRetainingCapacity(remaining);
                self.head = 0;
            }
            return dropped;
        }
    };
}

pub const Watermark = struct {
    allowed_lateness_ms: i64,
    newest_time_ms: ?i64 = null,

    pub const Observation = struct {
        late: bool,
    };

    pub fn init(allowed_lateness_ms: i64) Watermark {
        return .{ .allowed_lateness_ms = @max(@as(i64, 0), allowed_lateness_ms) };
    }

    pub fn newest(self: *const Watermark) ?i64 {
        return self.newest_time_ms;
    }

    pub fn observe(self: *Watermark, time_ms: i64) Observation {
        const late = if (self.newest_time_ms) |newest_val|
            @as(i128, time_ms) < @as(i128, newest_val) - @as(i128, self.allowed_lateness_ms)
        else
            false;
        self.newest_time_ms = if (self.newest_time_ms) |newest_val| @max(newest_val, time_ms) else time_ms;
        return .{ .late = late };
    }
};

fn u32Key(value: u32) u64 {
    return value;
}

test "batcher respects max_items, max_wait_ms, and close invariants" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const max_items: usize = smith.valueRangeAtMost(u8, 1, 8);
            const max_wait: u64 = smith.valueRangeAtMost(u8, 5, 50);
            var batcher = try Batcher(u16).init(max_wait, max_items);
            defer batcher.deinit(gpa);

            var out: std.ArrayList(u16) = .empty;
            defer out.deinit(gpa);

            const count: usize = smith.valueRangeAtMost(u8, 1, 20);
            var now: u64 = 100;
            for (0..count) |i| {
                now += smith.valueRangeAtMost(u8, 0, 12);
                _ = try batcher.push(gpa, @intCast(i), now, &out);
                try std.testing.expect(batcher.pendingCount() < max_items);
            }
            _ = try batcher.close(gpa, &out);
            try std.testing.expectEqual(count, out.items.len);
            try std.testing.expectEqual(@as(usize, 0), batcher.pendingCount());
            try std.testing.expect(!try batcher.push(gpa, 999, now + 100, &out));
        }
    }.property, .{});
}

test "sequence tracker accepts out-of-order sequences exactly once" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const n: usize = smith.valueRangeAtMost(u8, 1, 16);
            var tracker = SequenceTracker.init(0);
            defer tracker.deinit(gpa);

            var order: [16]u64 = undefined;
            for (0..n) |i| order[i] = @intCast(i);
            for (0..n) |i| {
                const j: usize = smith.valueRangeAtMost(u8, @intCast(i), @intCast(n - 1));
                const tmp = order[i];
                order[i] = order[j];
                order[j] = tmp;
            }

            for (0..n) |i| {
                const seq = order[i];
                try std.testing.expect(try tracker.accept(gpa, seq));
                try std.testing.expect(!try tracker.accept(gpa, seq));
            }
            try std.testing.expectEqual(@as(u64, @intCast(n)), tracker.nextSeq());
        }
    }.property, .{});
}

test "retention buffer enforces byte and age limits while bounded queue preserves capacity" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            const max_bytes: usize = smith.valueRangeAtMost(u16, 20, 80);
            var buf = RetentionBuffer(u32).init(max_bytes, 50);
            defer buf.deinit(gpa);
            var evicted: std.ArrayList(u32) = .empty;
            defer evicted.deinit(gpa);

            var t: u64 = 10;
            for (0..12) |i| {
                t += 10;
                const sz: usize = smith.valueRangeAtMost(u8, 1, 20);
                try buf.push(gpa, @intCast(i), sz, t, &evicted);
                try std.testing.expect(buf.bytes() <= max_bytes);
            }
            _ = try buf.evict(gpa, t + 100, &evicted);
            try std.testing.expectEqual(@as(usize, 0), buf.len());
            try std.testing.expectEqual(@as(usize, 0), buf.bytes());

            var q = BoundedQueue(u8).init(4, .drop_oldest);
            defer q.deinit(gpa);
            for (0..10) |i| {
                try std.testing.expect(try q.enqueue(gpa, @intCast(i)));
                try std.testing.expect(q.len() <= 4);
            }
            try std.testing.expectEqual(@as(?u8, 6), q.dequeue());
        }
    }.property, .{});
}

test "cooldown, latest, and watermark uphold window, dedup, and lateness invariants" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var cd = Cooldown.init(20);
            defer cd.deinit(gpa);
            try std.testing.expect(try cd.tryAcquire(gpa, "evt", 100));
            try std.testing.expect(!try cd.tryAcquire(gpa, "evt", 119));
            try std.testing.expect(try cd.tryAcquire(gpa, "evt", 120));

            var latest = Latest(u32).init(15, u32Key);
            const first = latest.push(7, 10);
            try std.testing.expect(first == .debouncing);
            try std.testing.expect(latest.push(7, 12) == .deduped);
            try std.testing.expect(latest.pollReady(20) == null);
            const tok = latest.pollReady(25).?;
            try std.testing.expectEqual(@as(u32, 7), tok.value);
            _ = latest.push(8, 30);
            try std.testing.expect(latest.isSuperseded(tok.generation));

            const lateness = smith.valueRangeAtMost(i64, 0, 50);
            var wm = Watermark.init(lateness);
            try std.testing.expect(!wm.observe(100).late);
            try std.testing.expectEqual(@as(?i64, 100), wm.newest());
            try std.testing.expect(wm.observe(100 - lateness - 1).late);
            try std.testing.expect(!wm.observe(100 - lateness).late);
        }
    }.property, .{});
}
