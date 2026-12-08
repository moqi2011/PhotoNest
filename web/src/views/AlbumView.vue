<script setup lang="ts">
/**
 * 相册详情：照片按相册的排序显示（与时间线一样的等高行布局、虚拟滚动），
 * 可以改名、改排序、设封面、移除照片、删除相册。
 */
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { useVirtualizer } from '@tanstack/vue-virtual'
import {
  NButton,
  NDropdown,
  NEmpty,
  NResult,
  NSelect,
  NSpin,
  useDialog,
  useMessage,
} from 'naive-ui'
import { computed, nextTick, onBeforeUnmount, ref, shallowRef, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'

import {
  type AlbumSortOrder,
  albumKeys,
  deleteAlbum,
  fetchAlbum,
  fetchAlbumAssets,
  removeFromAlbum,
  SORT_ORDERS,
  updateAlbum,
} from '@/albums/api'
import { ApiError } from '@/api/client'
import type { AssetDetail, AssetListItem } from '@/api/types'
import AlbumFormDialog from '@/components/albums/AlbumFormDialog.vue'
import { ICONS } from '@/components/icons'
import AssetTile from '@/components/timeline/AssetTile.vue'
import SelectionBar, { type SelectionAction } from '@/components/timeline/SelectionBar.vue'
import PhotoViewer from '@/components/viewer/PhotoViewer.vue'
import { useElementSize } from '@/composables/useElementSize'
import { useSelection } from '@/composables/useSelection'
import { useTask } from '@/composables/useTask'
import { batch, requestDownload, startDownload } from '@/timeline/batch'
import { aspectRatio, justify, targetRowHeight } from '@/timeline/layout'
import type { Month } from '@/timeline/model'
import { BATCH_LIMIT } from '@/timeline/selection'

const props = defineProps<{ id: string }>()

const { t } = useI18n()
const route = useRoute()
const router = useRouter()
const queryClient = useQueryClient()
const message = useMessage()
const dialog = useDialog()
const { busy, run } = useTask()

const PADDING = 16
const GAP = 4

// ---- 相册与照片 ---------------------------------------------------------------

const albumQuery = useQuery({
  queryKey: computed(() => albumKeys.detail(props.id)),
  queryFn: () => fetchAlbum(props.id),
})
const album = computed(() => albumQuery.data.value)
const notFound = computed(
  () => albumQuery.error.value instanceof ApiError && albumQuery.error.value.status === 404,
)

const assets = shallowRef<AssetListItem[]>([])
const assetsLoaded = ref(false)
const assetsFailed = ref(false)
let controller: AbortController | null = null

// 查看器、编辑对话框打开时 Esc 由它们处理（viewerId、editing 在下面定义，调用时才读取）
const selection = useSelection({
  order: () => assets.value.map((a) => a.id),
  escapeBlocked: () => Boolean(viewerId.value) || editing.value,
})
const { selected, selecting } = selection

/** 取相册的全部照片，边取边显示。改排序、移除照片后重新取 */
async function loadAssets(): Promise<void> {
  controller?.abort()
  const current = new AbortController()
  controller = current
  assetsLoaded.value = false
  assetsFailed.value = false
  try {
    await fetchAlbumAssets(props.id, (page) => (assets.value = page), current.signal)
    if (controller === current) assetsLoaded.value = true
  } catch {
    if (!current.signal.aborted) assetsFailed.value = true
  }
}

watch(
  () => props.id,
  () => {
    assets.value = []
    selection.clear()
    void loadAssets()
  },
  { immediate: true },
)
onBeforeUnmount(() => controller?.abort())

function refreshAlbum(): void {
  void queryClient.invalidateQueries({ queryKey: albumKeys.all })
}

// ---- 布局与虚拟滚动 ------------------------------------------------------------

const scroller = ref<HTMLElement | null>(null)
const { width: viewportWidth } = useElementSize(scroller)

const rows = computed(() => {
  const width = Math.max(viewportWidth.value - PADDING * 2, 0)
  return justify(assets.value, (a) => aspectRatio(a.width, a.height), {
    width,
    rowHeight: targetRowHeight(width),
    gap: GAP,
  })
})

const virtualizer = useVirtualizer(
  computed(() => ({
    count: rows.value.length,
    getScrollElement: () => scroller.value,
    estimateSize: (index: number) => (rows.value[index]?.height ?? 0) + GAP,
    overscan: 6,
  })),
)

watch(rows, () => virtualizer.value.measure())

// ---- 编辑相册 -----------------------------------------------------------------

const editing = ref(false)

const sortOptions = computed(() =>
  SORT_ORDERS.map((value) => ({ value, label: t(`albums.sortOrders.${value}`) })),
)

function changeSort(sortOrder: AlbumSortOrder): Promise<void> {
  return run(async () => {
    queryClient.setQueryData(
      albumKeys.detail(props.id),
      await updateAlbum(props.id, { sort_order: sortOrder }),
    )
    refreshAlbum()
    await loadAssets()
  })
}

function saveEdit(value: { title: string; description: string }): Promise<void> {
  return run(async () => {
    queryClient.setQueryData(albumKeys.detail(props.id), await updateAlbum(props.id, value))
    refreshAlbum()
    editing.value = false
  })
}

const menu = computed(() => [
  { key: 'edit', label: t('albums.edit') },
  { key: 'delete', label: t('albums.delete') },
])

function onMenu(key: string): void {
  if (key === 'edit') editing.value = true
  else if (key === 'delete') confirmDelete()
}

function confirmDelete(): void {
  const title = album.value?.title ?? ''
  dialog.warning({
    title: t('albums.delete'),
    content: t('albums.deleteConfirm', { title }),
    positiveText: t('albums.delete'),
    negativeText: t('albums.cancel'),
    onPositiveClick: () =>
      run(async () => {
        await deleteAlbum(props.id)
        queryClient.removeQueries({ queryKey: albumKeys.detail(props.id) })
        refreshAlbum()
        void queryClient.invalidateQueries({ queryKey: ['asset'] })
        message.success(t('albums.deleted', { title }))
        await router.push({ name: 'albums' })
      }),
  })
}

// ---- 大图查看 -----------------------------------------------------------------
// 与时间线一样用 ?asset=<id>。整个相册当作一“组”交给查看器；照片全部取完后再打开，
// 这样要看的照片要么在列表里，要么不在相册中

const ALBUM_GROUP = 'album'
const viewerMonths = computed<Month[]>(() => [
  { key: ALBUM_GROUP, from: '', to: '', count: assets.value.length },
])
const viewerAssets = computed(() => new Map([[ALBUM_GROUP, assets.value]]))
const requestedId = computed(() =>
  typeof route.query.asset === 'string' ? route.query.asset : null,
)
const viewerId = computed(() => {
  const id = requestedId.value
  return id && assetsLoaded.value && assets.value.some((a) => a.id === id) ? id : null
})
let pushedHistory = false

watch([requestedId, assetsLoaded], ([id, loaded]) => {
  if (!id) pushedHistory = false
  if (id && loaded && !assets.value.some((a) => a.id === id)) {
    message.warning(t('albums.notInAlbum'))
    void router.replace({ query: queryWith(null) })
  }
})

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
  void router.replace({ query: queryWith(id) })
}

function onViewerClose(id: string | null): void {
  if (pushedHistory) router.back()
  else void router.replace({ query: queryWith(null) })
  if (id) void nextTick(() => reveal(id))
}

function onViewerUpdated(detail: AssetDetail): void {
  patchAssets(new Set([detail.id]), (a) => ({ ...a, is_favorite: detail.is_favorite }))
}

/** 关闭查看器后，最后看的那张如果不在视口里，滚动到它 */
function reveal(id: string): void {
  const index = rows.value.findIndex((row) => row.tiles.some((tile) => tile.item.id === id))
  if (index >= 0) virtualizer.value.scrollToIndex(index, { align: 'auto' })
}

// ---- 多选与批量操作 ------------------------------------------------------------

const allFavorite = computed(() =>
  assets.value.filter((a) => selected.value.has(a.id)).every((a) => a.is_favorite),
)

const selectionActions = computed<SelectionAction[]>(() => [
  {
    key: 'favorite',
    icon: 'heart',
    filled: allFavorite.value,
    label: t(allFavorite.value ? 'selection.unfavorite' : 'selection.favorite'),
  },
  ...(selected.value.size === 1
    ? [{ key: 'cover', icon: 'cover', label: t('albums.setCover') } as const]
    : []),
  { key: 'download', icon: 'download', label: t('selection.download') },
  { key: 'remove', icon: 'remove', label: t('albums.removeFromAlbum') },
])

function patchAssets(ids: ReadonlySet<string>, change: (a: AssetListItem) => AssetListItem | null) {
  assets.value = assets.value.flatMap((a) => {
    if (!ids.has(a.id)) return [a]
    const changed = change(a)
    return changed ? [changed] : []
  })
}

function onSelectionAction(key: string): void {
  const ids = selection.ids()
  if (key === 'favorite') {
    const favorite = !allFavorite.value
    void run(async () => {
      await batch(favorite ? 'favorite' : 'unfavorite', ids)
      patchAssets(new Set(ids), (a) => ({ ...a, is_favorite: favorite }))
      // 时间线上的收藏角标
      void queryClient.invalidateQueries({ queryKey: ['timeline'] })
      void queryClient.invalidateQueries({ queryKey: ['asset'] })
      message.success(
        t(favorite ? 'selection.favorited' : 'selection.unfavorited', { count: ids.length }),
      )
      selection.clear()
    })
  } else if (key === 'cover') {
    void run(async () => {
      const updated = await updateAlbum(props.id, { cover_asset_id: ids[0] })
      queryClient.setQueryData(albumKeys.detail(props.id), updated)
      refreshAlbum()
      message.success(t('albums.coverSet'))
      selection.clear()
    })
  } else if (key === 'download') {
    if (ids.length > BATCH_LIMIT) {
      message.warning(t('selection.downloadLimit', { limit: BATCH_LIMIT }))
      return
    }
    void run(async () => {
      startDownload(await requestDownload(ids))
      message.info(t('selection.downloadStarted', { count: ids.length }))
      selection.clear()
    })
  } else if (key === 'remove') {
    void run(async () => {
      for (let i = 0; i < ids.length; i += BATCH_LIMIT) {
        await removeFromAlbum(props.id, ids.slice(i, i + BATCH_LIMIT))
      }
      patchAssets(new Set(ids), () => null)
      refreshAlbum()
      void queryClient.invalidateQueries({ queryKey: ['asset'] })
      message.success(t('albums.removed', { count: ids.length }))
      selection.clear()
    })
  }
}
</script>

<template>
  <div class="relative h-full flex flex-col">
    <div v-if="albumQuery.isPending.value" class="py-24 flex justify-center"><NSpin /></div>
    <NResult
      v-else-if="notFound"
      status="404"
      :title="t('albums.notFound')"
      class="pt-16"
      data-test="album-not-found"
    >
      <template #footer>
        <RouterLink v-slot="{ navigate }" :to="{ name: 'albums' }" custom>
          <NButton @click="navigate">{{ t('albums.back') }}</NButton>
        </RouterLink>
      </template>
    </NResult>
    <NResult
      v-else-if="albumQuery.isError.value || !album"
      status="error"
      :title="t('albums.loadFailed')"
      class="pt-16"
    >
      <template #footer>
        <NButton @click="albumQuery.refetch()">{{ t('common.retry') }}</NButton>
      </template>
    </NResult>

    <template v-else>
      <header class="header" data-test="album-header">
        <RouterLink v-slot="{ navigate }" :to="{ name: 'albums' }" custom>
          <NButton quaternary circle :aria-label="t('albums.back')" @click="navigate">
            <svg class="icon" viewBox="0 0 24 24"><path :d="ICONS.back" /></svg>
          </NButton>
        </RouterLink>
        <div class="flex-1 min-w-0">
          <h1 class="m-0 text-xl font-semibold truncate" data-test="album-title">
            {{ album.title }}
          </h1>
          <div class="text-sm opacity-60" data-test="album-count">
            {{ t('albums.count', { count: album.asset_count }) }}
          </div>
        </div>
        <NSelect
          :value="album.sort_order"
          :options="sortOptions"
          :disabled="busy"
          size="small"
          class="sort"
          :aria-label="t('albums.sort')"
          data-test="album-sort"
          @update:value="changeSort"
        />
        <NDropdown :options="menu" trigger="click" @select="onMenu">
          <NButton quaternary circle :aria-label="t('albums.edit')" data-test="album-menu">
            <svg class="icon" viewBox="0 0 24 24"><path :d="ICONS.more" /></svg>
          </NButton>
        </NDropdown>
      </header>
      <p v-if="album.description" class="description" data-test="album-description">
        {{ album.description }}
      </p>

      <div ref="scroller" class="flex-1 overflow-y-auto" data-test="album-grid">
        <div class="relative w-full" :style="{ height: `${virtualizer.getTotalSize()}px` }">
          <div
            v-for="virtual in virtualizer.getVirtualItems()"
            :key="String(virtual.key)"
            class="absolute top-0 left-0 w-full"
            :style="{
              transform: `translateY(${virtual.start}px)`,
              height: `${virtual.size}px`,
              paddingLeft: `${PADDING}px`,
              paddingRight: `${PADDING}px`,
            }"
          >
            <div class="relative">
              <AssetTile
                v-for="tile in rows[virtual.index]?.tiles ?? []"
                :key="tile.item.id"
                :asset="tile.item"
                :width="tile.width"
                :height="rows[virtual.index]!.height"
                :style="{ left: `${tile.x}px` }"
                :selected="selected.has(tile.item.id)"
                :selecting="selecting"
                @open="openAsset(tile.item.id)"
                @select="selection.select(tile.item.id, $event)"
              />
            </div>
          </div>
        </div>

        <div v-if="assetsFailed" class="py-8 text-center">
          <NButton size="small" @click="loadAssets">{{ t('albums.loadFailed') }}</NButton>
        </div>
        <div v-else-if="!assetsLoaded" class="py-8 flex justify-center"><NSpin size="small" /></div>
        <NEmpty
          v-else-if="assets.length === 0"
          :description="t('albums.emptyAlbum')"
          class="pt-16"
          data-test="album-empty"
        />
      </div>
    </template>

    <PhotoViewer
      :months="viewerMonths"
      :assets="viewerAssets"
      :asset-id="viewerId"
      @change="onViewerChange"
      @close="onViewerClose"
      @updated="onViewerUpdated"
    />

    <SelectionBar
      v-if="selecting"
      :count="selected.size"
      :busy="busy"
      :actions="selectionActions"
      @clear="selection.clear"
      @action="onSelectionAction"
    />

    <AlbumFormDialog
      v-model:show="editing"
      :heading="t('albums.editTitle')"
      :busy="busy"
      :initial-title="album?.title"
      :initial-description="album?.description"
      @submit="saveEdit"
    />
  </div>
</template>

<style scoped>
.header {
  padding: 12px 16px 8px 8px;
  display: flex;
  align-items: center;
  gap: 8px;
}

.description {
  margin: 0 16px 12px;
  white-space: pre-line;
  opacity: 0.8;
}

.sort {
  width: 170px;
}

.icon {
  width: 20px;
  height: 20px;
  fill: none;
  stroke: currentColor;
  stroke-width: 2;
  stroke-linecap: round;
  stroke-linejoin: round;
}

@media (width < 640px) {
  .sort {
    width: 130px;
  }
}
</style>
