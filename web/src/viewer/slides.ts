/** 照片 → PhotoSwipe 的幻灯片数据 */
import type { SlideData } from 'photoswipe'

import type { AssetListItem } from '@/api/types'

/** 与服务端 PREVIEW_LONG_EDGE 一致：preview.webp 的长边 */
export const PREVIEW_LONG_EDGE = 2048
/** 占位幻灯片（月份加载中、还没处理完）的大小 */
const PLACEHOLDER_SIZE = { width: 320, height: 240 }

export type ViewerSlide = SlideData & {
  type: 'image' | 'live' | 'video' | 'loading' | 'pending'
  assetId?: string
  /** Live Photo 的视频、视频的原文件 */
  videoSrc?: string
  poster?: string
}

/** preview.webp 的实际尺寸：原图缩小到长边不超过 longEdge，不放大 */
export function displaySize(
  width: number | null | undefined,
  height: number | null | undefined,
  longEdge = PREVIEW_LONG_EDGE,
): { width: number; height: number } {
  if (!width || !height) return { width: 1600, height: 1200 }
  const scale = Math.min(1, longEdge / Math.max(width, height))
  return { width: Math.round(width * scale), height: Math.round(height * scale) }
}

export function originalUrl(id: string): string {
  return `/api/v1/assets/${id}/files/original?inline=1`
}

export function downloadUrl(id: string): string {
  return `/api/v1/assets/${id}/download`
}

export function slideFor(asset: AssetListItem | undefined): ViewerSlide {
  if (!asset) return { type: 'loading', ...PLACEHOLDER_SIZE }
  const { id, urls } = asset
  const thumb = urls.thumb ?? undefined
  const common = { assetId: id, msrc: thumb, thumbCropped: true, alt: '' }

  if (asset.type === 'video') {
    // v0.1 直接播放原文件（转码在 v0.3）；视频不缩放，尺寸只用于计算适应窗口的大小
    const size =
      asset.width && asset.height
        ? { width: asset.width, height: asset.height }
        : displaySize(null, null)
    return {
      ...common,
      type: 'video',
      ...size,
      videoSrc: originalUrl(id),
      poster: urls.preview ?? thumb,
    }
  }
  const src = urls.preview ?? undefined
  if (!src) return { ...common, type: 'pending', ...PLACEHOLDER_SIZE }
  const size = displaySize(asset.width, asset.height)
  if (asset.type === 'live_photo' && urls.live) {
    return { ...common, type: 'live', src, ...size, videoSrc: urls.live }
  }
  return { ...common, type: 'image', src, ...size }
}
