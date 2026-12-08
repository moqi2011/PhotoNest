import { thumbHashToDataURL } from 'thumbhash'

/** 解码结果按 ThumbHash 缓存：滚动时同一张照片反复进出视口，不重复解码。 */
const cache = new Map<string, string>()
const MAX_ENTRIES = 5000

/** Base64 编码的 ThumbHash → 可用作背景图的 data URL；无效或缺失时返回 null。 */
export function thumbhashDataUrl(hash: string | null | undefined): string | null {
  if (!hash) return null
  const cached = cache.get(hash)
  if (cached) return cached
  let url: string
  try {
    const bytes = Uint8Array.from(atob(hash), (c) => c.charCodeAt(0))
    url = thumbHashToDataURL(bytes)
  } catch {
    return null
  }
  if (cache.size >= MAX_ENTRIES) {
    // Map 按插入顺序迭代，删除最早的一个
    const oldest = cache.keys().next().value
    if (oldest !== undefined) cache.delete(oldest)
  }
  cache.set(hash, url)
  return url
}
