import { describe, expect, it } from 'vitest'

import {
  cameraName,
  exifEntries,
  exposureSummary,
  formatBytes,
  formatCoordinates,
  formatDimensions,
  formatExposure,
  formatOffset,
  formatTakenAt,
} from './info'

describe('formatTakenAt', () => {
  it('按拍摄地时区显示，与浏览器时区无关', () => {
    // UTC 00:21 = 东八区 08:21
    expect(formatTakenAt('2026-10-03T00:21:13Z', 480)).toEqual({
      text: '2026年10月3日周六 08:21',
      zone: 'GMT+8',
    })
    // 纽约（-4 小时）：还是前一天
    expect(formatTakenAt('2026-10-03T00:21:13Z', -240).text).toBe('2026年10月2日周五 20:21')
  })

  it('时区偏移', () => {
    expect(formatOffset(330)).toBe('GMT+5:30')
    expect(formatOffset(-210)).toBe('GMT-3:30')
    expect(formatOffset(0)).toBe('GMT+0')
  })
})

describe('拍摄参数', () => {
  it.each([
    [1 / 120, '1/120 s'],
    [1 / 30, '1/30 s'],
    [0.5, '0.5 s'],
    [2, '2 s'],
  ])('快门 %s → %s', (seconds, text) => {
    expect(formatExposure(seconds)).toBe(text)
  })

  it('光圈、快门、ISO、等效焦距', () => {
    expect(
      exposureSummary({
        FNumber: 1.78,
        ExposureTime: 0.008333,
        ISO: 50,
        FocalLength: 6.765,
        FocalLengthIn35mmFormat: 24,
      }),
    ).toEqual(['ƒ/1.78', '1/120 s', 'ISO 50', '24 mm'])
    expect(exposureSummary({ FocalLength: 6.765 })).toEqual(['6.8 mm'])
    expect(exposureSummary(null)).toEqual([])
    expect(exposureSummary({ FNumber: 'abc' })).toEqual([])
  })

  it('相机名称不重复厂商', () => {
    expect(cameraName('Apple', 'iPhone 16 Pro')).toBe('Apple iPhone 16 Pro')
    expect(cameraName('Canon', 'Canon EOS R5')).toBe('Canon EOS R5')
    expect(cameraName('', 'X100V')).toBe('X100V')
  })
})

describe('文件与位置', () => {
  it('文件大小', () => {
    expect(formatBytes(512)).toBe('512 B')
    expect(formatBytes(1536)).toBe('1.5 KB')
    expect(formatBytes(3.2 * 1024 * 1024)).toBe('3.2 MB')
    expect(formatBytes(150 * 1024 * 1024)).toBe('150 MB')
  })

  it('尺寸与像素数', () => {
    expect(formatDimensions(4032, 3024)).toBe('4032 × 3024 · 12.2 MP')
    expect(formatDimensions(640, 480)).toBe('640 × 480')
    expect(formatDimensions(null, 480)).toBe('')
  })

  it('坐标', () => {
    expect(formatCoordinates(31.23041, 121.47372)).toBe('31.2304° N, 121.4737° E')
    expect(formatCoordinates(-33.8688, -70.6693)).toBe('33.8688° S, 70.6693° W')
  })

  it('全部 EXIF 排序，长值截断', () => {
    const entries = exifEntries({ Model: 'iPhone', ISO: 50, ThumbnailImage: 'x'.repeat(500) }, 10)
    expect(entries).toEqual([
      ['ISO', '50'],
      ['Model', 'iPhone'],
      ['ThumbnailImage', 'xxxxxxxxxx…'],
    ])
  })
})
