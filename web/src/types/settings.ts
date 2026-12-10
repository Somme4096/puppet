export type ModelKind = "live2d" | "vrm";
export type MagicProfile = "idle_calm" | "speaking_excited";
export type AcpMode = "client" | "observer_proxy";
export type AcpProtocolPreference = "auto" | "v1" | "v2";

export type EmotionName =
  | "neutral"
  | "happy"
  | "sad"
  | "angry"
  | "surprised"
  | "think"
  | "awkward"
  | "question"
  | "curious";

export const EMOTION_OPTIONS: ReadonlyArray<{
  value: EmotionName;
  label: string;
}> = [
  { value: "neutral", label: "Neutral" },
  { value: "happy", label: "Happy" },
  { value: "sad", label: "Sad" },
  { value: "angry", label: "Angry" },
  { value: "surprised", label: "Surprised" },
  { value: "think", label: "Think" },
  { value: "awkward", label: "Awkward" },
  { value: "question", label: "Question" },
  { value: "curious", label: "Curious" },
];

export interface ModelSettings {
  kind: ModelKind;
  model_path: string;
  cubism_lib_path: string;
  scale: number;
  offset_x: number;
  offset_y: number;
  camera_distance: number;
  camera_fov_deg: number;
}

export interface MotionSettings {
  auto_blink: boolean;
  eye_saccades: boolean;
  cursor_tracking: boolean;
  idle_breathing: boolean;
  magic_enabled: boolean;
  magic_profile: MagicProfile;
  lipsync_enabled: boolean;
  lipsync_gain: number;
  lipsync_cap: number;
  beat_sync_enabled: boolean;
}

export interface WindowSettings {
  width: number;
  height: number;
  pos_x: number;
  pos_y: number;
  always_on_top: boolean;
  click_through: boolean;
  alpha_threshold: number;
  opacity: number;
  borderless: boolean;
  show_bubble: boolean;
}

export interface PerformanceSettings {
  active_fps: number;
  idle_fps: number;
  idle_timeout_sec: number;
  pause_when_occluded: boolean;
  pause_on_fullscreen: boolean;
}

export interface AcpSettings {
  mode: AcpMode;
  protocol: AcpProtocolPreference;
  command: string;
  cwd: string;
  auto_approve_readonly: boolean;
}

export interface AppSettings {
  model: ModelSettings;
  motion: MotionSettings;
  window: WindowSettings;
  performance: PerformanceSettings;
  acp: AcpSettings;
}

export interface RuntimeStatus {
  fps: number;
  target_fps: number;
  emotion: string;
  activity: string;
  model_kind: string;
  model_path: string;
  load_outcome: string;
}

export interface SettingsEnvelope {
  settings: AppSettings;
  revision: number;
  config_path: string;
  status: RuntimeStatus;
}

export interface HealthResponse {
  status: string;
  port: number;
  revision: number;
}

export interface PreviewEmotionResponse {
  ok: boolean;
  emotion: EmotionName;
}
