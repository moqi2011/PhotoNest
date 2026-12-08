import { api, unwrap } from '@/api/client'
import type { AssetListItem } from '@/api/types'

import { type Month, monthsFromBuckets } from './model'

/** 一次取 500 条（接口上限），大多数月份一次取完 */
const PAGE_SIZE = 500

export const timelineKeys = {
  all: ['timeline'] as const,
  months: () => [...timelineKeys.all, 'months'] as const,
  month: (key: string) => [...timelineKeys.all, 'month', key] as const,
}

export async function fetchMonths(): Promise<Month[]> {
  const data = await unwrap(
    api.GET('/api/v1/assets/buckets', { params: { query: { granularity: 'month' } } }),
  )
  return monthsFromBuckets(data.buckets)
}

/** 一个月的全部照片：超过一页时沿着 next_cursor 取完。 */
export async function fetchMonth(month: Month, signal?: AbortSignal): Promise<AssetListItem[]> {
  const assets: AssetListItem[] = []
  let cursor: string | undefined
  do {
    const page = await unwrap(
      api.GET('/api/v1/assets', {
        params: { query: { from: month.from, to: month.to, page_size: PAGE_SIZE, cursor } },
        signal,
      }),
    )
    assets.push(...page.results)
    cursor = page.next_cursor ?? undefined
  } while (cursor)
  return assets
}
