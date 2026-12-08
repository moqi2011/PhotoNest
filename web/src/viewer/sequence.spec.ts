import { describe, expect, it } from 'vitest'

import type { AssetListItem } from '@/api/types'
import { monthsFromBuckets } from '@/timeline/model'

import { buildSequence, findAsset, indexOf, locate, monthKeyOf } from './sequence'

const months = monthsFromBuckets([
  { date: '2026-10-01', count: 3 },
  { date: '2026-08-01', count: 1 },
  { date: '2025-12-01', count: 2 },
])
const seq = buildSequence(months)

describe('sequence', () => {
  it('序号与月份、月内位置互相换算', () => {
    expect(seq.total).toBe(6)
    const located = [0, 1, 2, 3, 4, 5].map((i) => {
      const r = locate(seq, i)!
      return `${r.month.key}#${r.offset}`
    })
    expect(located).toEqual([
      '2026-10#0',
      '2026-10#1',
      '2026-10#2',
      '2026-08#0',
      '2025-12#0',
      '2025-12#1',
    ])
    for (let i = 0; i < seq.total; i++) {
      const { month, offset } = locate(seq, i)!
      expect(indexOf(seq, month.key, offset)).toBe(i)
    }
  })

  it('越界', () => {
    expect(locate(seq, -1)).toBeNull()
    expect(locate(seq, 6)).toBeNull()
    expect(indexOf(seq, '2026-08', 1)).toBeNull()
    expect(indexOf(seq, '2020-01', 0)).toBeNull()
  })

  it('在已加载的月份中找照片', () => {
    const loaded = new Map([['2025-12', [{ id: 'a' }, { id: 'b' }] as AssetListItem[]]])
    expect(findAsset(seq, loaded, 'b')).toBe(5)
    expect(findAsset(seq, loaded, 'x')).toBeNull()
    expect(monthKeyOf('2026-10-03')).toBe('2026-10')
  })
})
