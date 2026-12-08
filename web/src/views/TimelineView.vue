<script setup lang="ts">
/**
 * 时间线（文档 04 第 3.4 节）：
 * 1. 先取按月统计，未加载的月份按数量估算高度，滚动条与时间轴一开始就完整；
 * 2. 滚动或在时间轴上跳转到某个月时才加载这个月的照片；
 * 3. 虚拟滚动，只渲染视口附近的行。
 */
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { useVirtualizer } from '@tanstack/vue-virtual'
import { NButton, NEmpty, NResult, NSpin } from 'naive-ui'
import { computed, nextTick, onBeforeUnmount, ref, shallowRef, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'

import type { AssetDetail, AssetListItem } from '@/api/types'
import AssetTile from '@/components/timeline/AssetTile.vue'
import TimeScrubber from '@/components/timeline/TimeScrubber.vue'
import PhotoViewer from '@/components/viewer/PhotoViewer.vue'
import { useElementSize } from '@/composables/useElementSize'
import { fetchMonth, fetchMonths, timelineKeys } from '@/timeline/api'
import { formatDay, formatMonth } from '@/timeline/format'
import { targetRowHeight } from '@/timeline/layout'
import {
  anchoredScrollTop,
  buildMonthItems,
  buildTimeline,
  type Geometry,
  type Month,
  type TimelineItem,
} from '@/timeline/model'

const { t } = useI18n()
const queryClient = useQueryClient()

/** 左右留白 */
const PADDING = 16
const GAP = 4
/** 停止滚动一会儿后才加载，拖动时间轴快速划过的月份不加载 */
const LOAD_DELAY_MS = 120
const MONTH_STALE_MS = 5 * 60_000

const scroller = ref<HTMLElement | null>(null)
const { width: viewportWidth, height: viewportHeight } = useElementSize(scroller)
const scrollTop = ref(0)

const geometry = computed<Geometry>(() => {
  const width = Math.max(viewportWidth.value - PADDING * 2, 0)
  return { width, rowHeight: targetRowHeight(width), gap: GAP }
})

// ---- 数据 -------------------------------------------------------------------

const monthsQuery = useQuery({ queryKey: timelineKeys.months(), queryFn: fetchMonths })
const months = computed<Month[]>(() => monthsQuery.data.value ?? [])
const monthByKey = computed(() => new Map(months.value.map((m) => [m.key, m])))

/** 已加载月份的照片。整体替换（不原地修改），让依赖它的 computed 重新计算 */
const loadedAssets = shallowRef(new Map<string, AssetListItem[]>())
const loading = new Set<string>()
const failedMonths = shallowRef(new Set<string>())

/** 每个月的布局只在照片或宽度变化时重算 */
const layoutCache = new Map<
  string,
  { assets: AssetListItem[]; width: number; items: TimelineItem[] }
>()

const monthItems = computed(() => {
  const result = new Map<string, TimelineItem[]>()
  for (const [key, assets] of loadedAssets.value) {
    const month = monthByKey.value.get(key)
    if (!month) continue
    const cached = layoutCache.get(key)
    if (cached && cached.assets === assets && cached.width === geometry.value.width) {
      result.set(key, cached.items)
      continue
    }
    const items = buildMonthItems(month, assets, geometry.value)
    layoutCache.set(key, { assets, width: geometry.value.width, items })
    result.set(key, items)
  }
  return result
})

const timeline = computed(() => buildTimeline(months.value, monthItems.value, geometry.value))

// 新照片上传后按月统计会变化：数量变了的月份丢弃，重新加载
watch(months, (list) => {
  const counts = new Map(list.map((m) => [m.key, m.count]))
  const kept = new Map<string, AssetListItem[]>()
  for (const [key, assets] of loadedAssets.value) {
    if (counts.get(key) === assets.length) kept.set(key, assets)
    else queryClient.removeQueries({ queryKey: timelineKeys.month(key) })
  }
  loadedAssets.value = kept
  scheduleLoad()
})

async function loadMonth(month: Month): Promise<void> {
  if (loading.has(month.key) || loadedAssets.value.has(month.key)) return
  loading.add(month.key)
  try {
    const assets = await queryClient.fetchQuery({
      queryKey: timelineKeys.month(month.key),
      queryFn: ({ signal }) => fetchMonth(month, signal),
      staleTime: MONTH_STALE_MS,
    })
    loadedAssets.value = new Map(loadedAssets.value).set(month.key, assets)
    if (failedMonths.value.has(month.key)) {
      const failed = new Set(failedMonths.value)
      failed.delete(month.key)
      failedMonths.value = failed
    }
  } catch {
    failedMonths.value = new Set(failedMonths.value).add(month.key)
  } finally {
    loading.delete(month.key)
  }
}

// ---- 虚拟滚动 -----------------------------------------------------------------

const virtualizer = useVirtualizer(
  computed(() => {
    const items = timeline.value.items
    return {
      count: items.length,
      getScrollElement: () => scroller.value,
      // 高度由布局算出，即为实际高度
      estimateSize: (index: number) => items[index]?.height ?? 0,
      getItemKey: (index: number) => items[index]?.key ?? index,
      overscan: 8,
    }
  }),
)

const rendered = computed(() =>
  virtualizer.value
    .getVirtualItems()
    .map((virtual) => ({ virtual, item: timeline.value.items[virtual.index] }))
    .filter((entry): entry is { virtual: typeof entry.virtual; item: TimelineItem } =>
      Boolean(entry.item),
    ),
)

// 某个月加载完（或窗口宽度变化）后条目高度改变：保持视口里的内容不跳动
watch(timeline, async (after, before) => {
  virtualizer.value.measure()
  const el = scroller.value
  if (!el || !before || before.items.length === 0) return
  const top = anchoredScrollTop(el.scrollTop, months.value, before, after)
  if (Math.abs(top - el.scrollTop) < 1) return
  await nextTick()
  el.scrollTop = top
  scrollTop.value = top
})

let loadTimer: ReturnType<typeof setTimeout> | undefined

function scheduleLoad(): void {
  clearTimeout(loadTimer)
  loadTimer = setTimeout(() => {
    for (const { item } of rendered.value) {
      if (item.kind !== 'placeholder') continue
      const month = monthByKey.value.get(item.month)
      if (month && !failedMonths.value.has(month.key)) void loadMonth(month)
    }
  }, LOAD_DELAY_MS)
}

watch(rendered, scheduleLoad)
onBeforeUnmount(() => clearTimeout(loadTimer))

let frame = 0
function onScroll(): void {
  cancelAnimationFrame(frame)
  frame = requestAnimationFrame(() => {
    scrollTop.value = scroller.value?.scrollTop ?? 0
  })
}

function seek(offset: number): void {
  if (scroller.value) scroller.value.scrollTop = offset
}

function retry(monthKey: string): void {
  const failed = new Set(failedMonths.value)
  failed.delete(monthKey)
  failedMonths.value = failed
  const month = monthByKey.value.get(monthKey)
  if (month) void loadMonth(month)
}

// ---- 大图查看 -----------------------------------------------------------------
// 地址栏 ?asset=<id> 表示正在看哪一张：刷新、分享链接能回到这张，浏览器后退关闭查看器

const route = useRoute()
const router = useRouter()
const viewerId = computed(() => (typeof route.query.asset === 'string' ? route.query.asset : null))
/** 查看器是从时间线点开的（push 了一条历史记录），关闭时后退即可 */
let pushedHistory = false
let lastViewed: string | null = null

function queryWith(asset: string | null) {
  const rest = { ...route.query }
  delete rest.asset
  return asset ? { ...rest, asset } : rest
}

function openAsset(id: string): void {
  pushedHistory = true
  void router.push({ query: queryWith(id) })
}

function onViewerChange(id: string): void {
  lastViewed = id
  void router.replace({ query: queryWith(id) })
}

function onViewerClose(id: string | null): void {
  if (id) lastViewed = id
  if (pushedHistory) router.back()
  else void router.replace({ query: queryWith(null) })
}

/** 在详情侧栏里改了收藏等：更新时间线上的这张（收藏角标） */
function onViewerUpdated(detail: AssetDetail): void {
  const key = detail.local_date.slice(0, 7)
  const assets = loadedAssets.value.get(key)
  const index = assets?.findIndex((a) => a.id === detail.id) ?? -1
  if (!assets || index < 0) return
  const next = [...assets]
  next[index] = { ...assets[index]!, is_favorite: detail.is_favorite }
  loadedAssets.value = new Map(loadedAssets.value).set(key, next)
  queryClient.setQueryData(timelineKeys.month(key), next)
}

function onViewerLoadMonth(key: string): void {
  const month = monthByKey.value.get(key)
  if (month && !failedMonths.value.has(key)) void loadMonth(month)
}

/** 关闭查看器后，最后看的那张如果不在视口里，滚动到它 */
function reveal(id: string): void {
  const index = timeline.value.items.findIndex(
    (item) => item.kind === 'row' && item.tiles.some((tile) => tile.item.id === id),
  )
  if (index < 0) return
  const el = scroller.value
  const item = virtualizer.value.measurementsCache[index]
  if (el && item && item.start >= el.scrollTop && item.end <= el.scrollTop + el.clientHeight) return
  virtualizer.value.scrollToIndex(index, { align: 'center' })
}

watch(viewerId, (id, previous) => {
  if (id) {
    lastViewed = id
    return
  }
  pushedHistory = false
  const last = lastViewed ?? previous
  if (last) void nextTick(() => reveal(last))
})

/** 未加载月份的灰色背景：与照片行等高的横条 */
const placeholderPattern = computed(() => {
  const { rowHeight, gap } = geometry.value
  return {
    backgroundImage: `linear-gradient(to bottom, var(--ph) ${rowHeight}px, transparent ${rowHeight}px)`,
    backgroundSize: `100% ${rowHeight + gap}px`,
  }
})
</script>

<template>
  <div class="relative h-full flex">
    <div
      ref="scroller"
      data-test="timeline"
      class="scroller flex-1 h-full overflow-y-auto"
      @scroll.passive="onScroll"
    >
      <div class="relative w-full" :style="{ height: `${timeline.totalHeight}px` }">
        <div
          v-for="{ virtual, item } in rendered"
          :key="String(virtual.key)"
          class="absolute top-0 left-0 w-full"
          :style="{
            transform: `translateY(${virtual.start}px)`,
            height: `${virtual.size}px`,
            paddingLeft: `${PADDING}px`,
            paddingRight: `${PADDING}px`,
          }"
        >
          <template v-if="item.kind === 'placeholder'">
            <h2 class="month-title">{{ formatMonth(item.month) }}</h2>
            <div v-if="failedMonths.has(item.month)" class="py-8 text-center">
              <NButton size="small" @click="retry(item.month)">
                {{ t('timeline.monthFailed') }}
              </NButton>
            </div>
            <div v-else class="placeholder h-[calc(100%-56px)]" :style="placeholderPattern" />
          </template>
          <h2 v-else-if="item.kind === 'month'" class="month-title">
            {{ formatMonth(item.month) }}
          </h2>
          <h3 v-else-if="item.kind === 'day'" class="day-title">{{ formatDay(item.date) }}</h3>
          <div v-else class="relative">
            <AssetTile
              v-for="tile in item.tiles"
              :key="tile.item.id"
              :asset="tile.item"
              :width="tile.width"
              :height="item.height - GAP"
              :style="{ left: `${tile.x}px` }"
              @open="openAsset(tile.item.id)"
            />
          </div>
        </div>
      </div>
    </div>

    <PhotoViewer
      :months="months"
      :assets="loadedAssets"
      :asset-id="viewerId"
      @load-month="onViewerLoadMonth"
      @change="onViewerChange"
      @close="onViewerClose"
      @updated="onViewerUpdated"
    />

    <TimeScrubber
      v-if="months.length > 0"
      :months="months"
      :month-starts="timeline.monthStarts"
      :total-height="timeline.totalHeight"
      :scroll-top="scrollTop"
      :viewport-height="viewportHeight"
      @seek="seek"
    />

    <div v-if="monthsQuery.isPending.value" class="overlay">
      <NSpin />
    </div>
    <div v-else-if="monthsQuery.isError.value" class="overlay">
      <NResult status="error" :title="t('timeline.loadFailed')">
        <template #footer>
          <NButton @click="monthsQuery.refetch()">{{ t('common.retry') }}</NButton>
        </template>
      </NResult>
    </div>
    <div v-else-if="months.length === 0" class="overlay">
      <NEmpty :description="t('timeline.empty')" />
    </div>
  </div>
</template>

<style scoped>
/* 用右侧时间轴代替滚动条 */
.scroller {
  scrollbar-width: none;
}

.scroller::-webkit-scrollbar {
  display: none;
}

.month-title {
  height: 56px;
  margin: 0;
  padding-top: 20px;
  box-sizing: border-box;
  font-size: 1.25rem;
  font-weight: 600;
}

.day-title {
  height: 36px;
  margin: 0;
  padding-top: 10px;
  box-sizing: border-box;
  font-size: 0.875rem;
  font-weight: 500;
  opacity: 0.8;
}

.placeholder {
  --ph: rgb(128 128 128 / 15%);
}

.overlay {
  position: absolute;
  inset: 0;
  display: flex;
  align-items: center;
  justify-content: center;
}
</style>
