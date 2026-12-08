/**
 * 大图查看器在整个图库上翻页：第 i 张属于哪个月、是这个月的第几张，
 * 由按月统计的数量算出。月份没加载时先显示占位，加载后再刷新。
 */
import type { AssetListItem } from '@/api/types'
import type { Month } from '@/timeline/model'

export interface Sequence {
  months: Month[]
  /** 每个月第一张的序号 */
  starts: number[]
  total: number
}

export function buildSequence(months: Month[]): Sequence {
  const starts: number[] = []
  let total = 0
  for (const month of months) {
    starts.push(total)
    total += month.count
  }
  return { months, starts, total }
}

export function locate(seq: Sequence, index: number): { month: Month; offset: number } | null {
  if (index < 0 || index >= seq.total) return null
  let lo = 0
  let hi = seq.months.length - 1
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1
    if (seq.starts[mid]! <= index) lo = mid
    else hi = mid - 1
  }
  return { month: seq.months[lo]!, offset: index - seq.starts[lo]! }
}

export function indexOf(seq: Sequence, monthKey: string, offset: number): number | null {
  const i = seq.months.findIndex((m) => m.key === monthKey)
  if (i < 0 || offset < 0 || offset >= seq.months[i]!.count) return null
  return seq.starts[i]! + offset
}

/** 在已加载的月份里找照片的序号 */
export function findAsset(
  seq: Sequence,
  loaded: ReadonlyMap<string, readonly AssetListItem[]>,
  id: string,
): number | null {
  for (const [key, assets] of loaded) {
    const offset = assets.findIndex((a) => a.id === id)
    if (offset >= 0) return indexOf(seq, key, offset)
  }
  return null
}

/** '2026-10-03' → '2026-10' */
export function monthKeyOf(localDate: string): string {
  return localDate.slice(0, 7)
}
