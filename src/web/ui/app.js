const state = {
  settings: null,
  status: null,
  revision: 1,
  configPath: "~/.config/puppet/config.toml",
  selectedEmotion: "neutral",
  saveTimer: null,
};

const FACE_SHAPES = {
  neutral: {
    bl: "M34 42 Q42 40 50 42",
    br: "M70 42 Q78 40 86 42",
    ery: 5.5,
    m: "M48 78 Q60 80 72 78",
  },
  happy: {
    bl: "M34 39 Q42 35 50 39",
    br: "M70 39 Q78 35 86 39",
    ery: 4.2,
    m: "M45 75 Q60 88 75 75",
  },
  curious: {
    bl: "M34 38 Q42 34 50 39",
    br: "M70 42 Q78 40 86 42",
    ery: 6.2,
    m: "M50 78 Q60 82 70 77",
  },
  think: {
    bl: "M34 43 Q42 44 50 41",
    br: "M70 38 Q78 35 86 39",
    ery: 4.4,
    m: "M49 79 Q58 77 69 80",
  },
  question: {
    bl: "M34 36 Q42 32 50 38",
    br: "M70 43 Q78 44 86 42",
    ery: 6.0,
    m: "M53 79 Q60 76 67 79",
  },
  surprised: {
    bl: "M34 34 Q42 30 50 35",
    br: "M70 35 Q78 30 86 34",
    ery: 7.2,
    m: "M55 78 A5 6 0 1 0 65 78 A5 6 0 1 0 55 78",
  },
  awkward: {
    bl: "M34 40 Q42 44 50 42",
    br: "M70 42 Q78 44 86 40",
    ery: 4.5,
    m: "M46 80 Q54 75 61 80 Q67 84 74 78",
  },
  sad: {
    bl: "M34 45 Q42 40 50 39",
    br: "M70 39 Q78 40 86 45",
    ery: 4.8,
    m: "M47 83 Q60 73 73 83",
  },
  angry: {
    bl: "M34 37 L50 44",
    br: "M70 44 L86 37",
    ery: 4.6,
    m: "M48 82 Q60 75 72 82",
  },
};

function getByPath(obj, dotPath) {
  const [sec, key] = dotPath.split(".");
  return obj && obj[sec] ? obj[sec][key] : undefined;
}

function setByPath(obj, dotPath, value) {
  const [sec, key] = dotPath.split(".");
  if (!obj[sec]) obj[sec] = {};
  obj[sec][key] = value;
}

function setSyncNote(text) {
  const el = document.getElementById("sync-note");
  if (el) el.textContent = text;
}

function setText(id, value) {
  const el = document.getElementById(id);
  if (el) el.textContent = value;
}

function updateFaceSpecimen(emotionName) {
  const shape = FACE_SHAPES[emotionName] || FACE_SHAPES.neutral;
  const bl = document.getElementById("spec-brow-l");
  const br = document.getElementById("spec-brow-r");
  const el = document.getElementById("spec-eye-l");
  const er = document.getElementById("spec-eye-r");
  const m = document.getElementById("spec-mouth");
  if (bl) bl.setAttribute("d", shape.bl);
  if (br) br.setAttribute("d", shape.br);
  if (el) el.setAttribute("ry", String(shape.ery));
  if (er) er.setAttribute("ry", String(shape.ery));
  if (m) m.setAttribute("d", shape.m);

  document.querySelectorAll("#emotion-pills .pill").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.emotion === emotionName);
  });
}

function updateStatusDisplay() {
  const st = state.status;
  if (!st) return;
  const fpsVal = Number.isFinite(st.fps) ? st.fps.toFixed(1) : "0.0";
  setText("st-fps", `${fpsVal} / ${st.target_fps ?? 60} fps`);
  setText("st-pacer", st.pacer_mode || "active");
  setText("st-emotion", st.emotion || "neutral");
  setText("st-activity", st.activity || "idle");
  setText("st-model-kind", st.model_kind || "live2d");
  const baseModel = st.model_path ? st.model_path.split("/").pop() : st.load_outcome || "default";
  setText("st-model-outcome", baseModel);
  setText("st-revision", `rev ${state.revision}`);
  setText("st-config-path", state.configPath || "~/.config/puppet/config.toml");

  state.selectedEmotion = st.emotion || state.selectedEmotion || "neutral";
  updateFaceSpecimen(state.selectedEmotion);
  updateAcpWebPreview();
}

function updateModelPreview() {
  const m = state.settings?.model;
  if (!m) return;

  setText("out-model-scale", `${Number(m.scale).toFixed(2)}×`);
  setText("out-model-offset-x", Number(m.offset_x).toFixed(2));
  setText("out-model-offset-y", Number(m.offset_y).toFixed(2));
  setText("out-model-cam-dist", Number(m.camera_distance).toFixed(2));
  setText("out-model-cam-fov", `${Math.round(m.camera_fov_deg)}°`);
  setText("cap-model-kind", String(m.kind || "live2d").toUpperCase());
  setText("cap-camera", `${Number(m.camera_distance).toFixed(2)}m · ${Math.round(m.camera_fov_deg)}° FOV`);

  const sil = document.getElementById("prev-silhouette");
  if (sil) {
    const tx = 100 + Number(m.offset_x) * 32;
    const ty = 86 - Number(m.offset_y) * 26;
    const sc = Math.max(0.35, Math.min(2.4, Number(m.scale)));
    sil.setAttribute("transform", `translate(${tx.toFixed(1)} ${ty.toFixed(1)}) scale(${sc.toFixed(2)})`);
  }

  const distRatio = (Math.min(10, Math.max(0.5, Number(m.camera_distance))) - 0.5) / 9.5;
  const planeX = 276 + distRatio * 112;
  const halfAngle = (Math.min(90, Math.max(15, Number(m.camera_fov_deg))) * Math.PI) / 360;
  const spread = Math.min(54, Math.tan(halfAngle) * (planeX - 242) * 0.72);

  const topLine = document.getElementById("prev-fov-top");
  const botLine = document.getElementById("prev-fov-bot");
  const camPlane = document.getElementById("prev-cam-plane");
  if (topLine) {
    topLine.setAttribute("x2", planeX.toFixed(1));
    topLine.setAttribute("y2", (78 - spread).toFixed(1));
  }
  if (botLine) {
    botLine.setAttribute("x2", planeX.toFixed(1));
    botLine.setAttribute("y2", (78 + spread).toFixed(1));
  }
  if (camPlane) {
    camPlane.setAttribute("x1", planeX.toFixed(1));
    camPlane.setAttribute("x2", planeX.toFixed(1));
    camPlane.setAttribute("y1", (78 - spread).toFixed(1));
    camPlane.setAttribute("y2", (78 + spread).toFixed(1));
  }
}

function updateWindowPreview() {
  const w = state.settings?.window;
  if (!w) return;

  setText("out-win-opacity", Number(w.opacity).toFixed(2));
  setText("out-win-alpha", Number(w.alpha_threshold).toFixed(2));
  setText("cap-win-geom", `${w.width} × ${w.height} at (${w.pos_x}, ${w.pos_y})`);
  setText("cap-win-alpha", `Pass < ${Number(w.alpha_threshold).toFixed(2)} · Opacity ${Number(w.opacity).toFixed(2)}`);

  const flags = [
    w.always_on_top ? "TOP" : "NORMAL",
    w.click_through ? "CLICK-THROUGH" : "INTERACTIVE",
    w.borderless ? "BORDERLESS" : "DECORATED",
  ];
  setText("cap-win-flags", flags.join(" · "));

  const rect = document.getElementById("prev-win-rect");
  if (rect) {
    const scaleX = 212 / 1920;
    const scaleY = 112 / 1080;
    const rw = Math.max(18, Math.min(190, Number(w.width) * scaleX));
    const rh = Math.max(20, Math.min(96, Number(w.height) * scaleY));
    const rx = 20 + Math.max(0, Math.min(208 - rw, Number(w.pos_x) * scaleX));
    const ry = 18 + Math.max(0, Math.min(106 - rh, Number(w.pos_y) * scaleY));
    rect.setAttribute("x", rx.toFixed(1));
    rect.setAttribute("y", ry.toFixed(1));
    rect.setAttribute("width", rw.toFixed(1));
    rect.setAttribute("height", rh.toFixed(1));
    rect.setAttribute("fill-opacity", (0.06 + Number(w.opacity) * 0.24).toFixed(2));
    rect.setAttribute("stroke-dasharray", w.borderless ? "3 2" : "none");
  }

  const alphaX = 269 + Math.max(0, Math.min(0.95, Number(w.alpha_threshold))) * 130;
  const passRect = document.getElementById("prev-alpha-pass");
  const alphaLine = document.getElementById("prev-alpha-line");
  if (passRect) passRect.setAttribute("width", Math.max(1, alphaX - 269).toFixed(1));
  if (alphaLine) {
    alphaLine.setAttribute("x1", alphaX.toFixed(1));
    alphaLine.setAttribute("x2", alphaX.toFixed(1));
  }
}

function updateMotionPreview() {
  const m = state.settings?.motion;
  if (!m) return;

  setText("out-lip-gain", Number(m.lipsync_gain).toFixed(2));
  setText("out-lip-cap", Number(m.lipsync_cap).toFixed(2));
  setText("cap-lipsync", m.lipsync_enabled
    ? `LIPSYNC GAIN ${Number(m.lipsync_gain).toFixed(2)} · CAP ${Number(m.lipsync_cap).toFixed(2)}`
    : "LIPSYNC DISABLED");

  const activeTags = [];
  if (m.auto_blink) activeTags.push("BLINK");
  if (m.eye_saccades) activeTags.push("SACCADES");
  if (m.cursor_tracking) activeTags.push("GAZE");
  if (m.idle_breathing) activeTags.push("BREATH");
  if (m.magic_enabled) activeTags.push(m.magic_profile === "speaking_excited" ? "MAGIC-EXCITED" : "MAGIC-CALM");
  if (m.beat_sync_enabled) activeTags.push("BEAT");
  setText("cap-motion-channels", activeTags.length > 0 ? activeTags.join(" · ") : "STATIC POSE");

  const breathPath = document.getElementById("prev-breath-wave");
  if (breathPath) {
    const amp = (m.idle_breathing ? 7 : 0) + (m.magic_enabled ? (m.magic_profile === "speaking_excited" ? 8 : 4) : 0);
    const freq = m.magic_profile === "speaking_excited" ? 0.055 : 0.032;
    const pts = [];
    for (let x = 20; x <= 400; x += 6) {
      const y = 48 - Math.sin((x - 20) * freq) * amp;
      pts.push(`${x === 20 ? "M" : "L"}${x} ${y.toFixed(1)}`);
    }
    breathPath.setAttribute("d", pts.join(" "));
  }

  const capVal = Math.max(0.1, Math.min(1.0, Number(m.lipsync_cap)));
  const gainVal = Math.max(0.1, Math.min(3.0, Number(m.lipsync_gain)));
  const capY = 108 - capVal * 38;
  const capLine = document.getElementById("prev-lip-cap");
  if (capLine) {
    capLine.setAttribute("y1", capY.toFixed(1));
    capLine.setAttribute("y2", capY.toFixed(1));
  }

  const lipPath = document.getElementById("prev-lip-wave");
  if (lipPath) {
    const pts = [];
    for (let x = 20; x <= 400; x += 4) {
      let env = 0;
      if (m.lipsync_enabled) {
        const t = (x - 20) / 380;
        const syllable = Math.abs(Math.sin(t * Math.PI * 7)) * (0.35 + 0.65 * Math.sin(t * Math.PI));
        env = Math.min(capVal, syllable * gainVal * 0.62);
      }
      const y = 108 - env * 38;
      pts.push(`${x === 20 ? "M" : "L"}${x} ${y.toFixed(1)}`);
    }
    lipPath.setAttribute("d", pts.join(" "));
  }
}

function updatePerformancePreview() {
  const p = state.settings?.performance;
  if (!p) return;

  const active = Math.max(15, Number(p.active_fps));
  const idle = Math.min(active, Math.max(1, Number(p.idle_fps)));
  const timeout = Number(p.idle_timeout_sec);
  const canPause = Boolean(p.pause_when_occluded || p.pause_on_fullscreen);

  setText("out-fps-active", String(active));
  setText("out-fps-idle", String(idle));
  setText("out-fps-timeout", `${timeout.toFixed(1)}s`);

  const yActive = 108 - (active / 240) * 76;
  const yIdle = 108 - (idle / 240) * 76;
  const yEnd = canPause ? 108 : yIdle;
  const stepX = 96 + Math.min(130, (timeout / 60) * 130);

  const path = document.getElementById("prev-fps-step");
  if (path) {
    path.setAttribute(
      "d",
      `M24 ${yActive.toFixed(1)} L${stepX.toFixed(1)} ${yActive.toFixed(1)} L${stepX.toFixed(1)} ${yIdle.toFixed(1)} L296 ${yIdle.toFixed(1)} L296 ${yEnd.toFixed(1)} L396 ${yEnd.toFixed(1)}`
    );
  }
  setText("cap-fps-active", `ACTIVE ${active} FPS`);
  setText("cap-fps-idle", `IDLE ${idle} FPS AFTER ${timeout.toFixed(1)}S`);
  setText("cap-fps-pause", canPause ? "SUSPENDED 0 FPS" : `HELD AT ${idle} FPS`);
}

function updateAcpWebPreview() {
  const acp = state.settings?.acp;
  const web = state.settings?.web;
  const st = state.status;
  if (acp) {
    const running = st?.acp_running ? "RUNNING" : acp.enabled && acp.command ? "ARMED" : "STANDBY";
    const proto = String(acp.protocol || "auto").toUpperCase();
    setText("cap-acp-state", `${running} · ${proto}`);
  }
  setText("cap-acp-frames", `${st?.acp_processed_frames ?? 0} FRAMES`);
  if (web) {
    setText("cap-web-bind", `${web.host || "127.0.0.1"}:${web.port ?? 4173}`);
  }
}

function syncControlsFromState() {
  if (!state.settings) return;
  const activeEl = document.activeElement;

  document.querySelectorAll("[data-enum]").forEach((group) => {
    const cur = getByPath(state.settings, group.dataset.enum);
    group.querySelectorAll("button[data-val]").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.val === cur);
    });
  });

  document.querySelectorAll("input[data-bool]").forEach((input) => {
    input.checked = Boolean(getByPath(state.settings, input.dataset.bool));
  });

  document.querySelectorAll("input[data-num]").forEach((input) => {
    if (input === activeEl) return;
    const val = getByPath(state.settings, input.dataset.num);
    if (val !== undefined) input.value = String(val);
  });

  document.querySelectorAll("input[data-int]").forEach((input) => {
    if (input === activeEl) return;
    const val = getByPath(state.settings, input.dataset.int);
    if (val !== undefined) input.value = String(Math.round(Number(val)));
  });

  document.querySelectorAll("input[data-str]").forEach((input) => {
    if (input === activeEl) return;
    const val = getByPath(state.settings, input.dataset.str);
    if (val !== undefined) input.value = val;
  });

  updateModelPreview();
  updateWindowPreview();
  updateMotionPreview();
  updatePerformancePreview();
  updateAcpWebPreview();
}

function applyEnvelope(data) {
  if (data.settings) state.settings = data.settings;
  if (data.status) state.status = data.status;
  if (data.revision !== undefined) state.revision = data.revision;
  if (data.primary_file || data.config_path) {
    state.configPath = data.primary_file || data.config_path;
  }
  syncControlsFromState();
  updateStatusDisplay();
}

async function persistSettings() {
  if (!state.settings) return;
  setSyncNote("Writing config.toml...");
  try {
    const res = await fetch("/api/config", {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(state.settings),
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const data = await res.json();
    applyEnvelope(data);
    setSyncNote(`Synchronized with config.toml · rev ${state.revision}`);
  } catch (err) {
    setSyncNote(`Failed writing config.toml (${err.message})`);
  }
}

function schedulePersist(immediate = false) {
  updateModelPreview();
  updateWindowPreview();
  updateMotionPreview();
  updatePerformancePreview();
  updateAcpWebPreview();

  if (state.saveTimer) {
    clearTimeout(state.saveTimer);
    state.saveTimer = null;
  }
  if (immediate) {
    void persistSettings();
  } else {
    setSyncNote("Pending write to config.toml...");
    state.saveTimer = setTimeout(() => {
      state.saveTimer = null;
      void persistSettings();
    }, 180);
  }
}

function bindControls() {
  document.querySelectorAll("[data-enum]").forEach((group) => {
    const path = group.dataset.enum;
    group.querySelectorAll("button[data-val]").forEach((btn) => {
      btn.addEventListener("click", () => {
        if (!state.settings) return;
        setByPath(state.settings, path, btn.dataset.val);
        syncControlsFromState();
        schedulePersist(true);
      });
    });
  });

  document.querySelectorAll("input[data-bool]").forEach((input) => {
    input.addEventListener("change", () => {
      if (!state.settings) return;
      setByPath(state.settings, input.dataset.bool, input.checked);
      schedulePersist(true);
    });
  });

  document.querySelectorAll("input[data-num]").forEach((input) => {
    input.addEventListener("input", () => {
      if (!state.settings) return;
      const parsed = Number.parseFloat(input.value);
      if (Number.isFinite(parsed)) {
        setByPath(state.settings, input.dataset.num, parsed);
        schedulePersist(false);
      }
    });
  });

  document.querySelectorAll("input[data-int]").forEach((input) => {
    const handler = (immediate) => {
      if (!state.settings) return;
      const parsed = Number.parseInt(input.value, 10);
      if (Number.isFinite(parsed)) {
        setByPath(state.settings, input.dataset.int, parsed);
        if (input.dataset.int === "performance.active_fps" && state.settings.performance.idle_fps > parsed) {
          state.settings.performance.idle_fps = parsed;
        }
        schedulePersist(immediate);
      }
    };
    input.addEventListener("input", () => handler(false));
    input.addEventListener("change", () => handler(true));
  });

  document.querySelectorAll("input[data-str]").forEach((input) => {
    input.addEventListener("change", () => {
      if (!state.settings) return;
      setByPath(state.settings, input.dataset.str, input.value.trim());
      schedulePersist(true);
    });
  });

  document.querySelectorAll("#emotion-pills .pill").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const emotion = btn.dataset.emotion;
      state.selectedEmotion = emotion;
      updateFaceSpecimen(emotion);
      try {
        await fetch("/api/runtime/emotion", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ emotion }),
        });
        setSyncNote(`Triggered ${emotion} expression`);
      } catch {
        setSyncNote("Failed triggering expression");
      }
    });
  });

  document.getElementById("act-reset-view")?.addEventListener("click", async () => {
    const res = await fetch("/api/runtime/reset-view", { method: "POST", body: "{}" });
    if (res.ok) {
      applyEnvelope(await res.json());
      setSyncNote(`Reset view framing · rev ${state.revision}`);
    }
  });

  document.getElementById("act-reload")?.addEventListener("click", async () => {
    const res = await fetch("/api/config/reload", { method: "POST", body: "{}" });
    if (res.ok) {
      applyEnvelope(await res.json());
      setSyncNote(`Reloaded config.toml from disk · rev ${state.revision}`);
    } else {
      setSyncNote("Failed reloading config.toml from disk");
    }
  });

  document.getElementById("act-reset-config")?.addEventListener("click", async () => {
    const res = await fetch("/api/config/reset", { method: "POST", body: "{}" });
    if (res.ok) {
      applyEnvelope(await res.json());
      setSyncNote(`Restored default config.toml · rev ${state.revision}`);
    }
  });

  document.getElementById("act-reset-acp")?.addEventListener("click", async () => {
    const res = await fetch("/api/acp/reset", { method: "POST", body: "{}" });
    if (res.ok) {
      setSyncNote("Reset ACP session state");
    }
  });

  document.getElementById("act-shutdown")?.addEventListener("click", async () => {
    setSyncNote("Shutting down puppet runtime...");
    try {
      await fetch("/api/runtime/shutdown", { method: "POST", body: "{}" });
      setSyncNote("Runtime terminated");
    } catch {
      setSyncNote("Runtime offline");
    }
  });
}

async function pollStatus() {
  try {
    const res = await fetch("/api/status", { cache: "no-store" });
    if (!res.ok) return;
    state.status = await res.json();
    updateStatusDisplay();
  } catch {
    setSyncNote("Disconnected from puppet HTTP server");
  }
}

async function init() {
  bindControls();
  try {
    const res = await fetch("/api/config", { cache: "no-store" });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    applyEnvelope(await res.json());
    setSyncNote(`Synchronized with config.toml · rev ${state.revision}`);
  } catch (err) {
    setSyncNote(`Unable to load config.toml (${err.message})`);
  }
  setInterval(pollStatus, 1400);
}

void init();
