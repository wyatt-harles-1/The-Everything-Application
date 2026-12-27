// "Today": today's planned events.

import Link from "next/link";

import { formatTime } from "@/lib/format";
import { SectionHeader } from "@/components/ui/SectionHeader";

export type TodayScheduled = {
  id: string;
  domain: string;
  event_type: string;
  scheduled_for: string;
  title: string;
};

export function TodayWidget({
  scheduled,
}: {
  scheduled: TodayScheduled[];
}) {
  return (
    <section>
      <SectionHeader title="Today" />
      <div className="space-y-2">
        {scheduled.length > 0 ? (
          <ul className="space-y-1.5">
            {scheduled.map((s) => (
              <li key={s.id}>
                <Link
                  href={`/schedule/${s.id}`}
                  className="block rounded-[var(--radius-card)] border border-border bg-surface p-3 transition-colors hover:bg-hover"
                >
                  <div className="flex items-baseline justify-between gap-3">
                    <span className="text-sm font-medium text-text">{s.title}</span>
                    <span className="shrink-0 text-xs tabular-nums text-muted">
                      {formatTime(s.scheduled_for)}
                    </span>
                  </div>
                  <p className="mt-0.5 text-[11px] uppercase tracking-wider text-muted">
                    {s.domain} · {s.event_type}
                  </p>
                </Link>
              </li>
            ))}
          </ul>
        ) : null}
      </div>
    </section>
  );
}
