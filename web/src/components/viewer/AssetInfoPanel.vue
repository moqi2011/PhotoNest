<script setup lang="ts">
/**
 * 详情侧栏（W-4）：拍摄时间、收藏、备注、相机与拍摄参数、文件、位置、所属相册、全部 EXIF。
 * 位置小地图在 M3 加入；修改拍摄时间与位置另做。
 */
import { useMutation, useQuery, useQueryClient } from '@tanstack/vue-query'
import { NButton, NCollapse, NCollapseItem, NInput, NSpin, NTag, useMessage } from 'naive-ui'
import { computed, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'

import { api, unwrap } from '@/api/client'
import type { AssetDetail } from '@/api/types'
import { formatDuration } from '@/timeline/format'
import {
  cameraName,
  exifEntries,
  exposureSummary,
  formatBytes,
  formatCoordinates,
  formatDimensions,
  formatTakenAt,
  osmUrl,
} from '@/viewer/info'

const props = defineProps<{ assetId: string }>()
const emit = defineEmits<{ close: []; updated: [asset: AssetDetail] }>()

const { t, te } = useI18n()
const message = useMessage()
const queryClient = useQueryClient()

const queryKey = computed(() => ['asset', props.assetId] as const)
const query = useQuery({
  queryKey,
  queryFn: ({ signal }) =>
    unwrap(api.GET('/api/v1/assets/{id}', { params: { path: { id: props.assetId } }, signal })),
})
const asset = computed(() => query.data.value)

const update = useMutation({
  mutationFn: (body: { is_favorite?: boolean; description?: string }) =>
    unwrap(api.PATCH('/api/v1/assets/{id}', { params: { path: { id: props.assetId } }, body })),
  onSuccess: (detail) => {
    queryClient.setQueryData(['asset', detail.id], detail)
    emit('updated', detail)
  },
  onError: () => message.error(t('info.saveFailed')),
})

// ---- 备注：失去焦点时保存 -------------------------------------------------------

const draft = ref('')
watch(
  () => asset.value?.description,
  (description) => (draft.value = description ?? ''),
  { immediate: true },
)

function saveDescription(): void {
  const current = asset.value
  if (!current || draft.value === current.description) return
  update.mutate({ description: draft.value })
}

function toggleFavorite(): void {
  if (asset.value) update.mutate({ is_favorite: !asset.value.is_favorite })
}

// ---- 显示 --------------------------------------------------------------------

const takenAt = computed(() =>
  asset.value ? formatTakenAt(asset.value.taken_at, asset.value.taken_tz_offset) : null,
)
const camera = computed(() =>
  asset.value ? cameraName(asset.value.camera_make, asset.value.camera_model) : '',
)
const exposure = computed(() => exposureSummary(asset.value?.exif))
const dimensions = computed(() =>
  asset.value ? formatDimensions(asset.value.width, asset.value.height) : '',
)
const duration = computed(() =>
  asset.value?.type === 'video' ? formatDuration(asset.value.duration_ms) : '',
)
const exif = computed(() => exifEntries(asset.value?.exif))

/** 子类型、文件角色的中文名；不认识的值原样显示 */
function label(group: 'subtypes' | 'roles', value: string): string {
  const key = `info.${group}.${value}`
  return te(key) ? t(key) : value
}
</script>

<template>
  <aside class="pv-info" data-test="info-panel" :aria-label="t('info.title')">
    <header class="pv-info__header">
      <h2>{{ t('info.title') }}</h2>
      <NButton quaternary circle size="small" :aria-label="t('info.close')" @click="emit('close')">
        ✕
      </NButton>
    </header>

    <div v-if="query.isPending.value" class="pv-info__state"><NSpin size="small" /></div>
    <div v-else-if="query.isError.value" class="pv-info__state">
      <p>{{ t('info.loadFailed') }}</p>
      <NButton size="small" @click="query.refetch()">{{ t('common.retry') }}</NButton>
    </div>

    <template v-else-if="asset">
      <section class="pv-info__section">
        <div class="pv-info__row">
          <div>
            <div class="pv-info__primary" data-test="info-taken-at">{{ takenAt?.text }}</div>
            <div class="pv-info__secondary">
              {{ takenAt?.zone ?? t('info.unknownZone') }}
            </div>
          </div>
          <NButton
            quaternary
            circle
            data-test="info-favorite"
            :aria-pressed="asset.is_favorite"
            :aria-label="asset.is_favorite ? t('info.unfavorite') : t('info.favorite')"
            :loading="update.isPending.value && update.variables.value?.is_favorite !== undefined"
            @click="toggleFavorite"
          >
            <span class="pv-info__heart" :class="{ 'pv-info__heart--on': asset.is_favorite }">
              {{ asset.is_favorite ? '♥' : '♡' }}
            </span>
          </NButton>
        </div>
        <div v-if="asset.subtypes.length" class="pv-info__tags">
          <NTag v-for="subtype in asset.subtypes" :key="subtype" size="small" :bordered="false">
            {{ label('subtypes', subtype) }}
          </NTag>
        </div>
      </section>

      <section class="pv-info__section">
        <NInput
          v-model:value="draft"
          type="textarea"
          data-test="info-description"
          :placeholder="t('info.descriptionPlaceholder')"
          :autosize="{ minRows: 1, maxRows: 8 }"
          :maxlength="10000"
          @blur="saveDescription"
        />
      </section>

      <section v-if="camera || exposure.length || asset.lens_model" class="pv-info__section">
        <h3>{{ t('info.camera') }}</h3>
        <div v-if="camera" class="pv-info__primary" data-test="info-camera">{{ camera }}</div>
        <div v-if="asset.lens_model" class="pv-info__secondary">{{ asset.lens_model }}</div>
        <div v-if="exposure.length" class="pv-info__exposure" data-test="info-exposure">
          <span v-for="part in exposure" :key="part">{{ part }}</span>
        </div>
      </section>

      <section class="pv-info__section">
        <h3>{{ t('info.file') }}</h3>
        <div class="pv-info__primary pv-info__break">{{ asset.original_filename }}</div>
        <div v-if="dimensions" class="pv-info__secondary">{{ dimensions }}</div>
        <div v-if="duration" class="pv-info__secondary">{{ duration }}</div>
        <ul class="pv-info__files" data-test="info-files">
          <li v-for="file in asset.files" :key="file.role">
            <span>{{ label('roles', file.role) }}</span>
            <span class="pv-info__secondary"
              >{{ formatBytes(file.size) }} · {{ file.mime_type }}</span
            >
          </li>
        </ul>
      </section>

      <section v-if="asset.location" class="pv-info__section">
        <h3>{{ t('info.location') }}</h3>
        <a
          class="pv-info__link"
          data-test="info-location"
          :href="osmUrl(asset.location.lat, asset.location.lon)"
          target="_blank"
          rel="noopener noreferrer"
        >
          {{ formatCoordinates(asset.location.lat, asset.location.lon) }}
        </a>
      </section>

      <section class="pv-info__section">
        <h3>{{ t('info.albums') }}</h3>
        <div v-if="asset.albums.length" class="pv-info__tags" data-test="info-albums">
          <NTag v-for="album in asset.albums" :key="album.id" size="small">
            {{ album.title }}
          </NTag>
        </div>
        <div v-else class="pv-info__secondary">{{ t('info.noAlbums') }}</div>
      </section>

      <section v-if="exif.length" class="pv-info__section">
        <NCollapse>
          <NCollapseItem :title="t('info.allExif', { count: exif.length })" name="exif">
            <dl class="pv-info__exif">
              <template v-for="[key, value] in exif" :key="key">
                <dt>{{ key }}</dt>
                <dd>{{ value }}</dd>
              </template>
            </dl>
          </NCollapseItem>
        </NCollapse>
      </section>
    </template>
  </aside>
</template>

<style>
/* 渲染在 PhotoSwipe 的根元素里（body 下），不能用 scoped 样式 */
.pv-info {
  position: absolute;
  top: 0;
  right: 0;
  bottom: 0;
  z-index: 20;
  width: var(--pv-info-width);
  overflow-y: auto;
  box-sizing: border-box;
  padding: 0 20px 32px;
  color: #e5e5e5;
  font-size: 14px;
  line-height: 1.5;
  background: #1c1c1e;
  overscroll-behavior: contain;
}

.pv-info__header {
  position: sticky;
  top: 0;
  z-index: 1;
  display: flex;
  align-items: center;
  justify-content: space-between;
  height: 60px;
  background: #1c1c1e;
}

.pv-info__header h2 {
  margin: 0;
  font-size: 16px;
  font-weight: 600;
}

.pv-info__section {
  padding: 14px 0;
  border-bottom: 1px solid rgb(255 255 255 / 8%);
}

.pv-info__section:last-child {
  border-bottom: none;
}

.pv-info__section h3 {
  margin: 0 0 6px;
  font-size: 12px;
  font-weight: 500;
  color: rgb(255 255 255 / 55%);
}

.pv-info__row {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 8px;
}

.pv-info__primary {
  color: #f5f5f5;
}

.pv-info__secondary {
  color: rgb(255 255 255 / 60%);
  font-size: 13px;
}

.pv-info__break {
  overflow-wrap: anywhere;
}

.pv-info__heart {
  font-size: 20px;
  line-height: 1;
}

.pv-info__heart--on {
  color: #ff453a;
}

.pv-info__tags {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-top: 8px;
}

.pv-info__exposure {
  display: flex;
  flex-wrap: wrap;
  gap: 4px 14px;
  margin-top: 4px;
  color: rgb(255 255 255 / 75%);
  font-variant-numeric: tabular-nums;
}

.pv-info__files {
  margin: 6px 0 0;
  padding: 0;
  list-style: none;
}

.pv-info__files li {
  display: flex;
  justify-content: space-between;
  gap: 8px;
  padding: 2px 0;
}

.pv-info__link {
  color: #64b5f6;
  text-decoration: none;
}

.pv-info__link:hover {
  text-decoration: underline;
}

.pv-info__exif {
  display: grid;
  grid-template-columns: minmax(0, 2fr) minmax(0, 3fr);
  gap: 2px 10px;
  margin: 0;
  font-size: 12px;
}

.pv-info__exif dt {
  overflow: hidden;
  color: rgb(255 255 255 / 55%);
  text-overflow: ellipsis;
}

.pv-info__exif dd {
  margin: 0;
  overflow-wrap: anywhere;
}

.pv-info__state {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 12px;
  padding: 48px 0;
}
</style>
