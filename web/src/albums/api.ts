/** 相册接口。 */
import { api, unwrap } from '@/api/client'
import type { components } from '@/api/schema'
import type { Album, AssetListItem } from '@/api/types'

export type AlbumUpdate = components['schemas']['PatchedAlbumUpdateRequest']
export type AlbumSortOrder = components['schemas']['AlbumSortOrderEnum']

export const SORT_ORDERS: readonly AlbumSortOrder[] = ['taken_desc', 'taken_asc', 'added_desc']

export const albumKeys = {
  all: ['albums'] as const,
  list: () => [...albumKeys.all, 'list'] as const,
  detail: (id: string) => [...albumKeys.all, 'detail', id] as const,
}

/** 一页最多 200 个（接口上限） */
const ALBUM_PAGE_SIZE = 200
/** 相册内容一页最多 500 张（接口上限） */
const ASSET_PAGE_SIZE = 500

/** 我的全部相册，最近更新的在前 */
export async function fetchAlbums(): Promise<Album[]> {
  const albums: Album[] = []
  for (let page = 1; ; page++) {
    const data = await unwrap(
      api.GET('/api/v1/albums', { params: { query: { page, page_size: ALBUM_PAGE_SIZE } } }),
    )
    albums.push(...data.results)
    if (!data.next) return albums
  }
}

export function fetchAlbum(id: string): Promise<Album> {
  return unwrap(api.GET('/api/v1/albums/{id}', { params: { path: { id } } }))
}

export function createAlbum(title: string, description = ''): Promise<Album> {
  return unwrap(api.POST('/api/v1/albums', { body: { title, description } }))
}

export function updateAlbum(id: string, body: AlbumUpdate): Promise<Album> {
  return unwrap(api.PATCH('/api/v1/albums/{id}', { params: { path: { id } }, body }))
}

export async function deleteAlbum(id: string): Promise<void> {
  await unwrap(api.DELETE('/api/v1/albums/{id}', { params: { path: { id } } }))
}

/**
 * 相册的全部照片（按相册的排序）。每取到一页调用 onPage，界面可以边取边显示。
 */
export async function fetchAlbumAssets(
  id: string,
  onPage: (assets: AssetListItem[]) => void,
  signal?: AbortSignal,
): Promise<AssetListItem[]> {
  const assets: AssetListItem[] = []
  let cursor: string | undefined
  do {
    const page = await unwrap(
      api.GET('/api/v1/albums/{id}/assets', {
        params: { path: { id }, query: { page_size: ASSET_PAGE_SIZE, cursor } },
        signal,
      }),
    )
    assets.push(...page.results)
    onPage([...assets])
    cursor = page.next_cursor ?? undefined
  } while (cursor)
  return assets
}

export async function removeFromAlbum(id: string, assetIds: readonly string[]): Promise<number> {
  const result = await unwrap(
    api.POST('/api/v1/albums/{id}/assets/remove', {
      params: { path: { id } },
      body: { asset_ids: [...assetIds] },
    }),
  )
  return result.removed
}
