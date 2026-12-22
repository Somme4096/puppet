const state = {
  settings: null,
  avatars: [],
  revision: 0,
  saveTimer: null,
  saving: false,
  uploading: false,
  pendingSave: false,
};

const el = {
  drawer: document.getElementById("avatar-drawer"),
  uploadTile: document.getElementById("upload-tile"),
  uploadFileBtn: document.getElementById("upload-file-btn"),
  uploadLabel: document.getElementById("upload-label"),
  fileInput: document.getElementById("file-input"),
  avatarTrack: document.getElementById("avatar-track"),
  outScale: document.getElementById("out-scale"),
  outOpacity: document.getElementById("out-opacity"),
  outActiveFps: document.getElementById("out-active-fps"),
  outIdleFps: document.getElementById("out-idle-fps"),
  outTtsSpeed: document.getElementById("out-tts-speed"),
  outTtsVolume: document.getElementById("out-tts-volume"),
  inpAcpUrl: document.getElementById("inp-acp-url"),
  selTtsProtocol: document.getElementById("sel-tts-protocol"),
  inpTtsUrl: document.getElementById("inp-tts-url"),
  inpTtsApiKey: document.getElementById("inp-tts-api-key"),
  lblTtsApiKey: document.getElementById("lbl-tts-api-key"),
  inpTtsModel: document.getElementById("inp-tts-model"),
  inpTtsVoice: document.getElementById("inp-tts-voice"),
  lblTtsVoice: document.getElementById("lbl-tts-voice"),
  inpTtsLanguage: document.getElementById("inp-tts-language"),
  chkTtsSegmentation: document.getElementById("chk-tts-segmentation"),
  rowTtsSegKeywords: document.getElementById("row-tts-seg-keywords"),
  inpTtsSegKeyword: document.getElementById("inp-tts-seg-keyword"),
  btnTtsSegAdd: document.getElementById("act-tts-seg-add"),
  ttsSegChips: document.getElementById("tts-seg-chips"),
  inpTtsTest: document.getElementById("inp-tts-test"),
  btnTtsTest: document.getElementById("act-tts-test"),
  btnReload: document.getElementById("act-reload"),
  btnSave: document.getElementById("act-save"),
};

const TTS_PROVIDER_META = {
  openai: {
    url: "https://api.openai.com/v1",
    apiKeyLabel: "API Key",
    apiKeyPlaceholder: "sk-... (optional for local servers)",
    model: "tts-1",
    voiceLabel: "Voice",
    voicePlaceholder: "alloy",
    language: "",
  },
  elevenlabs: {
    url: "https://api.elevenlabs.io",
    apiKeyLabel: "API Key",
    apiKeyPlaceholder: "xi-api-key",
    model: "eleven_multilingual_v2",
    voiceLabel: "Voice ID",
    voicePlaceholder: "21m00Tcm4TlvDq8ikWAM",
    language: "",
  },
  azure: {
    url: "https://eastus.tts.speech.microsoft.com/cognitiveservices/v1",
    apiKeyLabel: "Subscription Key",
    apiKeyPlaceholder: "Azure Speech key",
    model: "",
    voiceLabel: "Voice",
    voicePlaceholder: "en-US-JennyNeural",
    language: "en-US",
  },
  google: {
    url: "https://texttospeech.googleapis.com/v1/text:synthesize",
    apiKeyLabel: "API Key",
    apiKeyPlaceholder: "Google Cloud API key",
    model: "",
    voiceLabel: "Voice",
    voicePlaceholder: "en-US-Neural2-F",
    language: "en-US",
  },
  voicevox: {
    url: "http://127.0.0.1:50021",
    apiKeyLabel: "API Key",
    apiKeyPlaceholder: "Optional bearer token",
    model: "",
    voiceLabel: "Speaker ID",
    voicePlaceholder: "1",
    language: "",
  },
  fish_audio: {
    url: "https://api.fish.audio/v1/tts",
    apiKeyLabel: "API Key",
    apiKeyPlaceholder: "Fish Audio API key",
    model: "s1",
    voiceLabel: "Reference ID",
    voicePlaceholder: "Optional voice reference ID",
    language: "",
  },
  cartesia: {
    url: "https://api.cartesia.ai/tts/bytes",
    apiKeyLabel: "API Key",
    apiKeyPlaceholder: "Cartesia API key",
    model: "sonic-2",
    voiceLabel: "Voice ID",
    voicePlaceholder: "Cartesia voice UUID",
    language: "en",
  },
};

function syncAcpTransportFields(transportRaw) {
  const transport =
    transportRaw === "http" || transportRaw === "websocket"
      ? transportRaw
      : "stdio";
  for (const row of document.querySelectorAll("[data-acp-transports]")) {
    const allowed = String(row.dataset.acpTransports || "")
      .split(",")
      .map((s) => s.trim());
    row.hidden = !allowed.includes(transport);
  }
  if (el.inpAcpUrl) {
    el.inpAcpUrl.placeholder =
      transport === "websocket"
        ? "ws://127.0.0.1:8080/acp"
        : "http://127.0.0.1:8080/acp";
  }
}

function escapeKeywordForDisplay(raw) {
  return String(raw)
    .replace(/\\/g, "\\\\")
    .replace(/\n/g, "\\n")
    .replace(/\r/g, "\\r")
    .replace(/\t/g, "\\t");
}

function unescapeKeywordInput(raw) {
  let out = "";
  for (let i = 0; i < raw.length; i += 1) {
    if (raw[i] === "\\" && i + 1 < raw.length) {
      const next = raw[i + 1];
      if (next === "n") {
        out += "\n";
        i += 1;
        continue;
      }
      if (next === "r") {
        out += "\r";
        i += 1;
        continue;
      }
      if (next === "t") {
        out += "\t";
        i += 1;
        continue;
      }
      if (next === "\\") {
        out += "\\";
        i += 1;
        continue;
      }
    }
    out += raw[i];
  }
  return out;
}

function ensureTtsSegmentation() {
  if (!state.settings) return null;
  if (!state.settings.tts || typeof state.settings.tts !== "object") {
    state.settings.tts = {};
  }
  if (!state.settings.tts.segmentation || typeof state.settings.tts.segmentation !== "object") {
    state.settings.tts.segmentation = { enabled: true, keywords: [] };
  }
  if (!Array.isArray(state.settings.tts.segmentation.keywords)) {
    state.settings.tts.segmentation.keywords = [];
  }
  return state.settings.tts.segmentation;
}

function renderSegmentationKeywords() {
  if (!el.ttsSegChips) return;
  const seg = state.settings?.tts?.segmentation;
  const enabled = Boolean(seg?.enabled ?? true);
  if (el.rowTtsSegKeywords) {
    el.rowTtsSegKeywords.hidden = !enabled;
  }

  const list = Array.isArray(seg?.keywords) ? seg.keywords : [];
  el.ttsSegChips.replaceChildren();
  if (list.length === 0) {
    const empty = document.createElement("span");
    empty.className = "keyword-empty";
    empty.textContent = "No keywords configured";
    el.ttsSegChips.appendChild(empty);
    return;
  }

  list.forEach((kw, idx) => {
    const chip = document.createElement("span");
    chip.className = "keyword-chip";
    chip.setAttribute("role", "listitem");

    const label = document.createElement("span");
    label.textContent = escapeKeywordForDisplay(kw);

    const rm = document.createElement("button");
    rm.type = "button";
    rm.className = "keyword-chip-remove";
    rm.setAttribute("aria-label", `Remove ${escapeKeywordForDisplay(kw)}`);
    rm.textContent = "×";
    rm.addEventListener("click", () => {
      const target = ensureTtsSegmentation();
      if (!target) return;
      const cur = target.keywords.slice();
      cur.splice(idx, 1);
      target.keywords = cur;
      renderSegmentationKeywords();
      scheduleSave();
    });

    chip.append(label, rm);
    el.ttsSegChips.appendChild(chip);
  });
}

function addSegmentationKeywordFromInput() {
  const target = ensureTtsSegmentation();
  if (!target || !el.inpTtsSegKeyword) return;
  const raw = el.inpTtsSegKeyword.value;
  if (!raw) return;
  const decoded = unescapeKeywordInput(raw);
  if (!decoded) return;

  const cur = target.keywords.slice();
  if (!cur.includes(decoded)) {
    cur.push(decoded);
    target.keywords = cur;
    renderSegmentationKeywords();
    scheduleSave();
  }
  el.inpTtsSegKeyword.value = "";
}

function syncTtsProviderFields(protocolRaw) {
  const proto = TTS_PROVIDER_META[protocolRaw] ? protocolRaw : "openai";
  const meta = TTS_PROVIDER_META[proto];

  for (const row of document.querySelectorAll("[data-tts-protocols]")) {
    const allowed = String(row.dataset.ttsProtocols || "")
      .split(",")
      .map((s) => s.trim());
    row.hidden = !allowed.includes(proto);
  }

  if (el.inpTtsUrl) el.inpTtsUrl.placeholder = meta.url;
  if (el.lblTtsApiKey) el.lblTtsApiKey.textContent = meta.apiKeyLabel;
  if (el.inpTtsApiKey) el.inpTtsApiKey.placeholder = meta.apiKeyPlaceholder;
  if (el.inpTtsModel && meta.model) el.inpTtsModel.placeholder = meta.model;
  if (el.lblTtsVoice) el.lblTtsVoice.textContent = meta.voiceLabel;
  if (el.inpTtsVoice) el.inpTtsVoice.placeholder = meta.voicePlaceholder;
  if (el.inpTtsLanguage && meta.language) el.inpTtsLanguage.placeholder = meta.language;
}

function getByPath(obj, path) {
  return path.split(".").reduce((acc, part) => (acc == null ? undefined : acc[part]), obj);
}

function setByPath(obj, path, value) {
  const parts = path.split(".");
  let cur = obj;
  for (let i = 0; i < parts.length - 1; i += 1) {
    const key = parts[i];
    if (typeof cur[key] !== "object" || cur[key] === null) {
      cur[key] = {};
    }
    cur = cur[key];
  }
  cur[parts[parts.length - 1]] = value;
}

function flashButtonLabel(btn, tempLabel, baseLabel, durationMs = 1200) {
  if (!btn) return;
  btn.textContent = tempLabel;
  setTimeout(() => {
    btn.textContent = baseLabel;
  }, durationMs);
}

async function apiJson(url, options = {}) {
  const res = await fetch(url, options);
  const text = await res.text();
  let parsed = null;
  if (text) {
    try {
      parsed = JSON.parse(text);
    } catch {
      parsed = null;
    }
  }
  if (!res.ok) {
    const msg = parsed?.error?.message || `HTTP ${res.status}`;
    throw new Error(msg);
  }
  return parsed;
}

function syncOutputs(settings) {
  if (!settings) return;
  if (el.outScale) {
    el.outScale.textContent = Number(settings.model?.scale ?? 1).toFixed(2);
  }
  if (el.outOpacity) {
    el.outOpacity.textContent = Number(settings.window?.opacity ?? 1).toFixed(2);
  }
  if (el.outActiveFps) {
    el.outActiveFps.textContent = String(settings.performance?.active_fps ?? 60);
  }
  if (el.outIdleFps) {
    el.outIdleFps.textContent = String(settings.performance?.idle_fps ?? 20);
  }
  if (el.outTtsSpeed) {
    el.outTtsSpeed.textContent = Number(settings.tts?.speed ?? 1).toFixed(2);
  }
  if (el.outTtsVolume) {
    el.outTtsVolume.textContent = Number(settings.tts?.volume ?? 1).toFixed(2);
  }
}

function populateControls(settings) {
  if (!settings) return;
  const active = document.activeElement;

  for (const input of document.querySelectorAll("[data-str]")) {
    if (input === active) continue;
    const val = getByPath(settings, input.dataset.str);
    input.value = val == null ? "" : String(val);
  }

  for (const input of document.querySelectorAll("[data-num]")) {
    if (input === active) continue;
    const val = getByPath(settings, input.dataset.num);
    if (typeof val === "number") input.value = String(val);
  }

  for (const input of document.querySelectorAll("[data-int]")) {
    if (input === active) continue;
    const val = getByPath(settings, input.dataset.int);
    if (typeof val === "number") input.value = String(Math.round(val));
  }

  for (const input of document.querySelectorAll("[data-bool]")) {
    const val = getByPath(settings, input.dataset.bool);
    input.checked = Boolean(val);
  }

  syncOutputs(settings);
  syncAcpTransportFields(settings.acp?.transport);
  syncTtsProviderFields(settings.tts?.protocol);
  renderSegmentationKeywords();
}

function applyConfigEnvelope(envelope) {
  if (!envelope) return;
  if (typeof envelope.revision === "number") {
    state.revision = envelope.revision;
  }
  if (envelope.settings) {
    state.settings = envelope.settings;
    populateControls(state.settings);
  }
}

function applyAvatarsEnvelope(envelope) {
  if (!envelope) return;
  if (typeof envelope.revision === "number") {
    state.revision = envelope.revision;
  }
  if (Array.isArray(envelope.avatars)) {
    state.avatars = envelope.avatars;
  }
  if (envelope.settings) {
    state.settings = envelope.settings;
    populateControls(state.settings);
  }
  renderAvatarTrack();
}

function renderAvatarTrack() {
  if (!el.avatarTrack) return;
  el.avatarTrack.replaceChildren();

  for (const item of state.avatars) {
    const card = document.createElement("div");
    card.className = `avatar-card${item.active ? " active" : ""}`;
    card.setAttribute("role", "button");
    card.setAttribute("tabindex", "0");
    card.setAttribute("aria-pressed", String(Boolean(item.active)));

    const thumbWrap = document.createElement("div");
    thumbWrap.className = "avatar-thumb-wrap";

    const img = document.createElement("img");
    img.className = "avatar-thumb";
    img.loading = "lazy";
    img.alt = item.name || "Avatar preview";
    img.src = `/api/avatars/thumb?id=${encodeURIComponent(item.id)}&rev=${state.revision}`;
    thumbWrap.appendChild(img);

    const meta = document.createElement("div");
    meta.className = "avatar-meta";

    const nameSpan = document.createElement("span");
    nameSpan.className = "avatar-name";
    nameSpan.textContent = item.name || "Avatar";
    nameSpan.title = item.name || "Avatar";

    const badgeSpan = document.createElement("span");
    badgeSpan.className = "avatar-badge";
    badgeSpan.textContent = item.kind === "vrm" ? "vrm" : "live2d";

    meta.append(nameSpan, badgeSpan);
    card.append(thumbWrap, meta);

    if (!item.builtin) {
      const removeBtn = document.createElement("button");
      removeBtn.type = "button";
      removeBtn.className = "avatar-remove";
      removeBtn.title = `Remove ${item.name}`;
      removeBtn.setAttribute("aria-label", `Remove ${item.name}`);
      removeBtn.textContent = "×";
      removeBtn.addEventListener("click", (ev) => {
        ev.stopPropagation();
        deleteAvatar(item.id);
      });
      card.appendChild(removeBtn);
    }

    const activate = () => {
      selectAvatar(item.id);
    };
    card.addEventListener("click", activate);
    card.addEventListener("keydown", (ev) => {
      if (ev.key === "Enter" || ev.key === " ") {
        ev.preventDefault();
        activate();
      }
    });

    el.avatarTrack.appendChild(card);
  }
}

async function selectAvatar(id) {
  try {
    const env = await apiJson("/api/avatars/select", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id }),
    });
    applyAvatarsEnvelope(env);
  } catch (err) {
    console.error("Select failed:", err);
  }
}

async function deleteAvatar(id) {
  try {
    const env = await apiJson(`/api/avatars?id=${encodeURIComponent(id)}`, {
      method: "DELETE",
    });
    applyAvatarsEnvelope(env);
  } catch (err) {
    console.error("Remove failed:", err);
  }
}

function setUploadingUi(busy, labelText = "Add avatar") {
  state.uploading = busy;
  if (el.uploadLabel) {
    el.uploadLabel.textContent = labelText;
  }
  if (el.uploadFileBtn) el.uploadFileBtn.disabled = busy;
}

async function uploadSingleFile(file) {
  setUploadingUi(true, "Uploading...");
  try {
    const env = await apiJson(`/api/avatars/upload?name=${encodeURIComponent(file.name)}`, {
      method: "POST",
      headers: { "Content-Type": "application/octet-stream" },
      body: file,
    });
    applyAvatarsEnvelope(env);
  } catch (err) {
    console.error("Upload failed:", err);
  } finally {
    setUploadingUi(false, "Add avatar");
  }
}

function deriveUniqueFolderSlug(rawName) {
  const base =
    String(rawName || "live2d-skin")
      .toLowerCase()
      .replace(/\.model3\.json$/i, "")
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
      .slice(0, 44) || "live2d-skin";

  const taken = (slug) =>
    state.avatars.some((item) => typeof item.id === "string" && item.id.startsWith(`live2d:${slug}/`));

  if (!taken(base)) return base;
  for (let i = 2; i < 1000; i += 1) {
    const candidate = `${base}-${i}`;
    if (!taken(candidate)) return candidate;
  }
  return `${base}-${Date.now().toString(36)}`;
}

function shouldSkipMetadataFile(relPath) {
  const norm = relPath.replace(/\\/g, "/").replace(/^\/+|\/+$/g, "");
  if (!norm) return true;
  if (norm.startsWith("__MACOSX/")) return true;
  const parts = norm.split("/");
  const base = parts[parts.length - 1];
  if (base === ".DS_Store" || base.startsWith("._")) return true;
  return parts.some((seg) => !seg || seg === "." || seg === "..");
}

async function uploadFolderEntries(folderName, entries) {
  const cleanEntries = entries
    .map(({ file, relPath }) => ({
      file,
      relPath: relPath.replace(/\\/g, "/").replace(/^\/+|\/+$/g, ""),
    }))
    .filter(({ relPath }) => !shouldSkipMetadataFile(relPath));

  if (cleanEntries.length === 0) return;

  const slug = deriveUniqueFolderSlug(folderName);
  setUploadingUi(true, "Uploading...");

  try {
    for (let i = 0; i < cleanEntries.length; i += 1) {
      const { file, relPath } = cleanEntries[i];
      const encodedRel = relPath
        .split("/")
        .map((seg) => encodeURIComponent(seg))
        .join("/");
      await apiJson(`/api/avatars/folder/${encodeURIComponent(slug)}/${encodedRel}`, {
        method: "PUT",
        headers: { "Content-Type": "application/octet-stream" },
        body: file,
      });
    }

    const env = await apiJson(`/api/avatars/finalize-folder?slug=${encodeURIComponent(slug)}`, {
      method: "POST",
    });
    applyAvatarsEnvelope(env);
  } catch (err) {
    console.error("Folder upload failed:", err);
  } finally {
    setUploadingUi(false, "Add avatar");
  }
}

function readEntryFile(fileEntry) {
  return new Promise((resolve, reject) => {
    fileEntry.file(resolve, reject);
  });
}

function readAllDirectoryBatch(reader) {
  return new Promise((resolve, reject) => {
    reader.readEntries(resolve, reject);
  });
}

async function collectDirectoryEntries(dirEntry, prefix = "") {
  const out = [];
  const reader = dirEntry.createReader();
  while (true) {
    const batch = await readAllDirectoryBatch(reader);
    if (!batch || batch.length === 0) break;
    for (const child of batch) {
      const childRel = prefix ? `${prefix}/${child.name}` : child.name;
      if (child.isFile) {
        const file = await readEntryFile(child);
        out.push({ file, relPath: childRel });
      } else if (child.isDirectory) {
        const nested = await collectDirectoryEntries(child, childRel);
        out.push(...nested);
      }
    }
  }
  return out;
}

function scheduleSave() {
  if (state.saveTimer) {
    clearTimeout(state.saveTimer);
  }
  state.saveTimer = setTimeout(() => {
    state.saveTimer = null;
    flushSave();
  }, 160);
}

async function flushSave() {
  if (!state.settings) return false;
  if (state.saving) {
    state.pendingSave = true;
    return false;
  }
  state.saving = true;
  let ok = false;
  try {
    const env = await apiJson("/api/config", {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(state.settings),
    });
    // Only adopt the server revision here. Replacing state.settings with the
    // echoed envelope would clobber edits made while the PUT was in flight.
    if (env && typeof env.revision === "number") {
      state.revision = env.revision;
    }
    ok = true;
  } catch (err) {
    console.error("Save failed:", err);
  } finally {
    state.saving = false;
    if (state.pendingSave) {
      state.pendingSave = false;
      flushSave();
    }
  }
  return ok;
}

function bindControls() {
  for (const input of document.querySelectorAll("[data-num]")) {
    input.addEventListener("input", () => {
      if (!state.settings) return;
      const val = Number.parseFloat(input.value);
      if (Number.isFinite(val)) {
        setByPath(state.settings, input.dataset.num, val);
        syncOutputs(state.settings);
        scheduleSave();
      }
    });
  }

  for (const input of document.querySelectorAll("[data-int]")) {
    input.addEventListener("input", () => {
      if (!state.settings) return;
      const val = Number.parseInt(input.value, 10);
      if (Number.isFinite(val)) {
        setByPath(state.settings, input.dataset.int, val);
        syncOutputs(state.settings);
        scheduleSave();
      }
    });
  }

  for (const input of document.querySelectorAll("[data-bool]")) {
    input.addEventListener("change", () => {
      if (!state.settings) return;
      setByPath(state.settings, input.dataset.bool, input.checked);
      if (input.dataset.bool === "tts.segmentation.enabled") {
        renderSegmentationKeywords();
      }
      scheduleSave();
    });
  }

  el.btnTtsSegAdd?.addEventListener("click", addSegmentationKeywordFromInput);
  el.inpTtsSegKeyword?.addEventListener("keydown", (ev) => {
    if (ev.key === "Enter") {
      ev.preventDefault();
      addSegmentationKeywordFromInput();
    }
  });

  for (const input of document.querySelectorAll("[data-str]")) {
    const onStrChange = () => {
      if (!state.settings) return;
      setByPath(state.settings, input.dataset.str, input.value);
      if (input.dataset.str === "acp.transport") {
        syncAcpTransportFields(input.value);
      } else if (input.dataset.str === "tts.protocol") {
        syncTtsProviderFields(input.value);
      }
      scheduleSave();
    };
    input.addEventListener("input", onStrChange);
    if (input.tagName === "SELECT") {
      input.addEventListener("change", onStrChange);
    }
  }

  el.btnTtsTest?.addEventListener("click", async () => {
    try {
      if (state.saveTimer) {
        clearTimeout(state.saveTimer);
        state.saveTimer = null;
      }
      await flushSave();
      const text = (el.inpTtsTest?.value || "").trim() || "Hello! Testing puppet voice output.";
      await apiJson("/api/tts/test", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ text }),
      });
      flashButtonLabel(el.btnTtsTest, "Queued", "Test");
    } catch (err) {
      console.error("TTS test failed:", err);
      flashButtonLabel(el.btnTtsTest, "Failed", "Test");
    }
  });

  el.btnReload?.addEventListener("click", async () => {
    try {
      const [cfgEnv, avEnv] = await Promise.all([
        apiJson("/api/config/reload", { method: "POST" }),
        apiJson("/api/avatars"),
      ]);
      applyConfigEnvelope(cfgEnv);
      applyAvatarsEnvelope(avEnv);
      flashButtonLabel(el.btnReload, "Reloaded", "Reload");
    } catch (err) {
      console.error("Reload failed:", err);
      flashButtonLabel(el.btnReload, "Failed", "Reload");
    }
  });

  el.btnSave?.addEventListener("click", async () => {
    if (state.saveTimer) {
      clearTimeout(state.saveTimer);
      state.saveTimer = null;
    }
    const ok = await flushSave();
    flashButtonLabel(el.btnSave, ok ? "Saved" : "Failed", "Save");
  });
}

function bindUploadDrawer() {
  el.uploadFileBtn?.addEventListener("click", () => {
    if (!state.uploading) el.fileInput?.click();
  });

  el.fileInput?.addEventListener("change", async () => {
    const files = Array.from(el.fileInput.files || []);
    el.fileInput.value = "";
    for (const file of files) {
      await uploadSingleFile(file);
    }
  });

  const dropZone = el.drawer || el.uploadTile;
  if (!dropZone) return;

  let dragDepth = 0;
  dropZone.addEventListener("dragenter", (ev) => {
    ev.preventDefault();
    dragDepth += 1;
    el.uploadTile?.classList.add("dragover");
  });

  dropZone.addEventListener("dragover", (ev) => {
    ev.preventDefault();
    if (ev.dataTransfer) ev.dataTransfer.dropEffect = "copy";
    el.uploadTile?.classList.add("dragover");
  });

  dropZone.addEventListener("dragleave", (ev) => {
    ev.preventDefault();
    dragDepth = Math.max(0, dragDepth - 1);
    if (dragDepth === 0) {
      el.uploadTile?.classList.remove("dragover");
    }
  });

  dropZone.addEventListener("drop", async (ev) => {
    ev.preventDefault();
    dragDepth = 0;
    el.uploadTile?.classList.remove("dragover");
    if (state.uploading || !ev.dataTransfer) return;

    const fsEntries = Array.from(ev.dataTransfer.items || [])
      .map((item) => (typeof item.webkitGetAsEntry === "function" ? item.webkitGetAsEntry() : null))
      .filter(Boolean);
    const droppedFiles = Array.from(ev.dataTransfer.files || []);

    const dirEntry = fsEntries.find((entry) => entry.isDirectory);
    if (dirEntry) {
      const collected = await collectDirectoryEntries(dirEntry);
      await uploadFolderEntries(dirEntry.name, collected);
      return;
    }

    if (droppedFiles.length > 1 && droppedFiles.some((f) => /\.model3\.json$/i.test(f.name))) {
      const m3 = droppedFiles.find((f) => /\.model3\.json$/i.test(f.name));
      const folderLabel = m3 ? m3.name.replace(/\.model3\.json$/i, "") : "live2d-skin";
      const entries = droppedFiles.map((file) => ({ file, relPath: file.name }));
      await uploadFolderEntries(folderLabel, entries);
      return;
    }

    for (const file of droppedFiles) {
      await uploadSingleFile(file);
    }
  });
}

async function bootstrap() {
  bindControls();
  bindUploadDrawer();
  try {
    const [cfgEnv, avEnv] = await Promise.all([apiJson("/api/config"), apiJson("/api/avatars")]);
    applyConfigEnvelope(cfgEnv);
    applyAvatarsEnvelope(avEnv);
  } catch (err) {
    console.error("Bootstrap error:", err);
  }
}

bootstrap();
