import { useCallback, useEffect, useMemo, useState } from "react";
import {
  AlertCircle,
  Bot,
  CheckCircle2,
  Monitor,
  Moon,
  RefreshCw,
  RotateCcw,
  Save,
  Sliders,
  Sparkles,
  Sun,
  Terminal,
  X,
} from "lucide-react";
import {
  NumberField,
  SelectField,
  SliderField,
  SwitchField,
  TextField,
} from "@/components/settings/SettingFields";
import { StatusStrip } from "@/components/settings/StatusStrip";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import { Separator } from "@/components/ui/separator";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  fetchHealth,
  fetchSettings,
  fetchStatus,
  previewEmotion,
  resetSettings,
  saveSettings,
} from "@/lib/api";
import {
  EMOTION_OPTIONS,
  type AcpMode,
  type AcpProtocolPreference,
  type AppSettings,
  type EmotionName,
  type MagicProfile,
  type ModelKind,
  type RuntimeStatus,
  type SettingsEnvelope,
} from "@/types/settings";

type FeedbackState = {
  kind: "success" | "error";
  message: string;
} | null;

export function App() {
  const [saved, setSaved] = useState<AppSettings | null>(null);
  const [draft, setDraft] = useState<AppSettings | null>(null);
  const [revision, setRevision] = useState<number>(0);
  const [serverPort, setServerPort] = useState<number | null>(null);
  const [configPath, setConfigPath] = useState<string>("");
  const [liveStatus, setLiveStatus] = useState<RuntimeStatus | null>(null);
  const [connected, setConnected] = useState<boolean>(false);
  const [loading, setLoading] = useState<boolean>(true);
  const [saving, setSaving] = useState<boolean>(false);
  const [resetting, setResetting] = useState<boolean>(false);
  const [previewing, setPreviewing] = useState<EmotionName | null>(null);
  const [feedback, setFeedback] = useState<FeedbackState>(null);
  const [darkMode, setDarkMode] = useState<boolean>(() => {
    if (typeof window === "undefined") return true;
    const stored = window.localStorage.getItem("puppet-theme");
    if (stored === "dark" || stored === "light") return stored === "dark";
    return window.matchMedia("(prefers-color-scheme: dark)").matches;
  });

  useEffect(() => {
    const root = document.documentElement;
    if (darkMode) {
      root.classList.add("dark");
    } else {
      root.classList.remove("dark");
    }
    window.localStorage.setItem("puppet-theme", darkMode ? "dark" : "light");
  }, [darkMode]);

  const applyEnvelope = useCallback((env: SettingsEnvelope) => {
    setSaved(env.settings);
    setDraft(env.settings);
    setRevision(env.revision);
    setConfigPath(env.config_path);
    setLiveStatus(env.status);
    setConnected(true);
  }, []);

  const loadAll = useCallback(async () => {
    setLoading(true);
    try {
      const [env, health] = await Promise.all([fetchSettings(), fetchHealth()]);
      applyEnvelope(env);
      setServerPort(health.port);
      setFeedback(null);
    } catch (err) {
      setConnected(false);
      const message = err instanceof Error ? err.message : "Failed to connect to Puppet config server";
      setFeedback({ kind: "error", message });
    } finally {
      setLoading(false);
    }
  }, [applyEnvelope]);

  useEffect(() => {
    void loadAll();
  }, [loadAll]);

  useEffect(() => {
    const timer = window.setInterval(() => {
      void fetchStatus()
        .then((nextStatus) => {
          setLiveStatus(nextStatus);
          setConnected(true);
        })
        .catch(() => {
          setConnected(false);
        });
    }, 1000);
    return () => window.clearInterval(timer);
  }, []);

  const isDirty = useMemo(() => {
    if (!saved || !draft) return false;
    return JSON.stringify(saved) !== JSON.stringify(draft);
  }, [saved, draft]);

  const updateModel = <K extends keyof AppSettings["model"]>(
    key: K,
    value: AppSettings["model"][K]
  ) => {
    setDraft((prev) => (prev ? { ...prev, model: { ...prev.model, [key]: value } } : prev));
  };

  const updateMotion = <K extends keyof AppSettings["motion"]>(
    key: K,
    value: AppSettings["motion"][K]
  ) => {
    setDraft((prev) => (prev ? { ...prev, motion: { ...prev.motion, [key]: value } } : prev));
  };

  const updateWindow = <K extends keyof AppSettings["window"]>(
    key: K,
    value: AppSettings["window"][K]
  ) => {
    setDraft((prev) => (prev ? { ...prev, window: { ...prev.window, [key]: value } } : prev));
  };

  const updatePerformance = <K extends keyof AppSettings["performance"]>(
    key: K,
    value: AppSettings["performance"][K]
  ) => {
    setDraft((prev) =>
      prev ? { ...prev, performance: { ...prev.performance, [key]: value } } : prev
    );
  };

  const updateAcp = <K extends keyof AppSettings["acp"]>(
    key: K,
    value: AppSettings["acp"][K]
  ) => {
    setDraft((prev) => (prev ? { ...prev, acp: { ...prev.acp, [key]: value } } : prev));
  };

  const handleSave = async () => {
    if (!draft) return;
    setSaving(true);
    try {
      const env = await saveSettings(draft);
      applyEnvelope(env);
      setFeedback({
        kind: "success",
        message: `Settings applied and persisted (revision #${env.revision}).`,
      });
    } catch (err) {
      const message = err instanceof Error ? err.message : "Failed to save settings";
      setFeedback({ kind: "error", message });
    } finally {
      setSaving(false);
    }
  };

  const handleReset = async () => {
    setResetting(true);
    try {
      const env = await resetSettings();
      applyEnvelope(env);
      setFeedback({
        kind: "success",
        message: `Reset all settings to defaults (revision #${env.revision}).`,
      });
    } catch (err) {
      const message = err instanceof Error ? err.message : "Failed to reset settings";
      setFeedback({ kind: "error", message });
    } finally {
      setResetting(false);
    }
  };

  const handlePreviewEmotion = async (emotion: EmotionName) => {
    setPreviewing(emotion);
    try {
      const res = await previewEmotion(emotion);
      setLiveStatus((prev) => (prev ? { ...prev, emotion: res.emotion } : prev));
      setFeedback({
        kind: "success",
        message: `Triggered "${res.emotion}" emotion preview.`,
      });
    } catch (err) {
      const message = err instanceof Error ? err.message : "Failed to preview emotion";
      setFeedback({ kind: "error", message });
    } finally {
      setPreviewing(null);
    }
  };

  return (
    <div className="min-h-screen bg-background text-foreground">
      <div className="mx-auto flex max-w-5xl flex-col gap-5 px-4 py-6 sm:px-6 lg:px-8">
        <header className="flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between">
          <div className="space-y-1">
            <div className="flex flex-wrap items-center gap-2">
              <h1 className="text-xl font-semibold tracking-tight">Puppet Settings</h1>
              <Badge variant={connected ? "default" : "destructive"}>
                {connected
                  ? serverPort
                    ? `127.0.0.1:${serverPort}`
                    : "Connected"
                  : "Disconnected"}
              </Badge>
              <Badge variant="outline" className="font-mono">
                rev #{revision}
              </Badge>
              {isDirty ? (
                <Badge variant="secondary">Unsaved changes</Badge>
              ) : null}
            </div>
            <p className="text-sm text-muted-foreground">
              Configure your desktop avatar runtime, motion drivers, window behavior, and ACP harness.
            </p>
          </div>

          <div className="flex flex-wrap items-center gap-2">
            <Button
              variant="outline"
              size="icon"
              onClick={() => setDarkMode((prev) => !prev)}
              aria-label="Toggle color theme"
              title="Toggle color theme"
            >
              {darkMode ? <Sun className="size-4" /> : <Moon className="size-4" />}
            </Button>
            <Button
              variant="outline"
              size="sm"
              onClick={() => void loadAll()}
              disabled={loading || saving || resetting}
            >
              <RefreshCw className={`size-3.5 ${loading ? "animate-spin" : ""}`} />
              Reload
            </Button>
            <Button
              variant="outline"
              size="sm"
              onClick={() => void handleReset()}
              disabled={loading || saving || resetting}
            >
              <RotateCcw className="size-3.5" />
              {resetting ? "Resetting..." : "Reset Defaults"}
            </Button>
            <Button
              size="sm"
              onClick={() => void handleSave()}
              disabled={!draft || saving || resetting || !isDirty}
            >
              <Save className="size-3.5" />
              {saving ? "Applying..." : "Apply & Save"}
            </Button>
          </div>
        </header>

        {feedback ? (
          <div
            role="status"
            className={`flex items-center justify-between gap-3 rounded-lg border px-3.5 py-2.5 text-sm ${
              feedback.kind === "error"
                ? "border-destructive/40 bg-destructive/10 text-destructive"
                : "border-emerald-500/30 bg-emerald-500/10 text-emerald-700 dark:text-emerald-300"
            }`}
          >
            <div className="flex items-center gap-2">
              {feedback.kind === "error" ? (
                <AlertCircle className="size-4 shrink-0" />
              ) : (
                <CheckCircle2 className="size-4 shrink-0" />
              )}
              <span>{feedback.message}</span>
            </div>
            <button
              type="button"
              onClick={() => setFeedback(null)}
              className="rounded p-0.5 opacity-70 hover:opacity-100"
              aria-label="Dismiss message"
            >
              <X className="size-4" />
            </button>
          </div>
        ) : null}

        <StatusStrip status={liveStatus} configPath={configPath} connected={connected} />

        {!draft ? (
          <Card>
            <CardContent className="py-12 text-center text-sm text-muted-foreground">
              {loading
                ? "Loading Puppet runtime configuration..."
                : "Unable to load settings from the Puppet server. Ensure the desktop app is running and click Reload."}
            </CardContent>
          </Card>
        ) : (
          <Tabs defaultValue="model" className="gap-4">
            <TabsList className="grid w-full grid-cols-2 sm:grid-cols-4">
              <TabsTrigger value="model">
                <Bot className="size-3.5" />
                Model &amp; Emotions
              </TabsTrigger>
              <TabsTrigger value="motion">
                <Sparkles className="size-3.5" />
                Motion &amp; Magic
              </TabsTrigger>
              <TabsTrigger value="window">
                <Monitor className="size-3.5" />
                Window &amp; Perf
              </TabsTrigger>
              <TabsTrigger value="acp">
                <Terminal className="size-3.5" />
                ACP &amp; Config
              </TabsTrigger>
            </TabsList>

            <TabsContent value="model" className="space-y-4">
              <Card>
                <CardHeader>
                  <CardTitle>Avatar Model &amp; Framing</CardTitle>
                  <CardDescription>
                    Select a Live2D or VRM character asset and tune stage scale, offset, and camera framing.
                  </CardDescription>
                </CardHeader>
                <CardContent className="space-y-4">
                  <div className="grid gap-4 sm:grid-cols-2">
                    <SelectField<ModelKind>
                      id="model-kind"
                      label="Model Backend"
                      value={draft.model.kind}
                      options={[
                        { value: "live2d", label: "Live2D (Cubism)" },
                        { value: "vrm", label: "VRM (glTF 2.0)" },
                      ]}
                      onValueChange={(v) => updateModel("kind", v)}
                    />
                    <TextField
                      id="cubism-lib-path"
                      label="Cubism Core Library Path"
                      placeholder="Auto-detected libLive2DCubismCore.so"
                      value={draft.model.cubism_lib_path}
                      onChange={(v) => updateModel("cubism_lib_path", v)}
                    />
                  </div>

                  <TextField
                    id="model-path"
                    label="Model File Path"
                    placeholder="Leave empty for default Hiyori fallback"
                    description="Path to a .model3.json (Live2D) or .vrm / .glb (VRM) file."
                    value={draft.model.model_path}
                    onChange={(v) => updateModel("model_path", v)}
                  />

                  <Separator />

                  <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
                    <SliderField
                      id="model-scale"
                      label="Scale"
                      value={draft.model.scale}
                      min={0.25}
                      max={4.0}
                      step={0.05}
                      unit="x"
                      onValueChange={(v) => updateModel("scale", v)}
                    />
                    <SliderField
                      id="model-offset-x"
                      label="Offset X"
                      value={draft.model.offset_x}
                      min={-2.0}
                      max={2.0}
                      step={0.05}
                      onValueChange={(v) => updateModel("offset_x", v)}
                    />
                    <SliderField
                      id="model-offset-y"
                      label="Offset Y"
                      value={draft.model.offset_y}
                      min={-2.0}
                      max={2.0}
                      step={0.05}
                      onValueChange={(v) => updateModel("offset_y", v)}
                    />
                    <SliderField
                      id="model-cam-dist"
                      label="Camera Distance"
                      value={draft.model.camera_distance}
                      min={0.5}
                      max={10.0}
                      step={0.1}
                      decimals={1}
                      onValueChange={(v) => updateModel("camera_distance", v)}
                    />
                    <SliderField
                      id="model-cam-fov"
                      label="Camera FOV"
                      value={draft.model.camera_fov_deg}
                      min={15}
                      max={90}
                      step={1}
                      decimals={0}
                      unit="°"
                      onValueChange={(v) => updateModel("camera_fov_deg", v)}
                    />
                  </div>
                </CardContent>
              </Card>

              <Card>
                <CardHeader>
                  <CardTitle>Live Emotion Preview</CardTitle>
                  <CardDescription>
                    Trigger an expression immediately on the running avatar without modifying saved defaults.
                  </CardDescription>
                </CardHeader>
                <CardContent className="flex flex-wrap gap-2">
                  {EMOTION_OPTIONS.map((emo) => {
                    const isActive = liveStatus?.emotion === emo.value;
                    return (
                      <Button
                        key={emo.value}
                        variant={isActive ? "default" : "outline"}
                        size="sm"
                        disabled={previewing !== null}
                        onClick={() => void handlePreviewEmotion(emo.value)}
                      >
                        {emo.label}
                      </Button>
                    );
                  })}
                </CardContent>
              </Card>
            </TabsContent>

            <TabsContent value="motion" className="space-y-4">
              <Card>
                <CardHeader>
                  <CardTitle>Procedural Motion &amp; Lip-Sync</CardTitle>
                  <CardDescription>
                    Control autonomous blinking, cursor gaze tracking, MAGIC motion synthesis, and lip-sync cadence.
                  </CardDescription>
                </CardHeader>
                <CardContent className="space-y-4">
                  <div className="grid gap-3 sm:grid-cols-2">
                    <SwitchField
                      id="auto-blink"
                      label="Auto Blink"
                      description="Natural periodic eye blinks during idle and speech."
                      checked={draft.motion.auto_blink}
                      onCheckedChange={(v) => updateMotion("auto_blink", v)}
                    />
                    <SwitchField
                      id="eye-saccades"
                      label="Eye Saccades"
                      description="Subtle micro-glances when gaze is idle."
                      checked={draft.motion.eye_saccades}
                      onCheckedChange={(v) => updateMotion("eye_saccades", v)}
                    />
                    <SwitchField
                      id="cursor-tracking"
                      label="Cursor Tracking"
                      description="Follow mouse pointer across the stage viewport."
                      checked={draft.motion.cursor_tracking}
                      onCheckedChange={(v) => updateMotion("cursor_tracking", v)}
                    />
                    <SwitchField
                      id="idle-breathing"
                      label="Idle Breathing"
                      description="Smooth sinusoidal chest and body breathing motion."
                      checked={draft.motion.idle_breathing}
                      onCheckedChange={(v) => updateMotion("idle_breathing", v)}
                    />
                    <SwitchField
                      id="magic-enabled"
                      label="MAGIC Motion Driver"
                      description="AR-HMM and VAR procedural head and upper-body motion."
                      checked={draft.motion.magic_enabled}
                      onCheckedChange={(v) => updateMotion("magic_enabled", v)}
                    />
                    <SwitchField
                      id="lipsync-enabled"
                      label="Lip-Sync Cadence"
                      description="Animate mouth shapes from streaming ACP agent text."
                      checked={draft.motion.lipsync_enabled}
                      onCheckedChange={(v) => updateMotion("lipsync_enabled", v)}
                    />
                    <SwitchField
                      id="beat-sync-enabled"
                      label="Beat Sync"
                      description="Accentuate head motion on rhythmic audio beats."
                      checked={draft.motion.beat_sync_enabled}
                      onCheckedChange={(v) => updateMotion("beat_sync_enabled", v)}
                    />
                  </div>

                  <Separator />

                  <div className="grid gap-4 sm:grid-cols-3">
                    <SelectField<MagicProfile>
                      id="magic-profile"
                      label="MAGIC Motion Profile"
                      value={draft.motion.magic_profile}
                      options={[
                        { value: "idle_calm", label: "Idle Calm" },
                        { value: "speaking_excited", label: "Speaking Excited" },
                      ]}
                      onValueChange={(v) => updateMotion("magic_profile", v)}
                    />
                    <SliderField
                      id="lipsync-gain"
                      label="Lip-Sync Gain"
                      value={draft.motion.lipsync_gain}
                      min={0.1}
                      max={3.0}
                      step={0.05}
                      onValueChange={(v) => updateMotion("lipsync_gain", v)}
                    />
                    <SliderField
                      id="lipsync-cap"
                      label="Lip-Sync Cap"
                      value={draft.motion.lipsync_cap}
                      min={0.1}
                      max={1.0}
                      step={0.05}
                      onValueChange={(v) => updateMotion("lipsync_cap", v)}
                    />
                  </div>
                </CardContent>
              </Card>
            </TabsContent>

            <TabsContent value="window" className="space-y-4">
              <Card>
                <CardHeader>
                  <CardTitle>Desktop Window &amp; Hit-Testing</CardTitle>
                  <CardDescription>
                    Adjust transparent overlay geometry, click-through behavior, and presence bubble visibility.
                  </CardDescription>
                </CardHeader>
                <CardContent className="space-y-4">
                  <div className="grid gap-3 sm:grid-cols-4">
                    <NumberField
                      id="win-width"
                      label="Width (px)"
                      value={draft.window.width}
                      min={160}
                      max={3840}
                      onChange={(v) => updateWindow("width", Math.round(v))}
                    />
                    <NumberField
                      id="win-height"
                      label="Height (px)"
                      value={draft.window.height}
                      min={160}
                      max={2160}
                      onChange={(v) => updateWindow("height", Math.round(v))}
                    />
                    <NumberField
                      id="win-pos-x"
                      label="Position X"
                      value={draft.window.pos_x}
                      min={-4096}
                      max={8192}
                      onChange={(v) => updateWindow("pos_x", Math.round(v))}
                    />
                    <NumberField
                      id="win-pos-y"
                      label="Position Y"
                      value={draft.window.pos_y}
                      min={-4096}
                      max={8192}
                      onChange={(v) => updateWindow("pos_y", Math.round(v))}
                    />
                  </div>

                  <div className="grid gap-3 sm:grid-cols-2">
                    <SwitchField
                      id="always-on-top"
                      label="Always On Top"
                      description="Pin the avatar window above other desktop windows."
                      checked={draft.window.always_on_top}
                      onCheckedChange={(v) => updateWindow("always_on_top", v)}
                    />
                    <SwitchField
                      id="click-through"
                      label="Click-Through Mode"
                      description="Pass pointer events through transparent regions."
                      checked={draft.window.click_through}
                      onCheckedChange={(v) => updateWindow("click_through", v)}
                    />
                    <SwitchField
                      id="borderless"
                      label="Frameless Window"
                      description="Hide native OS titlebar and window decorations."
                      checked={draft.window.borderless}
                      onCheckedChange={(v) => updateWindow("borderless", v)}
                    />
                    <SwitchField
                      id="show-bubble"
                      label="Show Presence Bubble"
                      description="Display concise ACP thinking and notice bubbles."
                      checked={draft.window.show_bubble}
                      onCheckedChange={(v) => updateWindow("show_bubble", v)}
                    />
                  </div>

                  <div className="grid gap-3 sm:grid-cols-2">
                    <SliderField
                      id="win-opacity"
                      label="Window Opacity"
                      value={draft.window.opacity}
                      min={0.1}
                      max={1.0}
                      step={0.02}
                      onValueChange={(v) => updateWindow("opacity", v)}
                    />
                    <SliderField
                      id="win-alpha-threshold"
                      label="Alpha Hit-Test Cutout"
                      value={draft.window.alpha_threshold}
                      min={0.0}
                      max={0.95}
                      step={0.01}
                      onValueChange={(v) => updateWindow("alpha_threshold", v)}
                    />
                  </div>
                </CardContent>
              </Card>

              <Card>
                <CardHeader>
                  <CardTitle className="flex items-center gap-2">
                    <Sliders className="size-4" />
                    Adaptive Frame Pacer
                  </CardTitle>
                  <CardDescription>
                    Balance visual smoothness and GPU usage across active, idle, and occluded states.
                  </CardDescription>
                </CardHeader>
                <CardContent className="space-y-4">
                  <div className="grid gap-3 sm:grid-cols-3">
                    <SliderField
                      id="perf-active-fps"
                      label="Active FPS"
                      value={draft.performance.active_fps}
                      min={15}
                      max={240}
                      step={1}
                      decimals={0}
                      onValueChange={(v) => updatePerformance("active_fps", Math.round(v))}
                    />
                    <SliderField
                      id="perf-idle-fps"
                      label="Idle FPS"
                      value={draft.performance.idle_fps}
                      min={1}
                      max={Math.max(1, draft.performance.active_fps)}
                      step={1}
                      decimals={0}
                      onValueChange={(v) => updatePerformance("idle_fps", Math.round(v))}
                    />
                    <SliderField
                      id="perf-idle-timeout"
                      label="Idle Timeout"
                      value={draft.performance.idle_timeout_sec}
                      min={0.2}
                      max={60.0}
                      step={0.2}
                      decimals={1}
                      unit="s"
                      onValueChange={(v) => updatePerformance("idle_timeout_sec", v)}
                    />
                  </div>

                  <div className="grid gap-3 sm:grid-cols-2">
                    <SwitchField
                      id="pause-occluded"
                      label="Pause When Occluded"
                      description="Drop to 0 FPS when minimized or covered."
                      checked={draft.performance.pause_when_occluded}
                      onCheckedChange={(v) => updatePerformance("pause_when_occluded", v)}
                    />
                    <SwitchField
                      id="pause-fullscreen"
                      label="Pause On Fullscreen"
                      description="Throttle rendering while a fullscreen app is active."
                      checked={draft.performance.pause_on_fullscreen}
                      onCheckedChange={(v) => updatePerformance("pause_on_fullscreen", v)}
                    />
                  </div>
                </CardContent>
              </Card>
            </TabsContent>

            <TabsContent value="acp" className="space-y-4">
              <Card>
                <CardHeader>
                  <CardTitle>ACP Harness Transport</CardTitle>
                  <CardDescription>
                    Configure how Puppet connects to external Agent Client Protocol v1 and v2 harnesses.
                  </CardDescription>
                </CardHeader>
                <CardContent className="space-y-4">
                  <div className="grid gap-4 sm:grid-cols-2">
                    <SelectField<AcpMode>
                      id="acp-mode"
                      label="Connection Mode"
                      value={draft.acp.mode}
                      options={[
                        { value: "client", label: "Direct Client" },
                        { value: "observer_proxy", label: "Observer Proxy" },
                      ]}
                      onValueChange={(v) => updateAcp("mode", v)}
                    />
                    <SelectField<AcpProtocolPreference>
                      id="acp-protocol"
                      label="Protocol Preference"
                      value={draft.acp.protocol}
                      options={[
                        { value: "auto", label: "Auto-negotiate" },
                        { value: "v1", label: "ACP v1" },
                        { value: "v2", label: "ACP v2" },
                      ]}
                      onValueChange={(v) => updateAcp("protocol", v)}
                    />
                  </div>

                  <TextField
                    id="acp-command"
                    label="ACP Agent Command"
                    placeholder="e.g. agy acp"
                    description="Shell command spawned at desktop startup when populated."
                    value={draft.acp.command}
                    onChange={(v) => updateAcp("command", v)}
                  />

                  <TextField
                    id="acp-cwd"
                    label="Working Directory"
                    placeholder="Inherit current directory"
                    value={draft.acp.cwd}
                    onChange={(v) => updateAcp("cwd", v)}
                  />

                  <SwitchField
                    id="acp-auto-approve"
                    label="Auto-Approve Read-Only Requests"
                    description="Allow read-only ACP permission prompts without interrupting."
                    checked={draft.acp.auto_approve_readonly}
                    onCheckedChange={(v) => updateAcp("auto_approve_readonly", v)}
                  />
                </CardContent>
              </Card>

              <Card>
                <CardHeader>
                  <CardTitle>Configuration &amp; Telemetry Details</CardTitle>
                  <CardDescription>
                    Resolved persistence path and live runtime diagnostics reported by the Zig backend.
                  </CardDescription>
                </CardHeader>
                <CardContent className="grid gap-3 text-xs sm:grid-cols-2">
                  <div className="space-y-1 rounded-lg border bg-muted/30 p-3">
                    <p className="text-muted-foreground">Settings File Path</p>
                    <p className="break-all font-mono">{configPath || "<in-memory>"}</p>
                  </div>
                  <div className="space-y-1 rounded-lg border bg-muted/30 p-3">
                    <p className="text-muted-foreground">Active Model Path</p>
                    <p className="break-all font-mono">
                      {liveStatus?.model_path || "<procedural fallback>"}
                    </p>
                  </div>
                </CardContent>
              </Card>
            </TabsContent>
          </Tabs>
        )}
      </div>
    </div>
  );
}

export default App;
