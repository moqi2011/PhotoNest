/**
 * 时间线的数据模型（文档 04 第 3.4 节）。
 *
 * 时间线是一列"条目"，交给虚拟滚动渲染：
 * - 还没加载的月份是一个占位条目，高度按照片数量估算，滚动条和时间轴从一开始就是完整的；
 * - 加载后的月份展开为：月标题、每天的日标题、若干照片行。
 * 每个条目的高度都由布局算出，不需要渲染后再测量。
 */
import type { AssetListItem } from '@/api/types'

import { aspectRatio, justify, type Tile } from './layout'

export interface Geometry {
  /** 照片区域宽度 */
  width: number
  rowHeight: number
  /** 照片之间（水平、垂直）的间距 */
  gap: number
}

export const MONTH_HEADER_HEIGHT = 56
export const DAY_HEADER_HEIGHT = 36
/** 估算时假设的平均宽高比：横拍 4:3 与竖拍 3:4 混合 */
const ESTIMATE_ASPECT = 1.2
/** 估算时假设平均每天拍多少张，用来估计日标题的数量 */
const ESTIMATE_PER_DAY = 10

export interface Month {
  /** 2026-10 */
  key: string
  /** 当月第一天、最后一天（拍摄地当地日期），用于 /assets?from=&to= */
  from: string
  to: string
  count: number
}

export type TimelineItem =
  | { kind: 'placeholder'; key: string; month: string; height: number; count: number }
  | { kind: 'month'; key: string; month: string; height: number }
  | { kind: 'day'; key: string; month: string; date: string; height: number }
  | { kind: 'row'; key: string; month: string; height: number; tiles: Tile<AssetListItem>[] }

function pad(n: number): string {
  return String(n).padStart(2, '0')
}

/** /assets/buckets 的按月结果（从新到旧，date 为当月 1 日）→ 月份列表 */
export function monthsFromBuckets(buckets: readonly { date: string; count: number }[]): Month[] {
  return buckets
    .filter((b) => b.count > 0)
    .map(({ date, count }) => {
      const [year, month] = date.split('-').map(Number) as [number, number]
      // Date.UTC 的月份从 0 开始；下个月第 0 天即当月最后一天
      const lastDay = new Date(Date.UTC(year, month, 0)).getUTCDate()
      const key = `${year}-${pad(month)}`
      return { key, from: `${key}-01`, to: `${key}-${pad(lastDay)}`, count }
    })
}

export function estimateMonthHeight(count: number, { width, rowHeight, gap }: Geometry): number {
  const perRow = Math.max(1, Math.floor((width + gap) / (rowHeight * ESTIMATE_ASPECT + gap)))
  const rows = Math.ceil(count / perRow)
  const days = Math.min(count, Math.max(1, Math.round(count / ESTIMATE_PER_DAY)))
  return MONTH_HEADER_HEIGHT + days * DAY_HEADER_HEIGHT + rows * (rowHeight + gap)
}

/** 已加载月份的条目：月标题，然后按拍摄地日期分组，每天一个日标题加若干照片行。 */
export function buildMonthItems(
  month: Month,
  assets: readonly AssetListItem[],
  geometry: Geometry,
): TimelineItem[] {
  const items: TimelineItem[] = [
    { kind: 'month', key: `m:${month.key}`, month: month.key, height: MONTH_HEADER_HEIGHT },
  ]
  // 接口按拍摄时间从新到旧返回，同一天的照片是连续的
  let start = 0
  while (start < assets.length) {
    const date = assets[start]!.local_date
    let end = start
    while (end < assets.length && assets[end]!.local_date === date) end++
    items.push({
      kind: 'day',
      key: `d:${date}`,
      month: month.key,
      date,
      height: DAY_HEADER_HEIGHT,
    })
    const rows = justify(
      assets.slice(start, end),
      (asset) => aspectRatio(asset.width, asset.height),
      geometry,
    )
    rows.forEach((row, index) => {
      items.push({
        kind: 'row',
        key: `r:${date}:${index}`,
        month: month.key,
        height: row.height + geometry.gap,
        tiles: row.tiles,
      })
    })
    start = end
  }
  return items
}

export interface Timeline {
  items: TimelineItem[]
  /** 每个月第一个条目的纵向位置 */
  monthStarts: Map<string, number>
  totalHeight: number
}

/**
 * 拼出整条时间线。monthItems 是已加载月份的条目（buildMonthItems 的结果，由调用方缓存），
 * 没有的月份用占位条目。
 */
export function buildTimeline(
  months: readonly Month[],
  monthItems: ReadonlyMap<string, readonly TimelineItem[]>,
  geometry: Geometry,
): Timeline {
  const items: TimelineItem[] = []
  const monthStarts = new Map<string, number>()
  let offset = 0
  for (const month of months) {
    monthStarts.set(month.key, offset)
    const loaded = monthItems.get(month.key)
    const add: readonly TimelineItem[] = loaded ?? [
      {
        kind: 'placeholder',
        key: `p:${month.key}`,
        month: month.key,
        height: estimateMonthHeight(month.count, geometry),
        count: month.count,
      },
    ]
    for (const item of add) {
      items.push(item)
      offset += item.height
    }
  }
  return { items, monthStarts, totalHeight: offset }
}

/** 某个纵向位置落在哪个月（monthStarts 按时间线顺序）。 */
export function monthAt(
  months: readonly Month[],
  monthStarts: ReadonlyMap<string, number>,
  offset: number,
): Month | undefined {
  let lo = 0
  let hi = months.length - 1
  let found: Month | undefined = months[0]
  while (lo <= hi) {
    const mid = (lo + hi) >> 1
    const month = months[mid]!
    if ((monthStarts.get(month.key) ?? 0) <= offset) {
      found = month
      lo = mid + 1
    } else {
      hi = mid - 1
    }
  }
  return found
}

/**
 * 时间线重新拼接后（某个月加载完成、高度从估算变为实际），保持视口里的内容不动：
 * 以视口顶部所在的月份为锚点，保持它在视口中的相对位置。
 */
export function anchoredScrollTop(
  scrollTop: number,
  months: readonly Month[],
  before: Timeline,
  after: Timeline,
): number {
  const anchor = monthAt(months, before.monthStarts, scrollTop)
  if (!anchor) return scrollTop
  const oldStart = before.monthStarts.get(anchor.key) ?? 0
  const newStart = after.monthStarts.get(anchor.key) ?? 0
  return Math.max(0, newStart + (scrollTop - oldStart))
}
