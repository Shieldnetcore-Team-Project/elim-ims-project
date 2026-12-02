// Calendar days (YYYY-MM-DD) as the factories see them: Nigeria, Africa/Lagos
// (UTC+1, no daylight saving).
//
// Don't use date.toISOString().slice(0, 10) for a day: that is the UTC day,
// which is yesterday between midnight and 1 a.m. in Lagos, and it turns a
// local midnight such as new Date(y, m, 1) into the day before -- the 1st of
// the month came out as the last day of the previous month (2026-12-02).
const LAGOS_DAY = new Intl.DateTimeFormat("en-CA", {
  timeZone: "Africa/Lagos",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
});

/** The Lagos calendar day of an instant, YYYY-MM-DD. */
export const lagosDay = (d: Date): string => LAGOS_DAY.format(d);

/** Today in Lagos, YYYY-MM-DD. */
export const todayLagos = (): string => lagosDay(new Date());

/** The Lagos day n days before today, YYYY-MM-DD. */
export const daysAgoLagos = (n: number): string => {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return lagosDay(d);
};

/** The 1st of the current Lagos month, YYYY-MM-01. */
export const monthStartLagos = (): string => `${todayLagos().slice(0, 7)}-01`;
