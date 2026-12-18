export interface AvailabilityRule {
  /** 0 = Sunday ... 6 = Saturday, in the doctor's local time. */
  weekday: number;
  /** Minutes after local midnight, e.g. 9:30 = 570. */
  startMinute: number;
  endMinute: number;
  slotMinutes: number;
}

export interface Slot {
  startAt: Date;
  endAt: Date;
}

export interface SlotQuery {
  rules: readonly AvailabilityRule[];
  /** Doctor's fixed UTC offset in minutes (IST = 330). Fixed offsets only; DST zones need a tz library. */
  tzOffsetMin: number;
  /** First local calendar date, 'YYYY-MM-DD'. */
  fromLocalDate: string;
  days: number;
  /** ISO start times already taken (active appointments). */
  bookedStartsIso: ReadonlySet<string>;
  now: Date;
}

const MINUTE_MS = 60_000;

export function generateSlots(q: SlotQuery): Slot[] {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(q.fromLocalDate);
  if (!m) throw new Error(`Invalid date: ${q.fromLocalDate}`);
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];

  const out: Slot[] = [];
  for (let i = 0; i < q.days; i++) {
    const day = new Date(Date.UTC(y, mo - 1, d + i));
    const weekday = day.getUTCDay();
    const localMidnightUtcMs = day.getTime() - q.tzOffsetMin * MINUTE_MS;

    for (const rule of q.rules) {
      if (rule.weekday !== weekday || rule.slotMinutes <= 0) continue;
      for (let t = rule.startMinute; t + rule.slotMinutes <= rule.endMinute; t += rule.slotMinutes) {
        const startAt = new Date(localMidnightUtcMs + t * MINUTE_MS);
        const endAt = new Date(startAt.getTime() + rule.slotMinutes * MINUTE_MS);
        if (startAt <= q.now) continue;
        if (q.bookedStartsIso.has(startAt.toISOString())) continue;
        out.push({ startAt, endAt });
      }
    }
  }
  return out.sort((a, b) => a.startAt.getTime() - b.startAt.getTime());
}

/** True only if the requested start is one the doctor actually offers (prevents arbitrary-time bookings). */
export function isOfferedSlot(q: SlotQuery, startAt: Date): boolean {
  const iso = startAt.toISOString();
  return generateSlots(q).some((s) => s.startAt.toISOString() === iso);
}
