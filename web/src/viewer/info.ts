/** 详情侧栏的显示格式：拍摄时间、拍摄参数、文件大小、位置等。 */

type Exif = Record<string, unknown>

function num(exif: Exif, key: string): number | null {
  const value = exif[key]
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

/**
 * 按拍摄地时区显示拍摄时间："2026年10月3日 周六 08:21"，另给出 "GMT+8"。
 * 时区未知时按浏览器所在时区显示。
 */
export function formatTakenAt(
  takenAt: string,
  tzOffsetMinutes: number | null,
): { text: string; zone: string | null } {
  const utc = new Date(takenAt)
  const known = tzOffsetMinutes !== null
  // 把拍摄地当地时间平移到 UTC 上再按 UTC 格式化，不受浏览器时区影响
  const shifted = known ? new Date(utc.getTime() + tzOffsetMinutes * 60_000) : utc
  const text = new Intl.DateTimeFormat('zh-CN', {
    year: 'numeric',
    month: 'long',
    day: 'numeric',
    weekday: 'short',
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
    timeZone: known ? 'UTC' : undefined,
  }).format(shifted)
  return { text, zone: known ? formatOffset(tzOffsetMinutes) : null }
}

export function formatOffset(minutes: number): string {
  const sign = minutes < 0 ? '-' : '+'
  const abs = Math.abs(minutes)
  const h = Math.floor(abs / 60)
  const m = abs % 60
  return `GMT${sign}${h}${m ? `:${String(m).padStart(2, '0')}` : ''}`
}

/** 0.008333 → "1/120 s"；0.5 → "0.5 s"；2 → "2 s" */
export function formatExposure(seconds: number): string {
  if (seconds <= 0) return ''
  if (seconds < 0.5) return `1/${Math.round(1 / seconds)} s`
  return `${Number(seconds.toFixed(1))} s`
}

/** 光圈、快门、ISO、焦距（优先等效 35mm 焦距） */
export function exposureSummary(exif: unknown): string[] {
  if (!exif || typeof exif !== 'object') return []
  const e = exif as Exif
  const parts: string[] = []
  const fNumber = num(e, 'FNumber')
  if (fNumber) parts.push(`ƒ/${Number(fNumber.toFixed(2))}`)
  const exposure = num(e, 'ExposureTime')
  if (exposure) parts.push(formatExposure(exposure))
  const iso = num(e, 'ISO')
  if (iso) parts.push(`ISO ${iso}`)
  const focal35 = num(e, 'FocalLengthIn35mmFormat')
  const focal = num(e, 'FocalLength')
  if (focal35) parts.push(`${focal35} mm`)
  else if (focal) parts.push(`${Number(focal.toFixed(1))} mm`)
  return parts
}

/** 1536000 → "1.5 MB" */
export function formatBytes(bytes: number): string {
  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  let value = bytes
  let unit = 0
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024
    unit++
  }
  return `${unit === 0 ? value : value.toFixed(value < 10 ? 1 : 0)} ${units[unit]}`
}

/** 4032×3024 → "4032 × 3024 · 12.2 MP" */
export function formatDimensions(width: number | null, height: number | null): string {
  if (!width || !height) return ''
  const mp = (width * height) / 1_000_000
  return mp >= 1 ? `${width} × ${height} · ${mp.toFixed(1)} MP` : `${width} × ${height}`
}

/** "31.2304° N, 121.4737° E" */
export function formatCoordinates(lat: number, lon: number): string {
  const ns = lat >= 0 ? 'N' : 'S'
  const ew = lon >= 0 ? 'E' : 'W'
  return `${Math.abs(lat).toFixed(4)}° ${ns}, ${Math.abs(lon).toFixed(4)}° ${ew}`
}

export function osmUrl(lat: number, lon: number): string {
  return `https://www.openstreetmap.org/?mlat=${lat}&mlon=${lon}#map=15/${lat}/${lon}`
}

/** "Apple" + "iPhone 16 Pro" → "Apple iPhone 16 Pro"；型号已含厂商名时不重复 */
export function cameraName(make: string, model: string): string {
  if (!make) return model
  if (!model) return make
  return model.toLowerCase().startsWith(make.toLowerCase()) ? model : `${make} ${model}`
}

/** 全部 EXIF：按标签名排序，过长的值（二进制、缩略图）截断 */
export function exifEntries(exif: unknown, maxLength = 200): [string, string][] {
  if (!exif || typeof exif !== 'object') return []
  return Object.entries(exif as Exif)
    .map(([key, value]): [string, string] => {
      const text = typeof value === 'string' ? value : JSON.stringify(value)
      return [key, text.length > maxLength ? `${text.slice(0, maxLength)}…` : text]
    })
    .sort(([a], [b]) => a.localeCompare(b))
}
