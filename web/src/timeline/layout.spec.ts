import { describe, expect, it } from 'vitest'

import { aspectRatio, justify, targetRowHeight } from './layout'

const options = { width: 1000, rowHeight: 200, gap: 4 }
const byAspect = (a: number) => a

function rowWidth(row: { tiles: { x: number; width: number }[] }): number {
  const last = row.tiles.at(-1)!
  return last.x + last.width
}

describe('justify', () => {
  it('每行铺满容器宽度，行高接近目标', () => {
    const rows = justify([1.5, 1.5, 0.75, 1.5, 1.33, 1.33, 0.75, 1.5, 1.5, 1.5], byAspect, options)
    for (const row of rows.slice(0, -1)) {
      expect(rowWidth(row)).toBe(1000)
      expect(row.height).toBeGreaterThan(150)
      expect(row.height).toBeLessThanOrEqual(300)
    }
  })

  it('照片之间留出间距，宽度与宽高比成正比', () => {
    const [row] = justify([1, 2, 1], byAspect, { ...options, width: 808 })
    // 宽高比之和 4，可用宽度 808 - 2×4 = 800，行高 200
    expect(row!.height).toBe(200)
    expect(row!.tiles.map((t) => [t.x, t.width])).toEqual([
      [0, 200],
      [204, 400],
      [608, 200],
    ])
  })

  it('最后一行照片不够时不放大，左对齐', () => {
    const rows = justify([1.5, 1.5, 1.5, 1.5, 1], byAspect, options)
    const last = rows.at(-1)!
    expect(last.height).toBe(200)
    expect(rowWidth(last)).toBeLessThan(1000)
  })

  it('一行只有一张很窄的照片时，行高不超过上限', () => {
    // 宽 1000 的容器里放一张很窄的竖图后紧跟一张超宽全景：竖图单独成行会被放大很多
    const rows = justify([0.25, 4], byAspect, { ...options, maxStretch: 1.5 })
    for (const row of rows) expect(row.height).toBeLessThanOrEqual(300)
  })

  it('加入宽全景会让行高过低时，全景移到下一行', () => {
    // 前三张按 200 行高共 900 宽；加入宽高比 4 的全景后行高降到约 130，不加则约 222
    const rows = justify([1.5, 1.5, 1.5, 4], byAspect, options)
    expect(rows[0]!.tiles).toHaveLength(3)
    expect(rows[0]!.height).toBeGreaterThan(200)
  })

  it('保持照片顺序，不丢不重', () => {
    const items = Array.from({ length: 57 }, (_, i) => ({ id: i, a: 0.5 + (i % 5) * 0.4 }))
    const rows = justify(items, (item) => item.a, options)
    expect(rows.flatMap((r) => r.tiles.map((t) => t.item.id))).toEqual(items.map((i) => i.id))
  })

  it('宽度为 0 或没有照片时没有行', () => {
    expect(justify([1, 1], byAspect, { ...options, width: 0 })).toEqual([])
    expect(justify([], byAspect, options)).toEqual([])
  })
})

describe('aspectRatio', () => {
  it.each([
    [4032, 3024, 4032 / 3024],
    [null, 3024, 1],
    [0, 0, 1],
    [10000, 500, 4], // 超长全景按 4:1
    [500, 10000, 0.25],
  ])('%s×%s → %s', (w, h, expected) => {
    expect(aspectRatio(w, h)).toBeCloseTo(expected)
  })
})

describe('targetRowHeight', () => {
  it('窄屏行高更小', () => {
    expect(targetRowHeight(375)).toBeLessThan(targetRowHeight(1400))
  })
})
