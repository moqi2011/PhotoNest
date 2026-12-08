import { describe, expect, it } from 'vitest'

import type { AssetListItem } from '@/api/types'

import { displaySize, slideFor } from './slides'

function asset(overrides: Partial<AssetListItem>): AssetListItem {
  return {
    id: 'a1',
    type: 'photo',
    taken_at: '2026-10-03T00:00:00Z',
    taken_tz_offset: 480,
    local_date: '2026-10-03',
    width: 4032,
    height: 3024,
    duration_ms: null,
    is_favorite: false,
    subtypes: [],
    thumbhash: null,
    urls: { thumb: '/m/d/t.webp', preview: '/m/d/p.webp' },
    ...overrides,
  }
}

describe('displaySize', () => {
  it('按 preview 的长边缩小，小图不放大', () => {
    expect(displaySize(4032, 3024)).toEqual({ width: 2048, height: 1536 })
    expect(displaySize(3024, 4032)).toEqual({ width: 1536, height: 2048 })
    expect(displaySize(800, 600)).toEqual({ width: 800, height: 600 })
    expect(displaySize(null, 600)).toEqual({ width: 1600, height: 1200 })
  })
})

describe('slideFor', () => {
  it('照片用 preview，缩略图作占位', () => {
    expect(slideFor(asset({}))).toMatchObject({
      type: 'image',
      src: '/m/d/p.webp',
      msrc: '/m/d/t.webp',
      width: 2048,
      height: 1536,
      assetId: 'a1',
    })
  })

  it('Live Photo 带上视频；视频播放原文件', () => {
    const live = slideFor(
      asset({ type: 'live_photo', urls: { thumb: 't', preview: 'p', live: '/m/d/l.mp4' } }),
    )
    expect(live).toMatchObject({ type: 'live', src: 'p', videoSrc: '/m/d/l.mp4' })

    const video = slideFor(asset({ type: 'video', width: 1920, height: 1080 }))
    expect(video).toMatchObject({
      type: 'video',
      width: 1920,
      height: 1080,
      videoSrc: '/api/v1/assets/a1/files/original?inline=1',
      poster: '/m/d/p.webp',
    })
  })

  it('还没生成 preview、月份还没加载时用占位', () => {
    expect(slideFor(asset({ urls: { thumb: null, preview: null } })).type).toBe('pending')
    expect(slideFor(undefined).type).toBe('loading')
  })
})
