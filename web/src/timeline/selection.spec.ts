import { describe, expect, it } from 'vitest'

import { allSelected, chunks, rangeIds, toggled, withAll } from './selection'

describe('selection', () => {
  it('toggled 返回新集合', () => {
    const empty = new Set<string>()
    const one = toggled(empty, 'a')
    expect([...one]).toEqual(['a'])
    expect(empty.size).toBe(0)
    expect(toggled(one, 'a').size).toBe(0)
  })

  it('withAll 选中或取消一组', () => {
    const base = new Set(['a', 'x'])
    expect([...withAll(base, ['b', 'c'], true)].sort()).toEqual(['a', 'b', 'c', 'x'])
    expect([...withAll(base, ['a', 'b'], false)]).toEqual(['x'])
  })

  it('rangeIds 不分方向，包含两端', () => {
    const order = ['a', 'b', 'c', 'd', 'e']
    expect(rangeIds(order, 'b', 'd')).toEqual(['b', 'c', 'd'])
    expect(rangeIds(order, 'd', 'b')).toEqual(['b', 'c', 'd'])
    expect(rangeIds(order, 'c', 'c')).toEqual(['c'])
    expect(rangeIds(order, 'gone', 'c')).toEqual(['c'])
  })

  it('allSelected', () => {
    const selected = new Set(['a', 'b'])
    expect(allSelected(selected, ['a', 'b'])).toBe(true)
    expect(allSelected(selected, ['a', 'c'])).toBe(false)
    expect(allSelected(selected, [])).toBe(false)
  })

  it('chunks 按上限分批', () => {
    expect(chunks([1, 2, 3, 4, 5], 2)).toEqual([[1, 2], [3, 4], [5]])
    expect(chunks([], 2)).toEqual([])
    expect(chunks(Array.from({ length: 2500 }, (_, i) => i)).map((c) => c.length)).toEqual([
      1000, 1000, 500,
    ])
  })
})
