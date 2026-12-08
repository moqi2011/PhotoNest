import { describe, expect, it } from 'vitest'

import type { AssetListItem } from '@/api/types'

import {
  anchoredScrollTop,
  buildMonthItems,
  buildTimeline,
  DAY_HEADER_HEIGHT,
  estimateMonthHeight,
  MONTH_HEADER_HEIGHT,
  monthAt,
  monthsFromBuckets,
  type TimelineItem,
} from './model'

const geometry = { width: 1000, rowHeight: 200, gap: 4 }

function asset(id: string, localDate: string, width = 4032, height = 3024): AssetListItem {
  return {
    id,
    type: 'photo',
    taken_at: `${localDate}T00:00:00Z`,
    taken_tz_offset: 480,
    local_date: localDate,
    width,
    height,
    duration_ms: null,
    is_favorite: false,
    subtypes: [],
    thumbhash: null,
    urls: { thumb: null, preview: null },
  }
}

describe('monthsFromBuckets', () => {
  it('算出每月的起止日期，跳过空月份', () => {
    const months = monthsFromBuckets([
      { date: '2026-02-01', count: 3 },
      { date: '2024-02-01', count: 1 },
      { date: '2023-12-01', count: 0 },
    ])
    expect(months).toEqual([
      { key: '2026-02', from: '2026-02-01', to: '2026-02-28', count: 3 },
      { key: '2024-02', from: '2024-02-01', to: '2024-02-29', count: 1 }, // 闰年
    ])
  })
})

describe('buildMonthItems', () => {
  it('月标题、每天的日标题、照片行', () => {
    const month = { key: '2026-10', from: '2026-10-01', to: '2026-10-31', count: 4 }
    const items = buildMonthItems(
      month,
      [
        asset('a', '2026-10-03'),
        asset('b', '2026-10-03'),
        asset('c', '2026-10-01'),
        asset('d', '2026-10-01'),
      ],
      geometry,
    )
    expect(items.map((i) => i.kind)).toEqual(['month', 'day', 'row', 'day', 'row'])
    expect(items.map((i) => i.key)).toEqual([
      'm:2026-10',
      'd:2026-10-03',
      'r:2026-10-03:0',
      'd:2026-10-01',
      'r:2026-10-01:0',
    ])
    const rows = items.filter((i): i is Extract<TimelineItem, { kind: 'row' }> => i.kind === 'row')
    expect(rows[0]!.tiles.map((t) => t.item.id)).toEqual(['a', 'b'])
    // 行高包含行与行之间的间距
    expect(rows[0]!.height).toBe(200 + 4)
  })
})

describe('buildTimeline', () => {
  const months = monthsFromBuckets([
    { date: '2026-10-01', count: 2 },
    { date: '2026-09-01', count: 40 },
  ])

  it('未加载的月份用估算高度的占位', () => {
    const timeline = buildTimeline(months, new Map(), geometry)
    expect(timeline.items.map((i) => i.kind)).toEqual(['placeholder', 'placeholder'])
    const october = estimateMonthHeight(2, geometry)
    expect(timeline.monthStarts.get('2026-09')).toBe(october)
    expect(timeline.totalHeight).toBe(october + estimateMonthHeight(40, geometry))
  })

  it('已加载的月份展开为实际条目', () => {
    const loaded = buildMonthItems(months[0]!, [asset('a', '2026-10-03')], geometry)
    const timeline = buildTimeline(months, new Map([['2026-10', loaded]]), geometry)
    expect(timeline.items.map((i) => i.kind)).toEqual(['month', 'day', 'row', 'placeholder'])
    expect(timeline.monthStarts.get('2026-09')).toBe(MONTH_HEADER_HEIGHT + DAY_HEADER_HEIGHT + 204)
  })
})

describe('estimateMonthHeight', () => {
  it('照片越多越高，窄屏比宽屏高', () => {
    expect(estimateMonthHeight(100, geometry)).toBeGreaterThan(estimateMonthHeight(10, geometry))
    expect(estimateMonthHeight(100, { ...geometry, width: 360 })).toBeGreaterThan(
      estimateMonthHeight(100, geometry),
    )
  })
})

describe('monthAt / anchoredScrollTop', () => {
  const months = monthsFromBuckets([
    { date: '2026-10-01', count: 10 },
    { date: '2026-09-01', count: 10 },
    { date: '2026-08-01', count: 10 },
  ])
  const before = buildTimeline(months, new Map(), geometry)

  it('按位置找到月份', () => {
    expect(monthAt(months, before.monthStarts, 0)?.key).toBe('2026-10')
    expect(monthAt(months, before.monthStarts, before.monthStarts.get('2026-09')!)?.key).toBe(
      '2026-09',
    )
    expect(monthAt(months, before.monthStarts, before.totalHeight + 100)?.key).toBe('2026-08')
  })

  it('上方的月份高度变化后，视口里的内容保持不动', () => {
    // 视口顶部在 8 月里 30px 处；10 月加载后变矮
    const scrollTop = before.monthStarts.get('2026-08')! + 30
    const october = buildMonthItems(months[0]!, [asset('a', '2026-10-03')], geometry)
    const after = buildTimeline(months, new Map([['2026-10', october]]), geometry)
    expect(after.monthStarts.get('2026-08')).not.toBe(before.monthStarts.get('2026-08'))
    expect(anchoredScrollTop(scrollTop, months, before, after)).toBe(
      after.monthStarts.get('2026-08')! + 30,
    )
  })

  it('变化发生在下方时不动', () => {
    const scrollTop = 20
    const august = buildMonthItems(months[2]!, [asset('a', '2026-08-03')], geometry)
    const after = buildTimeline(months, new Map([['2026-08', august]]), geometry)
    expect(anchoredScrollTop(scrollTop, months, before, after)).toBe(20)
  })
})
