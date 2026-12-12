const state = {
  settings: null,
  status: null,
  avatars: [],
  revision: 0,
  saveTimer: null,
  saving: false,
  uploading: false,
  pendingSave: false,
  lastActionNote: "",
  lastActionUntil: 0,
};

const el = {
  drawer: document.getElementById("avatar-drawer"),
  uploadTile: document.getElementById("upload-tile"),
  uploadFileBtn: document.getElementById("upload-file-btn"),
  uploadFolderBtn: document.getElementById("upload-folder-btn"),
  uploadLabel: document.getElementById("upload-label"),
  fileInput: document.getElementById("file-input"),
  folderInput: document.getElementById("folder-input"),
  avatarTrack: document.getElementById("avatar-track"),
  outScale: document.getElementById("out-scale"),
  outOpacity: document.getElementById("out-opacity"),
  outActiveFps: document.getElementById("out-active-fps"),
  outIdleFps: document.getElementById("out-idle-fps"),
  emotionPills: document.getElementById("emotion-pills"),
  statusLine: document.getElementById("status-line"),
  btnResetView: document.getElementById("act-reset-view"),
  btnReload: document.getElementById("act-reload"),
  btnResetConfig: document.getElementById("act-reset-config"),
  btnShutdown: document.getElementById("act-shutdown"),
};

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

function setStatusNote(message, durationMs = 2600) {
  state.lastActionNote = message;
  state.lastActionUntil = Date.now() + durationMs;
  renderStatusLine();
}

function renderStatusLine() {
  if (!el.statusLine) return;
  if (state.uploading) {
    el.statusLine.textContent = state.lastActionNote || "Uploading avatar into ~/.config/puppet/...";
    return;
  }
  if (state.saving) {
    el.statusLine.textContent = "Writing config.toml...";
    return;
  }
  if (state.lastActionNote && Date.now() < state.lastActionUntil) {
    el.statusLine.textContent = state.lastActionNote;
    return;
  }
  const st = state.status;
  if (st) {
    const fps = typeof st.fps === "number" ? `${Math.round(st.fps)} fps` : "0 fps";
    const emo = st.emotion || "neutral";
    el.statusLine.textContent = `config.toml · rev ${state.revision} · ${fps} · ${emo}`;
  } else {
    el.statusLine.textContent = `Synchronized with config.toml · rev ${state.revision}`;
  }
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
    el.outScale.textContent = `${Number(settings.model?.scale ?? 1).toFixed(2)}×`;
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
}

function syncEmotionPills(activeEmotion) {
  if (!el.emotionPills || !activeEmotion) return;
  const target = String(activeEmotion).toLowerCase();
  for (const btn of el.emotionPills.querySelectorAll("[data-emotion]")) {
    btn.classList.toggle("active", btn.dataset.emotion === target);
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
  if (envelope.status) {
    state.status = envelope.status;
    syncEmotionPills(state.status.emotion);
  }
  renderStatusLine();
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
  renderStatusLine();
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
    badgeSpan.textContent = item.kind === "vrm" ? "VRM" : "LIVE2D";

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
        deleteAvatar(item.id, item.name);
      });
      card.appendChild(removeBtn);
    }

    const activate = () => {
      if (!item.active) {
        selectAvatar(item.id, item.name);
      }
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

async function selectAvatar(id, label) {
  try {
    const env = await apiJson("/api/avatars/select", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id }),
    });
    applyAvatarsEnvelope(env);
    setStatusNote(`Selected ${label || "avatar"}`);
  } catch (err) {
    setStatusNote(`Select failed: ${err.message}`, 4000);
  }
}

async function deleteAvatar(id, label) {
  try {
    const env = await apiJson(`/api/avatars?id=${encodeURIComponent(id)}`, {
      method: "DELETE",
    });
    applyAvatarsEnvelope(env);
    setStatusNote(`Removed ${label || "avatar"}`);
  } catch (err) {
    setStatusNote(`Remove failed: ${err.message}`, 4000);
  }
}

function setUploadingUi(busy, labelText = "Upload avatar") {
  state.uploading = busy;
  if (el.uploadLabel) {
    el.uploadLabel.textContent = labelText;
  }
  if (el.uploadFileBtn) el.uploadFileBtn.disabled = busy;
  if (el.uploadFolderBtn) el.uploadFolderBtn.disabled = busy;
  renderStatusLine();
}

async function uploadSingleFile(file) {
  setUploadingUi(true, "Uploading...");
  setStatusNote(`Uploading ${file.name}...`, 15000);
  try {
    const env = await apiJson(`/api/avatars/upload?name=${encodeURIComponent(file.name)}`, {
      method: "POST",
      headers: { "Content-Type": "application/octet-stream" },
      body: file,
    });
    applyAvatarsEnvelope(env);
    setStatusNote(`Uploaded ${file.name}`);
  } catch (err) {
    setStatusNote(`Upload failed: ${err.message}`, 5000);
  } finally {
    setUploadingUi(false, "Upload avatar");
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

  if (cleanEntries.length === 0) {
    setStatusNote("Folder contains no uploadable files", 4000);
    return;
  }

  const slug = deriveUniqueFolderSlug(folderName);
  setUploadingUi(true, "Uploading...");

  try {
    for (let i = 0; i < cleanEntries.length; i += 1) {
      const { file, relPath } = cleanEntries[i];
      setStatusNote(`Uploading ${folderName} (${i + 1}/${cleanEntries.length})...`, 20000);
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
    setStatusNote(`Uploaded ${folderName}`);
  } catch (err) {
    setStatusNote(`Folder upload failed: ${err.message}`, 5000);
  } finally {
    setUploadingUi(false, "Upload avatar");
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
  if (!state.settings) return;
  if (state.saving) {
    state.pendingSave = true;
    return;
  }
  state.saving = true;
  renderStatusLine();
  try {
    const env = await apiJson("/api/config", {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(state.settings),
    });
    applyConfigEnvelope(env);
  } catch (err) {
    setStatusNote(`Save failed: ${err.message}`, 4500);
  } finally {
    state.saving = false;
    renderStatusLine();
    if (state.pendingSave) {
      state.pendingSave = false;
      flushSave();
    }
  }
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
      scheduleSave();
    });
  }

  for (const input of document.querySelectorAll("[data-str]")) {
    input.addEventListener("input", () => {
      if (!state.settings) return;
      setByPath(state.settings, input.dataset.str, input.value);
      scheduleSave();
    });
  }

  if (el.emotionPills) {
    el.emotionPills.addEventListener("click", async (ev) => {
      const btn = ev.target.closest("[data-emotion]");
      if (!btn) return;
      const emotion = btn.dataset.emotion;
      syncEmotionPills(emotion);
      try {
        await apiJson("/api/runtime/emotion", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ emotion }),
        });
        setStatusNote(`Expression: ${emotion}`);
      } catch (err) {
        setStatusNote(`Expression failed: ${err.message}`, 3500);
      }
    });
  }

  el.btnResetView?.addEventListener("click", async () => {
    try {
      const env = await apiJson("/api/runtime/reset-view", { method: "POST" });
      applyConfigEnvelope(env);
      setStatusNote("Reset character framing");
    } catch (err) {
      setStatusNote(`Reset failed: ${err.message}`, 3500);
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
      setStatusNote("Reloaded config.toml");
    } catch (err) {
      setStatusNote(`Reload failed: ${err.message}`, 4000);
    }
  });

  el.btnResetConfig?.addEventListener("click", async () => {
    try {
      const cfgEnv = await apiJson("/api/config/reset", { method: "POST" });
      const avEnv = await apiJson("/api/avatars");
      applyConfigEnvelope(cfgEnv);
      applyAvatarsEnvelope(avEnv);
      setStatusNote("Restored default config.toml");
    } catch (err) {
      setStatusNote(`Defaults failed: ${err.message}`, 4000);
    }
  });

  el.btnShutdown?.addEventListener("click", async () => {
    try {
      await apiJson("/api/runtime/shutdown", { method: "POST" });
      setStatusNote("Shutting down puppet runtime...", 10000);
    } catch (err) {
      setStatusNote(`Shutdown failed: ${err.message}`, 4000);
    }
  });
}

function bindUploadDrawer() {
  el.uploadFileBtn?.addEventListener("click", () => {
    if (!state.uploading) el.fileInput?.click();
  });

  el.uploadFolderBtn?.addEventListener("click", () => {
    if (!state.uploading) el.folderInput?.click();
  });

  el.fileInput?.addEventListener("change", async () => {
    const files = Array.from(el.fileInput.files || []);
    el.fileInput.value = "";
    for (const file of files) {
      await uploadSingleFile(file);
    }
  });

  el.folderInput?.addEventListener("change", async () => {
    const files = Array.from(el.folderInput.files || []);
    el.folderInput.value = "";
    if (files.length === 0) return;

    const firstRel = (files[0].webkitRelativePath || files[0].name).replace(/\\/g, "/");
    const rootSeg = firstRel.includes("/") ? firstRel.split("/")[0] : "live2d-skin";

    const entries = files.map((file) => {
      const rawRel = (file.webkitRelativePath || file.name).replace(/\\/g, "/");
      const slash = rawRel.indexOf("/");
      const relPath = slash >= 0 ? rawRel.slice(slash + 1) : rawRel;
      return { file, relPath };
    });

    await uploadFolderEntries(rootSeg, entries);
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

async function pollStatus() {
  if (state.saving || state.uploading) return;
  try {
    const st = await apiJson("/api/status");
    state.status = st;
    syncEmotionPills(st.emotion);
    renderStatusLine();
  } catch {
    renderStatusLine();
  }
}

async function bootstrap() {
  bindControls();
  bindUploadDrawer();
  try {
    const [cfgEnv, avEnv] = await Promise.all([apiJson("/api/config"), apiJson("/api/avatars")]);
    applyConfigEnvelope(cfgEnv);
    applyAvatarsEnvelope(avEnv);
  } catch (err) {
    setStatusNote(`Connection error: ${err.message}`, 6000);
  }
  setInterval(pollStatus, 1500);
}

bootstrap();
