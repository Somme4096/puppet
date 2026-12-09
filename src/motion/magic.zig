const std = @import("std");
const prop = @import("prop");

pub const max_compact_dim: usize = 13;
pub const max_compact_channels: usize = 8;
pub const max_compact_order: usize = 3;
pub const max_compact_states: usize = 3;
pub const max_compact_features: usize = 1 + max_compact_order * max_compact_channels;

const float64_eps: f64 = 2.220446049250313e-16;

pub const MagicError = error{
    InvalidSampleRate,
    InvalidOrder,
    InvalidStateCount,
    InvalidIterationCount,
    EmptySequence,
    InconsistentFrameWidth,
    NoVaryingChannels,
    SequenceTooShort,
    SingularMatrix,
    DimensionMismatch,
    SampleRateMismatch,
    OutOfMemory,
};

pub const Mulberry32 = struct {
    state: u32,

    pub fn init(seed: u32) Mulberry32 {
        return .{ .state = seed };
    }

    pub fn nextU32(self: *Mulberry32) u32 {
        self.state +%= 0x6D2B79F5;
        var value: u32 = self.state;
        value = (value ^ (value >> 15)) *% (value | 1);
        value ^= value +% ((value ^ (value >> 7)) *% (value | 61));
        return value ^ (value >> 14);
    }

    pub fn nextFloat(self: *Mulberry32) f64 {
        return @as(f64, @floatFromInt(self.nextU32())) / 4294967296.0;
    }

    pub fn nextF32(self: *Mulberry32) f32 {
        return @floatCast(self.nextFloat());
    }
};

pub const NormalRandom = struct {
    spare: ?f64 = null,

    pub fn next(self: *NormalRandom, prng: *Mulberry32) f64 {
        if (self.spare) |value| {
            self.spare = null;
            return value;
        }
        const u = @max(float64_eps, prng.nextFloat());
        const radius = @sqrt(-2.0 * @log(u));
        const angle = 2.0 * std.math.pi * prng.nextFloat();
        self.spare = radius * @sin(angle);
        return radius * @cos(angle);
    }
};

pub fn sampleCategorical(probabilities: []const f64, prng: *Mulberry32) usize {
    if (probabilities.len == 0) return 0;
    const target = prng.nextFloat();
    var cumulative: f64 = 0.0;
    for (probabilities, 0..) |p, idx| {
        cumulative += @max(0.0, p);
        if (target <= cumulative) return idx;
    }
    return probabilities.len - 1;
}

pub fn logSumExp(values: []const f64) f64 {
    if (values.len == 0) return -std.math.inf(f64);
    var maximum = values[0];
    for (values[1..]) |v| {
        if (v > maximum) maximum = v;
    }
    if (!std.math.isFinite(maximum)) return maximum;
    var sum: f64 = 0.0;
    for (values) |v| {
        sum += @exp(v - maximum);
    }
    return maximum + @log(sum);
}

pub fn normalizeProbabilitiesInto(values: []const f64, out: []f64) void {
    var sum: f64 = 0.0;
    for (values) |v| {
        if (std.math.isFinite(v) and v > 0.0) sum += v;
    }
    if (sum <= 0.0) {
        const uniform = 1.0 / @as(f64, @floatFromInt(out.len));
        @memset(out, uniform);
        return;
    }
    for (values, 0..) |v, idx| {
        const clean = if (std.math.isFinite(v) and v > 0.0) v else 0.0;
        out[idx] = clean / sum;
    }
}

pub fn symmetrizeSquare(n: usize, matrix: []f64) void {
    for (0..n) |row| {
        for (0..row) |col| {
            matrix[col * n + row] = matrix[row * n + col];
        }
    }
}

pub fn choleskyInto(n: usize, matrix: []const f64, lower_out: []f64) MagicError!void {
    if (matrix.len != n * n or lower_out.len != n * n) return error.DimensionMismatch;
    @memset(lower_out, 0.0);
    for (0..n) |row| {
        for (0..(row + 1)) |col| {
            var value = matrix[row * n + col];
            for (0..col) |k| {
                value -= lower_out[row * n + k] * lower_out[col * n + k];
            }
            if (row == col) {
                if (!std.math.isFinite(value) or value <= 1e-12) return error.SingularMatrix;
                lower_out[row * n + col] = @sqrt(value);
            } else {
                lower_out[row * n + col] = value / lower_out[col * n + col];
            }
        }
    }
}

pub fn choleskyAlloc(gpa: std.mem.Allocator, n: usize, matrix: []const f64) MagicError![]f64 {
    const lower = try gpa.alloc(f64, n * n);
    errdefer gpa.free(lower);
    try choleskyInto(n, matrix, lower);
    return lower;
}

pub fn solvePositiveDefiniteInto(
    n: usize,
    output_count: usize,
    matrix: []const f64,
    targets: []const f64,
    solution_out: []f64,
    scratch_lower: []f64,
    scratch_inter: []f64,
) MagicError!void {
    if (targets.len != n * output_count or solution_out.len != n * output_count) {
        return error.DimensionMismatch;
    }
    if (scratch_lower.len < n * n or scratch_inter.len < n * output_count) {
        return error.DimensionMismatch;
    }

    const lower = scratch_lower[0 .. n * n];
    const inter = scratch_inter[0 .. n * output_count];
    try choleskyInto(n, matrix, lower);

    for (0..n) |row| {
        for (0..output_count) |out_idx| {
            var value = targets[row * output_count + out_idx];
            for (0..row) |col| {
                value -= lower[row * n + col] * inter[col * output_count + out_idx];
            }
            inter[row * output_count + out_idx] = value / lower[row * n + row];
        }
    }

    if (n == 0) return;
    var row: usize = n - 1;
    while (true) {
        for (0..output_count) |out_idx| {
            var value = inter[row * output_count + out_idx];
            for ((row + 1)..n) |col| {
                value -= lower[col * n + row] * solution_out[col * output_count + out_idx];
            }
            solution_out[row * output_count + out_idx] = value / lower[row * n + row];
        }
        if (row == 0) break;
        row -= 1;
    }
}

pub fn solvePositiveDefiniteAlloc(
    gpa: std.mem.Allocator,
    n: usize,
    output_count: usize,
    matrix: []const f64,
    targets: []const f64,
) MagicError![]f64 {
    const lower = try gpa.alloc(f64, n * n);
    defer gpa.free(lower);
    const inter = try gpa.alloc(f64, n * output_count);
    defer gpa.free(inter);
    const solution = try gpa.alloc(f64, n * output_count);
    errdefer gpa.free(solution);
    try solvePositiveDefiniteInto(n, output_count, matrix, targets, solution, lower, inter);
    return solution;
}

pub fn createAutoregressiveFeatureInto(
    frames: []const []const f64,
    order: usize,
    channel_count: usize,
    end_index: usize,
    feature_out: []f64,
) void {
    feature_out[0] = 1.0;
    var cursor: usize = 1;
    for (1..(order + 1)) |lag| {
        const frame = frames[end_index - lag];
        for (0..channel_count) |ch| {
            feature_out[cursor] = frame[ch];
            cursor += 1;
        }
    }
}

pub fn predictAutoregressiveValuesInto(
    feature_count: usize,
    output_count: usize,
    coefficients: []const f64,
    feature: []const f64,
    prediction_out: []f64,
) void {
    @memset(prediction_out[0..output_count], 0.0);
    for (0..feature_count) |feat_idx| {
        const f_val = feature[feat_idx];
        const row_offset = feat_idx * output_count;
        for (0..output_count) |out_idx| {
            prediction_out[out_idx] += f_val * coefficients[row_offset + out_idx];
        }
    }
}

pub const Channel = struct {
    value_indices: []usize,
    mean: f64,
    scale: f64,
    minimum: f64,
    maximum: f64,
};

fn computeMean(frames: []const []const f64, col: usize) f64 {
    var sum: f64 = 0.0;
    for (frames) |frame| sum += frame[col];
    return sum / @as(f64, @floatFromInt(frames.len));
}

fn computeStdDev(frames: []const []const f64, col: usize, mean_val: f64) f64 {
    var variance: f64 = 0.0;
    for (frames) |frame| {
        const diff = frame[col] - mean_val;
        variance += diff * diff;
    }
    return @sqrt(variance / @as(f64, @floatFromInt(frames.len)));
}

fn tracksMatch(frames: []const []const f64, left: usize, right: usize) bool {
    for (frames) |frame| {
        if (@abs(frame[left] - frame[right]) > 1e-8) return false;
    }
    return true;
}

pub fn createMotionChannelsAlloc(gpa: std.mem.Allocator, frames: []const []const f64) MagicError![]Channel {
    const width = frames[0].len;
    var list: std.ArrayList(Channel) = .empty;
    errdefer {
        for (list.items) |ch| gpa.free(ch.value_indices);
        list.deinit(gpa);
    }

    for (0..width) |value_idx| {
        const avg = computeMean(frames, value_idx);
        const scale = computeStdDev(frames, value_idx, avg);
        if (scale <= 1e-8) continue;

        var matched: ?usize = null;
        for (list.items, 0..) |ch, ch_idx| {
            if (tracksMatch(frames, ch.value_indices[0], value_idx)) {
                matched = ch_idx;
                break;
            }
        }

        if (matched) |ch_idx| {
            const old = list.items[ch_idx].value_indices;
            const grown = try gpa.realloc(old, old.len + 1);
            grown[old.len] = value_idx;
            list.items[ch_idx].value_indices = grown;
            continue;
        }

        var minimum = frames[0][value_idx];
        var maximum = frames[0][value_idx];
        for (frames[1..]) |frame| {
            if (frame[value_idx] < minimum) minimum = frame[value_idx];
            if (frame[value_idx] > maximum) maximum = frame[value_idx];
        }
        const indices = try gpa.alloc(usize, 1);
        indices[0] = value_idx;
        try list.append(gpa, .{
            .value_indices = indices,
            .mean = avg,
            .scale = scale,
            .minimum = minimum,
            .maximum = maximum,
        });
    }

    return list.toOwnedSlice(gpa);
}

pub fn freeMotionChannels(gpa: std.mem.Allocator, channels: []Channel) void {
    for (channels) |ch| gpa.free(ch.value_indices);
    gpa.free(channels);
}

pub fn createBaselineFrameAlloc(gpa: std.mem.Allocator, frames: []const []const f64) MagicError![]f64 {
    const width = frames[0].len;
    const baseline = try gpa.alloc(f64, width);
    for (0..width) |col| {
        baseline[col] = computeMean(frames, col);
    }
    return baseline;
}

pub fn frameFromChannelsInto(
    baseline_frame: []const f64,
    channels: []const Channel,
    values: []const f64,
    frame_out: []f64,
) void {
    @memcpy(frame_out, baseline_frame);
    for (channels, 0..) |ch, ch_idx| {
        const raw = clampF64(ch.mean + values[ch_idx] * ch.scale, ch.minimum, ch.maximum);
        for (ch.value_indices) |val_idx| {
            frame_out[val_idx] = raw;
        }
    }
}

pub fn clampF64(value: f64, lo: f64, hi: f64) f64 {
    if (!std.math.isFinite(value)) return lo;
    return @max(lo, @min(hi, value));
}

pub const CrossfadeCurve = enum {
    smoothstep,
    cosine,
    linear,
};

pub fn crossfadeWeight(progress: f64, curve: CrossfadeCurve) f64 {
    const t = clampF64(progress, 0.0, 1.0);
    return switch (curve) {
        .linear => t,
        .smoothstep => t * t * (3.0 - 2.0 * t),
        .cosine => 0.5 * (1.0 - @cos(std.math.pi * t)),
    };
}

pub fn blendValues(
    from: []const f64,
    to: []const f64,
    progress: f64,
    curve: CrossfadeCurve,
    out: []f64,
) void {
    const w = crossfadeWeight(progress, curve);
    const count = @min(@min(from.len, to.len), out.len);
    for (0..count) |i| {
        out[i] = from[i] + (to[i] - from[i]) * w;
    }
}

pub fn blendValuesF32(
    from: []const f32,
    to: []const f32,
    progress: f32,
    curve: CrossfadeCurve,
    out: []f32,
) void {
    const w: f32 = @floatCast(crossfadeWeight(@as(f64, progress), curve));
    const count = @min(@min(from.len, to.len), out.len);
    for (0..count) |i| {
        out[i] = from[i] + (to[i] - from[i]) * w;
    }
}

pub const CrossfadeState = struct {
    frame_count: usize,
    frame_index: usize = 0,
    curve: CrossfadeCurve = .cosine,

    pub fn init(frame_count: usize, curve: CrossfadeCurve) CrossfadeState {
        return .{
            .frame_count = frame_count,
            .frame_index = 0,
            .curve = curve,
        };
    }

    pub fn isActive(self: CrossfadeState) bool {
        return self.frame_index < self.frame_count;
    }

    pub fn advanceWeight(self: *CrossfadeState) f64 {
        if (self.frame_index >= self.frame_count or self.frame_count == 0) return 1.0;
        self.frame_index += 1;
        const progress = @as(f64, @floatFromInt(self.frame_index)) / @as(f64, @floatFromInt(self.frame_count));
        return crossfadeWeight(progress, self.curve);
    }
};

pub const VarFitOptions = struct {
    order: usize = 2,
    ridge: f64 = 0.05,
};

pub const VarDiagnostics = struct {
    source_frame_count: usize,
    channel_count: usize,
    feature_count: usize,
    residual_rms: f64,
};

pub const VarModel = struct {
    options: VarFitOptions,
    sample_rate_hz: f64,
    diagnostics: VarDiagnostics,
    channels: []Channel,
    coefficients: []f64,
    residuals: [][]f64,
    training_frames: [][]f64,
    baseline_frame: []f64,

    pub fn deinit(self: *VarModel, gpa: std.mem.Allocator) void {
        freeMotionChannels(gpa, self.channels);
        gpa.free(self.coefficients);
        for (self.residuals) |r| gpa.free(r);
        gpa.free(self.residuals);
        for (self.training_frames) |f| gpa.free(f);
        gpa.free(self.training_frames);
        gpa.free(self.baseline_frame);
    }

    pub fn toGenerator(self: *const VarModel, gpa: std.mem.Allocator, seed: u32) MagicError!VarGenerator {
        return VarGenerator.init(gpa, self, seed);
    }
};

pub const VarGenerator = struct {
    model: *const VarModel,
    prng: Mulberry32,
    history: [][]f64,
    feature_buf: []f64,
    prediction_buf: []f64,
    next_buf: []f64,

    pub fn init(gpa: std.mem.Allocator, model: *const VarModel, seed: u32) MagicError!VarGenerator {
        var prng = Mulberry32.init(seed);
        const max_start = model.training_frames.len - model.options.order;
        const start_f = @floor(prng.nextFloat() * @as(f64, @floatFromInt(max_start)));
        const start: usize = @min(max_start - 1, @as(usize, @intFromFloat(start_f)));

        const history = try gpa.alloc([]f64, model.options.order);
        var initialized: usize = 0;
        errdefer {
            for (history[0..initialized]) |h| gpa.free(h);
            gpa.free(history);
        }
        for (0..model.options.order) |i| {
            history[i] = try gpa.dupe(f64, model.training_frames[start + i]);
            initialized += 1;
        }

        const feature_buf = try gpa.alloc(f64, model.diagnostics.feature_count);
        errdefer gpa.free(feature_buf);
        const prediction_buf = try gpa.alloc(f64, model.diagnostics.channel_count);
        errdefer gpa.free(prediction_buf);
        const next_buf = try gpa.alloc(f64, model.diagnostics.channel_count);
        errdefer gpa.free(next_buf);

        return .{
            .model = model,
            .prng = prng,
            .history = history,
            .feature_buf = feature_buf,
            .prediction_buf = prediction_buf,
            .next_buf = next_buf,
        };
    }

    pub fn deinit(self: *VarGenerator, gpa: std.mem.Allocator) void {
        for (self.history) |h| gpa.free(h);
        gpa.free(self.history);
        gpa.free(self.feature_buf);
        gpa.free(self.prediction_buf);
        gpa.free(self.next_buf);
    }

    pub fn nextInto(self: *VarGenerator, noise_scale: f64, frame_out: []f64) void {
        const ch_count = self.model.diagnostics.channel_count;
        const order = self.model.options.order;
        createAutoregressiveFeatureInto(self.history, order, ch_count, order, self.feature_buf);
        predictAutoregressiveValuesInto(
            self.model.diagnostics.feature_count,
            ch_count,
            self.model.coefficients,
            self.feature_buf,
            self.prediction_buf,
        );

        const res_idx: usize = @min(
            self.model.residuals.len - 1,
            @as(usize, @intFromFloat(@floor(self.prng.nextFloat() * @as(f64, @floatFromInt(self.model.residuals.len))))),
        );
        const residual = self.model.residuals[res_idx];
        for (0..ch_count) |ch_idx| {
            const ch = self.model.channels[ch_idx];
            const raw = ch.mean + (self.prediction_buf[ch_idx] + residual[ch_idx] * noise_scale) * ch.scale;
            const clamped = clampF64(raw, ch.minimum, ch.maximum);
            self.next_buf[ch_idx] = (clamped - ch.mean) / ch.scale;
        }

        const recycled = self.history[0];
        for (0..(order - 1)) |i| {
            self.history[i] = self.history[i + 1];
        }
        @memcpy(recycled, self.next_buf);
        self.history[order - 1] = recycled;

        frameFromChannelsInto(self.model.baseline_frame, self.model.channels, self.next_buf, frame_out);
    }
};

fn fitVarCoefficientsAlloc(
    gpa: std.mem.Allocator,
    training_frames: []const []const f64,
    channel_count: usize,
    options: VarFitOptions,
) MagicError![]f64 {
    const feature_count = 1 + options.order * channel_count;
    const gram = try gpa.alloc(f64, feature_count * feature_count);
    defer gpa.free(gram);
    @memset(gram, 0.0);

    const cross = try gpa.alloc(f64, feature_count * channel_count);
    defer gpa.free(cross);
    @memset(cross, 0.0);

    const feature = try gpa.alloc(f64, feature_count);
    defer gpa.free(feature);

    for (options.order..training_frames.len) |frame_idx| {
        createAutoregressiveFeatureInto(training_frames, options.order, channel_count, frame_idx, feature);
        const target = training_frames[frame_idx];
        for (0..feature_count) |row| {
            for (0..(row + 1)) |col| {
                gram[row * feature_count + col] += feature[row] * feature[col];
            }
            for (0..channel_count) |out_idx| {
                cross[row * channel_count + out_idx] += feature[row] * target[out_idx];
            }
        }
    }

    symmetrizeSquare(feature_count, gram);
    const row_count = @as(f64, @floatFromInt(training_frames.len - options.order));
    for (1..feature_count) |idx| {
        gram[idx * feature_count + idx] += options.ridge * row_count;
    }
    return solvePositiveDefiniteAlloc(gpa, feature_count, channel_count, gram, cross);
}

pub fn fitVarModel(
    gpa: std.mem.Allocator,
    sample_rate_hz: f64,
    frames: []const []const f64,
    options: VarFitOptions,
) MagicError!VarModel {
    if (!std.math.isFinite(sample_rate_hz) or sample_rate_hz <= 0.0) return error.InvalidSampleRate;
    if (options.order < 1) return error.InvalidOrder;
    if (frames.len == 0 or frames[0].len == 0) return error.EmptySequence;
    const width = frames[0].len;
    for (frames) |f| {
        if (f.len != width) return error.InconsistentFrameWidth;
    }

    const channels = try createMotionChannelsAlloc(gpa, frames);
    errdefer freeMotionChannels(gpa, channels);
    if (channels.len == 0) return error.NoVaryingChannels;
    if (frames.len <= options.order + 1) return error.SequenceTooShort;

    const baseline_frame = try createBaselineFrameAlloc(gpa, frames);
    errdefer gpa.free(baseline_frame);

    const training_frames = try gpa.alloc([]f64, frames.len);
    var built_frames: usize = 0;
    errdefer {
        for (training_frames[0..built_frames]) |f| gpa.free(f);
        gpa.free(training_frames);
    }
    for (frames, 0..) |frame, row_idx| {
        training_frames[row_idx] = try gpa.alloc(f64, channels.len);
        built_frames += 1;
        for (channels, 0..) |ch, ch_idx| {
            training_frames[row_idx][ch_idx] = (frame[ch.value_indices[0]] - ch.mean) / ch.scale;
        }
    }

    const coefficients = try fitVarCoefficientsAlloc(gpa, training_frames, channels.len, options);
    errdefer gpa.free(coefficients);

    const feature_count = 1 + options.order * channels.len;
    const res_count = training_frames.len - options.order;
    const residuals = try gpa.alloc([]f64, res_count);
    var built_res: usize = 0;
    errdefer {
        for (residuals[0..built_res]) |r| gpa.free(r);
        gpa.free(residuals);
    }

    const feature = try gpa.alloc(f64, feature_count);
    defer gpa.free(feature);
    const prediction = try gpa.alloc(f64, channels.len);
    defer gpa.free(prediction);

    var sq_sum: f64 = 0.0;
    for (options.order..training_frames.len, 0..) |frame_idx, r_idx| {
        createAutoregressiveFeatureInto(training_frames, options.order, channels.len, frame_idx, feature);
        predictAutoregressiveValuesInto(feature_count, channels.len, coefficients, feature, prediction);
        residuals[r_idx] = try gpa.alloc(f64, channels.len);
        built_res += 1;
        for (0..channels.len) |ch_idx| {
            const diff = training_frames[frame_idx][ch_idx] - prediction[ch_idx];
            residuals[r_idx][ch_idx] = diff;
            sq_sum += diff * diff;
        }
    }

    const rms = @sqrt(sq_sum / @as(f64, @floatFromInt(res_count * channels.len)));
    return .{
        .options = options,
        .sample_rate_hz = sample_rate_hz,
        .diagnostics = .{
            .source_frame_count = frames.len,
            .channel_count = channels.len,
            .feature_count = feature_count,
            .residual_rms = rms,
        },
        .channels = channels,
        .coefficients = coefficients,
        .residuals = residuals,
        .training_frames = training_frames,
        .baseline_frame = baseline_frame,
    };
}

pub const ArHmmFitOptions = struct {
    state_count: usize = 3,
    order: usize = 2,
    ridge: f64 = 0.05,
    iterations: usize = 8,
};

pub const ArHmmDiagnostics = struct {
    source_frame_count: usize,
    channel_count: usize,
    feature_count: usize,
    state_count: usize,
    mean_log_likelihood_per_frame: f64,
    mean_dwell_seconds: f64,
};

pub const ArHmmState = struct {
    coefficients: []f64,
    covariance: []f64,
    covariance_cholesky: []f64,
};

pub const ArHmmModel = struct {
    options: ArHmmFitOptions,
    source_model: VarModel,
    initial_probabilities: []f64,
    transition_probabilities: [][]f64,
    states: []ArHmmState,
    posterior_probabilities: [][]f64,
    diagnostics: ArHmmDiagnostics,

    pub fn deinit(self: *ArHmmModel, gpa: std.mem.Allocator) void {
        self.source_model.deinit(gpa);
        gpa.free(self.initial_probabilities);
        for (self.transition_probabilities) |row| gpa.free(row);
        gpa.free(self.transition_probabilities);
        for (self.states) |st| {
            gpa.free(st.coefficients);
            gpa.free(st.covariance);
            gpa.free(st.covariance_cholesky);
        }
        gpa.free(self.states);
        for (self.posterior_probabilities) |row| gpa.free(row);
        gpa.free(self.posterior_probabilities);
    }

    pub fn toGenerator(self: *const ArHmmModel, gpa: std.mem.Allocator, seed: u32) MagicError!ArHmmGenerator {
        return ArHmmGenerator.init(gpa, self, seed);
    }
};

pub const ArHmmGenerator = struct {
    model: *const ArHmmModel,
    prng: Mulberry32,
    normal: NormalRandom,
    state: usize,
    history: [][]f64,
    feature_buf: []f64,
    prediction_buf: []f64,
    gaussian_buf: []f64,
    next_buf: []f64,

    pub fn init(gpa: std.mem.Allocator, model: *const ArHmmModel, seed: u32) MagicError!ArHmmGenerator {
        var prng = Mulberry32.init(seed);
        const max_start = model.source_model.training_frames.len - model.options.order;
        const start: usize = @min(
            max_start - 1,
            @as(usize, @intFromFloat(@floor(prng.nextFloat() * @as(f64, @floatFromInt(max_start))))),
        );

        const history = try gpa.alloc([]f64, model.options.order);
        var initialized: usize = 0;
        errdefer {
            for (history[0..initialized]) |h| gpa.free(h);
            gpa.free(history);
        }
        for (0..model.options.order) |i| {
            history[i] = try gpa.dupe(f64, model.source_model.training_frames[start + i]);
            initialized += 1;
        }

        const ch_count = model.diagnostics.channel_count;
        const feature_buf = try gpa.alloc(f64, model.diagnostics.feature_count);
        errdefer gpa.free(feature_buf);
        const prediction_buf = try gpa.alloc(f64, ch_count);
        errdefer gpa.free(prediction_buf);
        const gaussian_buf = try gpa.alloc(f64, ch_count);
        errdefer gpa.free(gaussian_buf);
        const next_buf = try gpa.alloc(f64, ch_count);
        errdefer gpa.free(next_buf);

        const init_state = sampleCategorical(model.posterior_probabilities[start], &prng);
        return .{
            .model = model,
            .prng = prng,
            .normal = .{},
            .state = init_state,
            .history = history,
            .feature_buf = feature_buf,
            .prediction_buf = prediction_buf,
            .gaussian_buf = gaussian_buf,
            .next_buf = next_buf,
        };
    }

    pub fn deinit(self: *ArHmmGenerator, gpa: std.mem.Allocator) void {
        for (self.history) |h| gpa.free(h);
        gpa.free(self.history);
        gpa.free(self.feature_buf);
        gpa.free(self.prediction_buf);
        gpa.free(self.gaussian_buf);
        gpa.free(self.next_buf);
    }

    pub fn nextInto(self: *ArHmmGenerator, noise_scale: f64, frame_out: []f64) usize {
        self.state = sampleCategorical(self.model.transition_probabilities[self.state], &self.prng);
        const st = self.model.states[self.state];
        const ch_count = self.model.diagnostics.channel_count;
        const order = self.model.options.order;

        createAutoregressiveFeatureInto(self.history, order, ch_count, order, self.feature_buf);
        predictAutoregressiveValuesInto(
            self.model.diagnostics.feature_count,
            ch_count,
            st.coefficients,
            self.feature_buf,
            self.prediction_buf,
        );

        for (0..ch_count) |c| {
            self.gaussian_buf[c] = self.normal.next(&self.prng);
        }

        for (0..ch_count) |ch_idx| {
            var noise: f64 = 0.0;
            for (0..(ch_idx + 1)) |src| {
                noise += st.covariance_cholesky[ch_idx * ch_count + src] * self.gaussian_buf[src];
            }
            const ch = self.model.source_model.channels[ch_idx];
            const raw = ch.mean + (self.prediction_buf[ch_idx] + noise * noise_scale) * ch.scale;
            const clamped = clampF64(raw, ch.minimum, ch.maximum);
            self.next_buf[ch_idx] = (clamped - ch.mean) / ch.scale;
        }

        const recycled = self.history[0];
        for (0..(order - 1)) |i| {
            self.history[i] = self.history[i + 1];
        }
        @memcpy(recycled, self.next_buf);
        self.history[order - 1] = recycled;

        frameFromChannelsInto(
            self.model.source_model.baseline_frame,
            self.model.source_model.channels,
            self.next_buf,
            frame_out,
        );
        return self.state;
    }
};

fn squaredDistance(left: []const f64, right: []const f64) f64 {
    var sum: f64 = 0.0;
    for (left, 0..) |v, idx| {
        const d = v - right[idx];
        sum += d * d;
    }
    return sum;
}

fn initializeClusterAssignmentsAlloc(
    gpa: std.mem.Allocator,
    frames: []const []const f64,
    order: usize,
    state_count: usize,
) MagicError![]usize {
    const ch_count = frames[0].len;
    const row_count = frames.len - order;
    const feat_width = ch_count * 2;

    const vel_scales = try gpa.alloc(f64, ch_count);
    defer gpa.free(vel_scales);
    @memset(vel_scales, 0.0);

    for (order..frames.len) |idx| {
        for (0..ch_count) |ch| {
            const d = frames[idx][ch] - frames[idx - 1][ch];
            vel_scales[ch] += d * d;
        }
    }
    for (0..ch_count) |ch| {
        vel_scales[ch] = @max(1e-6, @sqrt(vel_scales[ch] / @as(f64, @floatFromInt(row_count))));
    }

    const features = try gpa.alloc(f64, row_count * feat_width);
    defer gpa.free(features);
    for (0..row_count) |row| {
        const frame = frames[row + order];
        const prev = frames[row + order - 1];
        for (0..ch_count) |ch| {
            features[row * feat_width + ch] = frame[ch];
            features[row * feat_width + ch_count + ch] = (frame[ch] - prev[ch]) / vel_scales[ch];
        }
    }

    var quietest_idx: usize = 0;
    var quietest_speed = std.math.inf(f64);
    for (0..row_count) |row| {
        var speed: f64 = 0.0;
        for (0..ch_count) |ch| {
            const v = features[row * feat_width + ch_count + ch];
            speed += v * v;
        }
        if (speed < quietest_speed) {
            quietest_speed = speed;
            quietest_idx = row;
        }
    }

    const centroids = try gpa.alloc(f64, state_count * feat_width);
    defer gpa.free(centroids);
    @memcpy(centroids[0..feat_width], features[quietest_idx * feat_width .. (quietest_idx + 1) * feat_width]);

    var centroid_count: usize = 1;
    while (centroid_count < state_count) : (centroid_count += 1) {
        var farthest_idx: usize = 0;
        var farthest_dist: f64 = -1.0;
        for (0..row_count) |row| {
            const f_slice = features[row * feat_width .. (row + 1) * feat_width];
            var min_d = std.math.inf(f64);
            for (0..centroid_count) |c_idx| {
                const c_slice = centroids[c_idx * feat_width .. (c_idx + 1) * feat_width];
                const d = squaredDistance(f_slice, c_slice);
                if (d < min_d) min_d = d;
            }
            if (min_d > farthest_dist) {
                farthest_dist = min_d;
                farthest_idx = row;
            }
        }
        @memcpy(
            centroids[centroid_count * feat_width .. (centroid_count + 1) * feat_width],
            features[farthest_idx * feat_width .. (farthest_idx + 1) * feat_width],
        );
    }

    const assignments = try gpa.alloc(usize, row_count);
    @memset(assignments, 0);

    const next_centroids = try gpa.alloc(f64, state_count * feat_width);
    defer gpa.free(next_centroids);
    const counts = try gpa.alloc(usize, state_count);
    defer gpa.free(counts);

    for (0..12) |_| {
        for (0..row_count) |row| {
            const f_slice = features[row * feat_width .. (row + 1) * feat_width];
            var best_state: usize = 0;
            var best_dist = std.math.inf(f64);
            for (0..state_count) |st| {
                const c_slice = centroids[st * feat_width .. (st + 1) * feat_width];
                const d = squaredDistance(f_slice, c_slice);
                if (d < best_dist) {
                    best_dist = d;
                    best_state = st;
                }
            }
            assignments[row] = best_state;
        }

        @memset(next_centroids, 0.0);
        @memset(counts, 0);
        for (0..row_count) |row| {
            const st = assignments[row];
            counts[st] += 1;
            for (0..feat_width) |f_idx| {
                next_centroids[st * feat_width + f_idx] += features[row * feat_width + f_idx];
            }
        }
        for (0..state_count) |st| {
            if (counts[st] == 0) continue;
            const inv = 1.0 / @as(f64, @floatFromInt(counts[st]));
            for (0..feat_width) |f_idx| {
                centroids[st * feat_width + f_idx] = next_centroids[st * feat_width + f_idx] * inv;
            }
        }
    }

    return assignments;
}

fn fitStateCoefficientsAlloc(
    gpa: std.mem.Allocator,
    source: *const VarModel,
    gamma: []const []const f64,
    state: usize,
    options: ArHmmFitOptions,
) MagicError![]f64 {
    const ch_count = source.diagnostics.channel_count;
    const feat_count = source.diagnostics.feature_count;
    const gram = try gpa.alloc(f64, feat_count * feat_count);
    defer gpa.free(gram);
    @memset(gram, 0.0);
    const cross = try gpa.alloc(f64, feat_count * ch_count);
    defer gpa.free(cross);
    @memset(cross, 0.0);
    const feature = try gpa.alloc(f64, feat_count);
    defer gpa.free(feature);

    var state_weight: f64 = 0.0;
    for (gamma, 0..) |g_row, row| {
        const w = g_row[state];
        const frame_idx = row + options.order;
        createAutoregressiveFeatureInto(source.training_frames, options.order, ch_count, frame_idx, feature);
        const target = source.training_frames[frame_idx];
        state_weight += w;
        for (0..feat_count) |fr| {
            for (0..(fr + 1)) |fc| {
                gram[fr * feat_count + fc] += w * feature[fr] * feature[fc];
            }
            for (0..ch_count) |out_idx| {
                cross[fr * ch_count + out_idx] += w * feature[fr] * target[out_idx];
            }
        }
    }

    if (state_weight < @as(f64, @floatFromInt(feat_count + 1))) {
        return gpa.dupe(f64, source.coefficients);
    }

    symmetrizeSquare(feat_count, gram);
    for (1..feat_count) |idx| {
        gram[idx * feat_count + idx] += options.ridge * state_weight;
    }
    return solvePositiveDefiniteAlloc(gpa, feat_count, ch_count, gram, cross);
}

fn fitStateCovarianceAlloc(
    gpa: std.mem.Allocator,
    source: *const VarModel,
    gamma: []const []const f64,
    state: usize,
    coefficients: []const f64,
    options: ArHmmFitOptions,
) MagicError![]f64 {
    const ch_count = source.diagnostics.channel_count;
    const feat_count = source.diagnostics.feature_count;
    const cov = try gpa.alloc(f64, ch_count * ch_count);
    @memset(cov, 0.0);

    const feature = try gpa.alloc(f64, feat_count);
    defer gpa.free(feature);
    const prediction = try gpa.alloc(f64, ch_count);
    defer gpa.free(prediction);
    const residual = try gpa.alloc(f64, ch_count);
    defer gpa.free(residual);

    var state_weight: f64 = 0.0;
    for (gamma, 0..) |g_row, row| {
        const w = g_row[state];
        const frame_idx = row + options.order;
        createAutoregressiveFeatureInto(source.training_frames, options.order, ch_count, frame_idx, feature);
        predictAutoregressiveValuesInto(feat_count, ch_count, coefficients, feature, prediction);
        for (0..ch_count) |c| {
            residual[c] = source.training_frames[frame_idx][c] - prediction[c];
        }
        state_weight += w;
        for (0..ch_count) |l| {
            for (0..(l + 1)) |r| {
                cov[l * ch_count + r] += w * residual[l] * residual[r];
            }
        }
    }

    const denom = @max(1e-12, state_weight);
    for (0..ch_count) |l| {
        for (0..(l + 1)) |r| {
            cov[l * ch_count + r] /= denom;
            cov[r * ch_count + l] = cov[l * ch_count + r];
        }
        cov[l * ch_count + l] += 0.0025;
    }
    return cov;
}

fn emissionLogProbability(
    st: ArHmmState,
    feature_count: usize,
    ch_count: usize,
    feature: []const f64,
    observation: []const f64,
    prediction_buf: []f64,
    solved_buf: []f64,
) f64 {
    predictAutoregressiveValuesInto(feature_count, ch_count, st.coefficients, feature, prediction_buf);
    for (0..ch_count) |row| {
        var val = observation[row] - prediction_buf[row];
        for (0..row) |col| {
            val -= st.covariance_cholesky[row * ch_count + col] * solved_buf[col];
        }
        solved_buf[row] = val / st.covariance_cholesky[row * ch_count + row];
    }
    var quad: f64 = 0.0;
    var log_det: f64 = 0.0;
    for (0..ch_count) |i| {
        quad += solved_buf[i] * solved_buf[i];
        log_det += 2.0 * @log(@max(1e-12, st.covariance_cholesky[i * ch_count + i]));
    }
    return -0.5 * (@as(f64, @floatFromInt(ch_count)) * @log(2.0 * std.math.pi) + log_det + quad);
}

fn maximizeStep(
    gpa: std.mem.Allocator,
    source: *const VarModel,
    gamma: []const []const f64,
    transition_counts: []const []const f64,
    options: ArHmmFitOptions,
    initial_probs: []f64,
    transition_probs: []const []f64,
    states: []ArHmmState,
) MagicError!void {
    const sc = options.state_count;
    const ch_count = source.diagnostics.channel_count;
    const tmp = try gpa.alloc(f64, sc);
    defer gpa.free(tmp);

    for (0..sc) |s| tmp[s] = gamma[0][s] + 0.1;
    normalizeProbabilitiesInto(tmp, initial_probs);

    for (0..sc) |s| {
        for (0..sc) |ns| {
            tmp[ns] = transition_counts[s][ns] + (if (s == ns) @as(f64, 2.0) else @as(f64, 0.1));
        }
        normalizeProbabilitiesInto(tmp, transition_probs[s]);
    }

    for (0..sc) |s| {
        const coeffs = try fitStateCoefficientsAlloc(gpa, source, gamma, s, options);
        errdefer gpa.free(coeffs);
        const cov = try fitStateCovarianceAlloc(gpa, source, gamma, s, coeffs, options);
        errdefer gpa.free(cov);
        const chol = try choleskyAlloc(gpa, ch_count, cov);

        gpa.free(states[s].coefficients);
        gpa.free(states[s].covariance);
        gpa.free(states[s].covariance_cholesky);
        states[s] = .{
            .coefficients = coeffs,
            .covariance = cov,
            .covariance_cholesky = chol,
        };
    }
}

fn expectationStep(
    gpa: std.mem.Allocator,
    source: *const VarModel,
    initial_probs: []const f64,
    transition_probs: []const []const f64,
    states: []const ArHmmState,
    options: ArHmmFitOptions,
    gamma: []const []f64,
    transition_counts: []const []f64,
) MagicError!f64 {
    const sc = options.state_count;
    const ch_count = source.diagnostics.channel_count;
    const feat_count = source.diagnostics.feature_count;
    const row_count = source.training_frames.len - options.order;

    const feature = try gpa.alloc(f64, feat_count);
    defer gpa.free(feature);
    const pred_buf = try gpa.alloc(f64, ch_count);
    defer gpa.free(pred_buf);
    const solved_buf = try gpa.alloc(f64, ch_count);
    defer gpa.free(solved_buf);

    const emissions = try gpa.alloc(f64, row_count * sc);
    defer gpa.free(emissions);
    for (0..row_count) |row| {
        const frame_idx = row + options.order;
        createAutoregressiveFeatureInto(source.training_frames, options.order, ch_count, frame_idx, feature);
        for (0..sc) |s| {
            emissions[row * sc + s] = emissionLogProbability(
                states[s],
                feat_count,
                ch_count,
                feature,
                source.training_frames[frame_idx],
                pred_buf,
                solved_buf,
            );
        }
    }

    const log_trans = try gpa.alloc(f64, sc * sc);
    defer gpa.free(log_trans);
    for (0..sc) |s| {
        for (0..sc) |ns| {
            log_trans[s * sc + ns] = @log(@max(1e-12, transition_probs[s][ns]));
        }
    }

    const alpha = try gpa.alloc(f64, row_count * sc);
    defer gpa.free(alpha);
    const beta = try gpa.alloc(f64, row_count * sc);
    defer gpa.free(beta);
    @memset(beta, 0.0);

    const vec = try gpa.alloc(f64, sc);
    defer gpa.free(vec);

    for (0..sc) |s| {
        alpha[s] = @log(@max(1e-12, initial_probs[s])) + emissions[s];
    }
    var scale = logSumExp(alpha[0..sc]);
    var log_likelihood = scale;
    for (0..sc) |s| alpha[s] -= scale;

    for (1..row_count) |row| {
        for (0..sc) |s| {
            for (0..sc) |ps| {
                vec[ps] = alpha[(row - 1) * sc + ps] + log_trans[ps * sc + s];
            }
            alpha[row * sc + s] = emissions[row * sc + s] + logSumExp(vec);
        }
        scale = logSumExp(alpha[row * sc .. (row + 1) * sc]);
        log_likelihood += scale;
        for (0..sc) |s| alpha[row * sc + s] -= scale;
    }

    if (row_count >= 2) {
        var row: usize = row_count - 2;
        while (true) {
            for (0..sc) |s| {
                for (0..sc) |ns| {
                    vec[ns] = log_trans[s * sc + ns] + emissions[(row + 1) * sc + ns] + beta[(row + 1) * sc + ns];
                }
                beta[row * sc + s] = logSumExp(vec);
            }
            const b_scale = logSumExp(beta[row * sc .. (row + 1) * sc]);
            for (0..sc) |s| beta[row * sc + s] -= b_scale;
            if (row == 0) break;
            row -= 1;
        }
    }

    for (0..row_count) |row| {
        for (0..sc) |s| {
            vec[s] = alpha[row * sc + s] + beta[row * sc + s];
        }
        const norm = logSumExp(vec);
        for (0..sc) |s| {
            gamma[row][s] = @exp(vec[s] - norm);
        }
    }

    for (transition_counts) |row| @memset(row, 0.0);
    const pair_vals = try gpa.alloc(f64, sc * sc);
    defer gpa.free(pair_vals);
    if (row_count >= 2) {
        for (0..(row_count - 1)) |row| {
            for (0..sc) |s| {
                for (0..sc) |ns| {
                    pair_vals[s * sc + ns] =
                        alpha[row * sc + s] +
                        log_trans[s * sc + ns] +
                        emissions[(row + 1) * sc + ns] +
                        beta[(row + 1) * sc + ns];
                }
            }
            const norm = logSumExp(pair_vals);
            for (0..sc) |s| {
                for (0..sc) |ns| {
                    transition_counts[s][ns] += @exp(pair_vals[s * sc + ns] - norm);
                }
            }
        }
    }

    return log_likelihood;
}

pub fn fitArHmmModel(
    gpa: std.mem.Allocator,
    sample_rate_hz: f64,
    frames: []const []const f64,
    options: ArHmmFitOptions,
) MagicError!ArHmmModel {
    if (options.state_count < 2) return error.InvalidStateCount;
    if (options.iterations < 1) return error.InvalidIterationCount;

    var source_model = try fitVarModel(gpa, sample_rate_hz, frames, .{
        .order = options.order,
        .ridge = options.ridge,
    });
    errdefer source_model.deinit(gpa);

    const sc = options.state_count;
    const row_count = source_model.training_frames.len - options.order;
    if (row_count < sc * (source_model.diagnostics.feature_count + 1)) {
        return error.SequenceTooShort;
    }

    const assignments = try initializeClusterAssignmentsAlloc(gpa, source_model.training_frames, options.order, sc);
    defer gpa.free(assignments);

    const prob_floor: f64 = 0.001;
    const gamma = try gpa.alloc([]f64, row_count);
    var built_gamma: usize = 0;
    errdefer {
        for (gamma[0..built_gamma]) |row| gpa.free(row);
        gpa.free(gamma);
    }
    for (0..row_count) |row| {
        gamma[row] = try gpa.alloc(f64, sc);
        built_gamma += 1;
        for (0..sc) |s| {
            gamma[row][s] = if (s == assignments[row])
                1.0 - prob_floor * @as(f64, @floatFromInt(sc - 1))
            else
                prob_floor;
        }
    }

    const transition_counts = try gpa.alloc([]f64, sc);
    var built_tc: usize = 0;
    defer {
        for (transition_counts[0..built_tc]) |row| gpa.free(row);
        gpa.free(transition_counts);
    }
    for (0..sc) |s| {
        transition_counts[s] = try gpa.alloc(f64, sc);
        built_tc += 1;
        @memset(transition_counts[s], 0.1);
    }
    for (1..assignments.len) |row| {
        transition_counts[assignments[row - 1]][assignments[row]] += 1.0;
    }

    const initial_probs = try gpa.alloc(f64, sc);
    errdefer gpa.free(initial_probs);
    const transition_probs = try gpa.alloc([]f64, sc);
    var built_trans: usize = 0;
    errdefer {
        for (transition_probs[0..built_trans]) |row| gpa.free(row);
        gpa.free(transition_probs);
    }
    for (0..sc) |s| {
        transition_probs[s] = try gpa.alloc(f64, sc);
        built_trans += 1;
    }

    const states = try gpa.alloc(ArHmmState, sc);
    errdefer {
        for (states) |st| {
            gpa.free(st.coefficients);
            gpa.free(st.covariance);
            gpa.free(st.covariance_cholesky);
        }
        gpa.free(states);
    }
    for (states) |*st| {
        st.* = .{
            .coefficients = &.{},
            .covariance = &.{},
            .covariance_cholesky = &.{},
        };
    }

    try maximizeStep(gpa, &source_model, gamma, transition_counts, options, initial_probs, transition_probs, states);
    for (0..options.iterations) |_| {
        _ = try expectationStep(gpa, &source_model, initial_probs, transition_probs, states, options, gamma, transition_counts);
        try maximizeStep(gpa, &source_model, gamma, transition_counts, options, initial_probs, transition_probs, states);
    }
    const last_ll = try expectationStep(gpa, &source_model, initial_probs, transition_probs, states, options, gamma, transition_counts);

    const state_weights = try gpa.alloc(f64, sc);
    defer gpa.free(state_weights);
    @memset(state_weights, 0.0);
    for (gamma) |g_row| {
        for (0..sc) |s| state_weights[s] += g_row[s];
    }
    const occupancy = try gpa.alloc(f64, sc);
    defer gpa.free(occupancy);
    normalizeProbabilitiesInto(state_weights, occupancy);

    var mean_dwell_frames: f64 = 0.0;
    const min_leave = 1.0 / @as(f64, @floatFromInt(row_count));
    for (0..sc) |s| {
        const leave_prob = @max(min_leave, 1.0 - transition_probs[s][s]);
        mean_dwell_frames += occupancy[s] / leave_prob;
    }

    return .{
        .options = options,
        .source_model = source_model,
        .initial_probabilities = initial_probs,
        .transition_probabilities = transition_probs,
        .states = states,
        .posterior_probabilities = gamma,
        .diagnostics = .{
            .source_frame_count = source_model.diagnostics.source_frame_count,
            .channel_count = source_model.diagnostics.channel_count,
            .feature_count = source_model.diagnostics.feature_count,
            .state_count = sc,
            .mean_log_likelihood_per_frame = last_ll / @as(f64, @floatFromInt(row_count)),
            .mean_dwell_seconds = mean_dwell_frames / source_model.sample_rate_hz,
        },
    };
}

pub const CompactChannel = struct {
    axis_mask: u32 = 0,
    mean: f64 = 0.0,
    scale: f64 = 1.0,
    minimum: f64 = -1.0,
    maximum: f64 = 1.0,
};

pub const CompactArHmmState = struct {
    coefficients: [max_compact_features][max_compact_channels]f64 = @splat(@splat(0)),
    cov_cholesky: [max_compact_channels][max_compact_channels]f64 = @splat(@splat(0)),
};

pub const CompactArHmmModel = struct {
    sample_rate_hz: f64 = 30.0,
    dim: usize = max_compact_dim,
    channel_count: usize = 1,
    order: usize = 2,
    state_count: usize = 2,
    baseline_frame: [max_compact_dim]f64 = @splat(0),
    channels: [max_compact_channels]CompactChannel = @splat(.{}),
    initial_probabilities: [max_compact_states]f64 = @splat(0),
    transition_probabilities: [max_compact_states][max_compact_states]f64 = @splat(@splat(0)),
    states: [max_compact_states]CompactArHmmState = @splat(.{}),
    seed_history: [max_compact_order][max_compact_channels]f64 = @splat(@splat(0)),

    pub fn isValid(self: *const CompactArHmmModel) bool {
        if (!std.math.isFinite(self.sample_rate_hz) or self.sample_rate_hz <= 0.0) return false;
        if (self.dim == 0 or self.dim > max_compact_dim) return false;
        if (self.channel_count == 0 or self.channel_count > max_compact_channels) return false;
        if (self.order == 0 or self.order > max_compact_order) return false;
        if (self.state_count == 0 or self.state_count > max_compact_states) return false;

        var init_sum: f64 = 0.0;
        for (0..self.state_count) |s| {
            const p = self.initial_probabilities[s];
            if (!std.math.isFinite(p) or p < 0.0) return false;
            init_sum += p;
            var trans_sum: f64 = 0.0;
            for (0..self.state_count) |ns| {
                const tp = self.transition_probabilities[s][ns];
                if (!std.math.isFinite(tp) or tp < 0.0) return false;
                trans_sum += tp;
            }
            if (@abs(trans_sum - 1.0) > 1e-6) return false;
            for (0..self.channel_count) |c| {
                const diag = self.states[s].cov_cholesky[c][c];
                if (!std.math.isFinite(diag) or diag <= 0.0) return false;
            }
        }
        if (@abs(init_sum - 1.0) > 1e-6) return false;

        for (0..self.channel_count) |c| {
            const ch = self.channels[c];
            if (!std.math.isFinite(ch.mean) or !std.math.isFinite(ch.scale) or ch.scale <= 0.0) return false;
            if (!std.math.isFinite(ch.minimum) or !std.math.isFinite(ch.maximum) or ch.minimum > ch.maximum) return false;
        }
        return true;
    }

    pub fn toGenerator(self: *const CompactArHmmModel, seed: u32) CompactArHmmGenerator {
        return CompactArHmmGenerator.init(self, seed);
    }
};

pub const CompactArHmmGenerator = struct {
    model: *const CompactArHmmModel,
    prng: Mulberry32,
    normal: NormalRandom,
    state: usize,
    history: [max_compact_order][max_compact_channels]f64,

    pub fn init(model: *const CompactArHmmModel, seed: u32) CompactArHmmGenerator {
        var prng = Mulberry32.init(seed);
        const init_state = sampleCategorical(model.initial_probabilities[0..model.state_count], &prng);
        return .{
            .model = model,
            .prng = prng,
            .normal = .{},
            .state = init_state,
            .history = model.seed_history,
        };
    }

    pub fn nextFrame(self: *CompactArHmmGenerator, noise_scale: f64) [max_compact_dim]f64 {
        const m = self.model;
        self.state = sampleCategorical(m.transition_probabilities[self.state][0..m.state_count], &self.prng);
        const st = &m.states[self.state];
        const ch_count = m.channel_count;
        const order = m.order;
        const feat_count = 1 + order * ch_count;

        var feature: [max_compact_features]f64 = @splat(0);
        feature[0] = 1.0;
        var cursor: usize = 1;
        for (1..(order + 1)) |lag| {
            const hist_idx = order - lag;
            for (0..ch_count) |c| {
                feature[cursor] = self.history[hist_idx][c];
                cursor += 1;
            }
        }

        var prediction: [max_compact_channels]f64 = @splat(0);
        for (0..feat_count) |f_idx| {
            const f_val = feature[f_idx];
            for (0..ch_count) |c| {
                prediction[c] += f_val * st.coefficients[f_idx][c];
            }
        }

        var gaussian: [max_compact_channels]f64 = @splat(0);
        for (0..ch_count) |c| {
            gaussian[c] = self.normal.next(&self.prng);
        }

        var next_vals: [max_compact_channels]f64 = @splat(0);
        const safe_noise = if (std.math.isFinite(noise_scale)) @max(0.0, noise_scale) else 0.0;
        for (0..ch_count) |c| {
            var noise: f64 = 0.0;
            for (0..(c + 1)) |src| {
                noise += st.cov_cholesky[c][src] * gaussian[src];
            }
            const ch = m.channels[c];
            const raw = ch.mean + (prediction[c] + noise * safe_noise) * ch.scale;
            const clamped = clampF64(raw, ch.minimum, ch.maximum);
            next_vals[c] = (clamped - ch.mean) / ch.scale;
        }

        for (0..(order - 1)) |i| {
            self.history[i] = self.history[i + 1];
        }
        self.history[order - 1] = next_vals;

        var frame = m.baseline_frame;
        for (0..ch_count) |c| {
            const ch = m.channels[c];
            const raw = clampF64(ch.mean + next_vals[c] * ch.scale, ch.minimum, ch.maximum);
            for (0..m.dim) |axis| {
                const bit: u32 = @as(u32, 1) << @intCast(axis);
                if ((ch.axis_mask & bit) != 0) {
                    frame[axis] = raw;
                }
            }
        }
        return frame;
    }
};

test "mulberry32 and box-muller produce identical sequences for identical seeds" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const seed = smith.value(u32);
            var a = Mulberry32.init(seed);
            var b = Mulberry32.init(seed);
            var na: NormalRandom = .{};
            var nb: NormalRandom = .{};
            for (0..16) |_| {
                const ua = a.nextFloat();
                const ub = b.nextFloat();
                try std.testing.expect(ua >= 0.0 and ua < 1.0);
                try std.testing.expectEqual(ua, ub);
                const ga = na.next(&a);
                const gb = nb.next(&b);
                try std.testing.expect(std.math.isFinite(ga));
                try std.testing.expectEqual(ga, gb);
            }
        }
    }.property, .{});
}

test "cholesky and positive definite solver reconstruct matrix and linear targets" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const d0 = 0.5 + @as(f64, @floatFromInt(smith.valueRangeAtMost(u16, 1, 500))) / 100.0;
            const d1 = 0.5 + @as(f64, @floatFromInt(smith.valueRangeAtMost(u16, 1, 500))) / 100.0;
            const off = @as(f64, @floatFromInt(smith.valueRangeAtMost(i16, -200, 200))) / 1000.0;
            const a = [_]f64{
                d0 * d0,  d0 * off,
                d0 * off, off * off + d1 * d1,
            };
            const target = [_]f64{
                @as(f64, @floatFromInt(smith.valueRangeAtMost(i16, -500, 500))) / 100.0,
                @as(f64, @floatFromInt(smith.valueRangeAtMost(i16, -500, 500))) / 100.0,
            };
            var lower: [4]f64 = undefined;
            var inter: [2]f64 = undefined;
            var sol: [2]f64 = undefined;
            try solvePositiveDefiniteInto(2, 1, &a, &target, &sol, &lower, &inter);

            const r0 = a[0] * sol[0] + a[1] * sol[1];
            const r1 = a[2] * sol[0] + a[3] * sol[1];
            try std.testing.expect(@abs(r0 - target[0]) <= 1e-9);
            try std.testing.expect(@abs(r1 - target[1]) <= 1e-9);
        }
    }.property, .{});
}

test "crossfade boundary values and monotonicity hold for all curves" {
    try prop.check({}, struct {
        fn property(_: void, smith: *std.testing.Smith) !void {
            const curve = smith.value(CrossfadeCurve);
            const t_raw = @as(f64, @floatFromInt(smith.valueRangeAtMost(u16, 0, 1000))) / 1000.0;
            const t_next = @min(1.0, t_raw + 0.05);
            try std.testing.expectEqual(@as(f64, 0.0), crossfadeWeight(0.0, curve));
            try std.testing.expectEqual(@as(f64, 1.0), crossfadeWeight(1.0, curve));
            try std.testing.expectEqual(@as(f64, 0.0), crossfadeWeight(-0.5, curve));
            try std.testing.expectEqual(@as(f64, 1.0), crossfadeWeight(1.5, curve));

            const w0 = crossfadeWeight(t_raw, curve);
            const w1 = crossfadeWeight(t_next, curve);
            try std.testing.expect(w0 >= 0.0 and w0 <= 1.0);
            try std.testing.expect(w1 >= w0);

            const from = [_]f64{ -0.4, 0.7 };
            const to = [_]f64{ 0.6, -0.3 };
            var out: [2]f64 = undefined;
            blendValues(&from, &to, 0.0, curve, &out);
            try std.testing.expect(@abs(out[0] - from[0]) <= 1e-12);
            try std.testing.expect(@abs(out[1] - from[1]) <= 1e-12);
            blendValues(&from, &to, 1.0, curve, &out);
            try std.testing.expect(@abs(out[0] - to[0]) <= 1e-12);
            try std.testing.expect(@abs(out[1] - to[1]) <= 1e-12);
        }
    }.property, .{});
}
