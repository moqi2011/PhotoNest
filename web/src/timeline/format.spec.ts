import { describe, expect, it } from 'vitest'

import { formatDay, formatDuration, formatMonth } from './format'

describe('format', () => {
  it('月份与日期不受浏览器时区影响', () => {
    expect(formatMonth('2026-10')).toBe('2026年10月')
    expect(formatDay('2026-10-03')).toBe('10月3日周六')
    expect(formatDay('2026-01-01')).toBe('1月1日周四')
  })

  it.each([
    [null, ''],
    [2870, '0:03'],
    [65_000, '1:05'],
    [3_725_000, '1:02:05'],
  ])('时长 %s → %s', (ms, expected) => {
    expect(formatDuration(ms)).toBe(expected)
  })
})
