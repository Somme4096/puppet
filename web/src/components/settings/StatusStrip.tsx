import { Activity, Cpu, FileCode2, Gauge, Sparkles } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent } from "@/components/ui/card";
import type { RuntimeStatus } from "@/types/settings";

interface StatusStripProps {
  status: RuntimeStatus | null;
  configPath: string;
  connected: boolean;
}

export function StatusStrip({ status, configPath, connected }: StatusStripProps) {
  const fpsDisplay = status ? `${status.fps.toFixed(0)} / ${status.target_fps} FPS` : "--";
  const modelName = status?.model_path
    ? status.model_path.split("/").pop() || status.model_path
    : "Procedural fallback";

  return (
    <Card size="sm" className="border-border/80 bg-card/80">
      <CardContent className="grid gap-3 sm:grid-cols-2 lg:grid-cols-5">
        <div className="flex items-center gap-2.5">
          <Gauge className="size-4 shrink-0 text-muted-foreground" />
          <div className="min-w-0">
            <p className="text-[11px] text-muted-foreground">Frame Rate</p>
            <p className="truncate font-mono text-xs font-medium tabular-nums">
              {fpsDisplay}
            </p>
          </div>
        </div>

        <div className="flex items-center gap-2.5">
          <Sparkles className="size-4 shrink-0 text-muted-foreground" />
          <div className="min-w-0">
            <p className="text-[11px] text-muted-foreground">Emotion</p>
            <div className="flex items-center gap-1.5">
              <Badge variant="secondary" className="h-4 px-1.5 text-[11px] capitalize">
                {status?.emotion ?? "neutral"}
              </Badge>
            </div>
          </div>
        </div>

        <div className="flex items-center gap-2.5">
          <Activity className="size-4 shrink-0 text-muted-foreground" />
          <div className="min-w-0">
            <p className="text-[11px] text-muted-foreground">Activity</p>
            <p className="truncate text-xs font-medium capitalize">
              {connected ? (status?.activity ?? "idle") : "offline"}
            </p>
          </div>
        </div>

        <div className="flex items-center gap-2.5">
          <Cpu className="size-4 shrink-0 text-muted-foreground" />
          <div className="min-w-0">
            <p className="text-[11px] text-muted-foreground">
              Active Model ({status?.model_kind ?? "live2d"})
            </p>
            <p className="truncate font-mono text-xs font-medium" title={status?.model_path}>
              {modelName}
            </p>
          </div>
        </div>

        <div className="flex items-center gap-2.5">
          <FileCode2 className="size-4 shrink-0 text-muted-foreground" />
          <div className="min-w-0">
            <p className="text-[11px] text-muted-foreground">Load Outcome</p>
            <p className="truncate font-mono text-xs font-medium" title={configPath}>
              {status?.load_outcome ?? "unknown"}
            </p>
          </div>
        </div>
      </CardContent>
    </Card>
  );
}
