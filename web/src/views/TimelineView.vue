<script setup lang="ts">
/**
 * 时间线（文档 04 第 3.4 节）：
 * 1. 先取按月统计，未加载的月份按数量估算高度，滚动条与时间轴一开始就完整；
 * 2. 滚动或在时间轴上跳转到某个月时才加载这个月的照片；
 * 3. 虚拟滚动，只渲染视口附近的行。
 */
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { useVirtualizer } from '@tanstack/vue-virtual'
import { NButton, NEmpty, NResult, NSpin, useMessage } from 'naive-ui'
import { computed, nextTick, onBeforeUnmount, onMounted, ref, shallowRef, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'

import { ApiError } from '@/api/client'
import type { Album, AssetDetail, AssetListItem } from '@/api/types'
import AddToAlbumDialog from '@/components/timeline/AddToAlbumDialog.vue'
import AssetTile from '@/components/timeline/AssetTile.vue'
import SelectionBar from '@/components/timeline/SelectionBar.vue'
import TimeScrubber from '@/components/timeline/TimeScrubber.vue'
import PhotoViewer from '@/components/viewer/PhotoViewer.vue'
import { useElementSize } from '@/composables/useElementSize'
import { fetchMonth, fetchMonths, timelineKeys } from '@/timeline/api'
import { albumKeys, batch, createAlbum, requestDownload, startDownload } from '@/timeline/batch'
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
import { allSelected, BATCH_LIMIT, rangeIds, toggled, withAll } from '@/timeline/selection'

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

// ---- 多选与批量操作 ------------------------------------------------------------

const message = useMessage()
const selected = shallowRef(new Set<string>())
const selecting = computed(() => selected.value.size > 0)
/** 上次点选的照片，Shift 点选时从它选到当前这张 */
let anchorId: string | null = null

/** 已加载的照片，按时间线顺序 */
function loadedOrder(): AssetListItem[] {
  const result: AssetListItem[] = []
  for (const month of months.value) result.push(...(loadedAssets.value.get(month.key) ?? []))
  return result
}

const assetById = computed(() => {
  const map = new Map<string, AssetListItem>()
  for (const assets of loadedAssets.value.values()) for (const a of assets) map.set(a.id, a)
  return map
})

/** 选中的照片按时间线顺序（下载的 zip 里也是这个顺序） */
function selectedIds(): string[] {
  const ids = loadedOrder()
    .map((a) => a.id)
    .filter((id) => selected.value.has(id))
  const listed = new Set(ids)
  return [...ids, ...[...selected.value].filter((id) => !listed.has(id))]
}

const allFavorite = computed(() =>
  [...selected.value].every((id) => assetById.value.get(id)?.is_favorite ?? false),
)

function clearSelection(): void {
  selected.value = new Set()
  anchorId = null
}

async function onSelect(asset: AssetListItem, range: boolean): Promise<void> {
  const anchor = anchorId ? assetById.value.get(anchorId) : undefined
  anchorId = asset.id
  if (!range || !anchor || anchor.id === asset.id) {
    selected.value = toggled(selected.value, asset.id)
    return
  }
  // 中间还没加载的月份先加载，范围才完整
  const [lo, hi] = [anchor.local_date, asset.local_date].sort().map((d) => d.slice(0, 7))
  await Promise.all(
    months.value.filter((m) => m.key >= lo! && m.key <= hi!).map((m) => loadMonth(m)),
  )
  const order = loadedOrder().map((a) => a.id)
  selected.value = withAll(selected.value, rangeIds(order, anchor.id, asset.id), true)
}

function dayIds(month: string, date: string): string[] {
  return (loadedAssets.value.get(month) ?? []).filter((a) => a.local_date === date).map((a) => a.id)
}

function toggleDay(month: string, date: string): void {
  const ids = dayIds(month, date)
  selected.value = withAll(selected.value, ids, !allSelected(selected.value, ids))
}

/** 修改已加载的照片：返回 null 表示移除 */
function patchLoaded(ids: ReadonlySet<string>, change: (a: AssetListItem) => AssetListItem | null) {
  const next = new Map(loadedAssets.value)
  for (const [key, assets] of loadedAssets.value) {
    if (!assets.some((a) => ids.has(a.id))) continue
    const updated = assets.flatMap((a) => {
      if (!ids.has(a.id)) return [a]
      const changed = change(a)
      return changed ? [changed] : []
    })
    next.set(key, updated)
    queryClient.setQueryData(timelineKeys.month(key), updated)
  }
  loadedAssets.value = next
}

const busy = ref(false)

async function run(task: () => Promise<void>): Promise<void> {
  busy.value = true
  try {
    await task()
  } catch (error) {
    message.error(error instanceof ApiError ? error.message : t('errors.network'))
  } finally {
    busy.value = false
  }
}

function setFavorite(favorite: boolean): Promise<void> {
  const ids = selectedIds()
  return run(async () => {
    await batch(favorite ? 'favorite' : 'unfavorite', ids)
    patchLoaded(new Set(ids), (a) => ({ ...a, is_favorite: favorite }))
    void queryClient.invalidateQueries({ queryKey: ['asset'] })
    message.success(
      t(favorite ? 'selection.favorited' : 'selection.unfavorited', { count: ids.length }),
    )
    clearSelection()
  })
}

/** 删除后可以撤销（从回收站恢复） */
const undo = shallowRef<{ ids: string[] } | null>(null)
const UNDO_MS = 8000
let undoTimer: ReturnType<typeof setTimeout> | undefined
onBeforeUnmount(() => clearTimeout(undoTimer))

function remove(): Promise<void> {
  const ids = selectedIds()
  return run(async () => {
    await batch('delete', ids)
    patchLoaded(new Set(ids), () => null)
    clearSelection()
    void queryClient.invalidateQueries({ queryKey: timelineKeys.months() })
    void queryClient.invalidateQueries({ queryKey: ['asset'] })
    void queryClient.invalidateQueries({ queryKey: albumKeys.all })
    clearTimeout(undoTimer)
    undo.value = { ids }
    undoTimer = setTimeout(() => (undo.value = null), UNDO_MS)
  })
}

function undoDelete(): Promise<void> {
  const ids = undo.value?.ids ?? []
  undo.value = null
  clearTimeout(undoTimer)
  return run(async () => {
    await batch('restore', ids)
    // 按月统计变化后，数量不对的月份会重新加载（见上面的 watch(months)）
    await queryClient.invalidateQueries({ queryKey: timelineKeys.months() })
    void queryClient.invalidateQueries({ queryKey: albumKeys.all })
    message.success(t('selection.restored', { count: ids.length }))
  })
}

function download(): Promise<void> {
  const ids = selectedIds()
  if (ids.length > BATCH_LIMIT) {
    message.warning(t('selection.downloadLimit', { limit: BATCH_LIMIT }))
    return Promise.resolve()
  }
  return run(async () => {
    startDownload(await requestDownload(ids))
    message.info(t('selection.downloadStarted', { count: ids.length }))
    clearSelection()
  })
}

const albumDialog = ref(false)

function addToAlbum(target: Album | { title: string }): Promise<void> {
  const ids = selectedIds()
  return run(async () => {
    const album = 'id' in target ? target : await createAlbum(target.title)
    await batch('add_to_album', ids, album.id)
    void queryClient.invalidateQueries({ queryKey: albumKeys.all })
    void queryClient.invalidateQueries({ queryKey: ['asset'] })
    message.success(t('selection.added', { title: album.title }))
    albumDialog.value = false
    clearSelection()
  })
}

function onKeydown(event: KeyboardEvent): void {
  if (event.key !== 'Escape' || !selecting.value || viewerId.value || albumDialog.value) return
  clearSelection()
}

onMounted(() => window.addEventListener('keydown', onKeydown))
onBeforeUnmount(() => window.removeEventListener('keydown', onKeydown))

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
          <h3 v-else-if="item.kind === 'day'" class="day-title" :class="{ selecting }">
            <button
              type="button"
              class="day-check"
              :class="{ on: allSelected(selected, dayIds(item.month, item.date)) }"
              :aria-label="t('selection.selectDay')"
              data-test="day-check"
              @click="toggleDay(item.month, item.date)"
            >
              <svg viewBox="0 0 24 24" width="12" height="12">
                <path
                  d="M5 12.5l4.5 4.5L19 7.5"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="3"
                />
              </svg>
            </button>
            {{ formatDay(item.date) }}
          </h3>
          <div v-else class="relative">
            <AssetTile
              v-for="tile in item.tiles"
              :key="tile.item.id"
              :asset="tile.item"
              :width="tile.width"
              :height="item.height - GAP"
              :style="{ left: `${tile.x}px` }"
              :selected="selected.has(tile.item.id)"
              :selecting="selecting"
              @open="openAsset(tile.item.id)"
              @select="onSelect(tile.item, $event)"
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

    <SelectionBar
      v-if="selecting"
      :count="selected.size"
      :all-favorite="allFavorite"
      :busy="busy"
      @clear="clearSelection"
      @favorite="setFavorite"
      @add-to-album="albumDialog = true"
      @download="download"
      @delete="remove"
    />

    <AddToAlbumDialog
      v-model:show="albumDialog"
      :count="selected.size"
      :busy="busy"
      @choose="addToAlbum"
      @create="addToAlbum({ title: $event })"
    />

    <div v-if="undo" class="undo" role="status" data-test="undo-bar">
      <span>{{ t('selection.deleted', { count: undo.ids.length }) }}</span>
      <NButton text type="primary" data-test="undo" @click="undoDelete">
        {{ t('selection.undo') }}
      </NButton>
    </div>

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
  display: flex;
  align-items: flex-start;
  gap: 6px;
  font-size: 0.875rem;
  font-weight: 500;
}

/* 选择整天：悬停在日标题上或正在多选时显示 */
.day-check {
  width: 18px;
  height: 18px;
  margin-left: -24px;
  padding: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  border: 2px solid rgb(128 128 128 / 70%);
  border-radius: 50%;
  color: transparent;
  background: none;
  cursor: pointer;
  opacity: 0;
  transition:
    opacity 0.15s,
    margin-left 0.15s;
}

.day-title:hover .day-check,
.day-title.selecting .day-check,
.day-check:focus-visible {
  margin-left: 0;
  opacity: 1;
}

.day-check.on {
  color: #fff;
  border-color: #3b82f6;
  background: #3b82f6;
}

.undo {
  position: absolute;
  left: 50%;
  bottom: 24px;
  z-index: 20;
  transform: translateX(-50%);
  padding: 10px 16px;
  display: flex;
  align-items: center;
  gap: 16px;
  border-radius: 6px;
  color: #fff;
  background: #333;
  box-shadow: 0 2px 8px rgb(0 0 0 / 30%);
  white-space: nowrap;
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
