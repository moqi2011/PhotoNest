// 时间线上的日期都是拍摄地当地日期（local_date），按 UTC 解析和格式化，避免被浏览器时区改变。

const monthFormat = new Intl.DateTimeFormat('zh-CN', {
  year: 'numeric',
  month: 'long',
  timeZone: 'UTC',
})
const dayFormat = new Intl.DateTimeFormat('zh-CN', {
  month: 'long',
  day: 'numeric',
  weekday: 'short',
  timeZone: 'UTC',
})

function utcDate(isoDate: string): Date {
  const [y, m, d] = isoDate.split('-').map(Number) as [number, number, number | undefined]
  return new Date(Date.UTC(y, m - 1, d ?? 1))
}

/** 2026-10 → 2026年10月 */
export function formatMonth(monthKey: string): string {
  return monthFormat.format(utcDate(monthKey))
}

/** 2026-10-03 → 10月3日周六 */
export function formatDay(isoDate: string): string {
  return dayFormat.format(utcDate(isoDate))
}

/** 视频时长：2870 → 0:03，3725000 → 1:02:05 */
export function formatDuration(ms: number | null | undefined): string {
  if (!ms || ms < 0) return ''
  const total = Math.round(ms / 1000)
  const h = Math.floor(total / 3600)
  const m = Math.floor((total % 3600) / 60)
  const s = String(total % 60).padStart(2, '0')
  return h > 0 ? `${h}:${String(m).padStart(2, '0')}:${s}` : `${m}:${s}`
}
