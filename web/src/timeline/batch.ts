/** 批量操作与相册的接口调用。 */
import { api, unwrap } from '@/api/client'

import { chunks } from './selection'

export type BatchAction = 'favorite' | 'unfavorite' | 'delete' | 'restore' | 'add_to_album'

/** 超过后端上限时分批提交，返回处理的总数 */
export async function batch(
  action: BatchAction,
  ids: readonly string[],
  albumId?: string,
): Promise<number> {
  let updated = 0
  for (const part of chunks(ids)) {
    const result = await unwrap(
      api.POST('/api/v1/assets/batch', {
        body: { action, asset_ids: part, ...(albumId ? { album_id: albumId } : {}) },
      }),
    )
    updated += result.updated
  }
  return updated
}

/** 登记要下载的照片，返回 zip 的下载地址（10 分钟内有效） */
export async function requestDownload(ids: readonly string[]): Promise<string> {
  const ticket = await unwrap(
    api.POST('/api/v1/assets/download', { body: { asset_ids: [...ids] } }),
  )
  return ticket.url
}

/** 让浏览器下载（响应是 attachment，页面不会离开） */
export function startDownload(url: string): void {
  const link = document.createElement('a')
  link.href = url
  link.rel = 'noopener'
  document.body.append(link)
  link.click()
  link.remove()
}
