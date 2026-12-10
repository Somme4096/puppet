import type {
  AppSettings,
  EmotionName,
  HealthResponse,
  PreviewEmotionResponse,
  RuntimeStatus,
  SettingsEnvelope,
} from "@/types/settings";

export class ApiError extends Error {
  readonly status: number;

  constructor(message: string, status: number) {
    super(message);
    this.name = "ApiError";
    this.status = status;
  }
}

interface ErrorBody {
  error?: {
    message?: string;
    code?: number;
  };
}

async function requestJson<T>(input: string, init?: RequestInit): Promise<T> {
  const response = await fetch(input, {
    ...init,
    headers: {
      "Content-Type": "application/json",
      ...init?.headers,
    },
  });

  const text = await response.text();
  let parsed: unknown = null;
  if (text.length > 0) {
    try {
      parsed = JSON.parse(text);
    } catch {
      if (!response.ok) {
        throw new ApiError(`Request failed with status ${response.status}`, response.status);
      }
      throw new ApiError("Invalid JSON response from server", response.status);
    }
  }

  if (!response.ok) {
    const errBody = parsed as ErrorBody | null;
    const message = errBody?.error?.message ?? `Request failed with status ${response.status}`;
    throw new ApiError(message, response.status);
  }

  return parsed as T;
}

export function fetchHealth(): Promise<HealthResponse> {
  return requestJson<HealthResponse>("/api/health");
}

export function fetchSettings(): Promise<SettingsEnvelope> {
  return requestJson<SettingsEnvelope>("/api/settings");
}

export function saveSettings(settings: AppSettings): Promise<SettingsEnvelope> {
  return requestJson<SettingsEnvelope>("/api/settings", {
    method: "PUT",
    body: JSON.stringify({ settings }),
  });
}

export function resetSettings(): Promise<SettingsEnvelope> {
  return requestJson<SettingsEnvelope>("/api/settings/reset", {
    method: "POST",
    body: JSON.stringify({}),
  });
}

export function previewEmotion(emotion: EmotionName): Promise<PreviewEmotionResponse> {
  return requestJson<PreviewEmotionResponse>("/api/preview/emotion", {
    method: "POST",
    body: JSON.stringify({ emotion }),
  });
}

export function fetchStatus(): Promise<RuntimeStatus> {
  return requestJson<RuntimeStatus>("/api/status");
}
