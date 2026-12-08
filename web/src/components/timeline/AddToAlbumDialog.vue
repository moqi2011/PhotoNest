<script setup lang="ts">
/** 选择相册（或新建一个），把选中的照片加进去。 */
import { useQuery } from '@tanstack/vue-query'
import { NButton, NEmpty, NInput, NModal, NSpin } from 'naive-ui'
import { computed, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'

import type { Album } from '@/api/types'
import { albumKeys, fetchAlbums } from '@/timeline/batch'
import { thumbhashDataUrl } from '@/timeline/thumbhash'

const props = defineProps<{ show: boolean; count: number; busy: boolean }>()
const emit = defineEmits<{
  'update:show': [show: boolean]
  /** 选了已有相册 */
  choose: [album: Album]
  /** 新建相册 */
  create: [title: string]
}>()

const { t } = useI18n()

const albumsQuery = useQuery({
  queryKey: albumKeys.list(),
  queryFn: fetchAlbums,
  enabled: computed(() => props.show),
})
const albums = computed(() => albumsQuery.data.value ?? [])

const newTitle = ref('')
const trimmed = computed(() => newTitle.value.trim())

watch(
  () => props.show,
  (show) => {
    if (show) newTitle.value = ''
  },
)

function create(): void {
  if (trimmed.value && !props.busy) emit('create', trimmed.value)
}

function coverStyle(album: Album) {
  const url = album.cover?.urls.thumb
  const hash = thumbhashDataUrl(album.cover?.thumbhash ?? null)
  const layers = [url, hash].filter(Boolean).map((u) => `url(${u})`)
  return layers.length ? { backgroundImage: layers.join(', ') } : {}
}
</script>

<template>
  <NModal
    :show="show"
    preset="card"
    :title="t('selection.addToAlbumTitle', { count })"
    class="max-w-[480px]"
    :mask-closable="!busy"
    :close-on-esc="!busy"
    data-test="add-to-album"
    @update:show="emit('update:show', $event)"
  >
    <form class="flex gap-2 mb-4" @submit.prevent="create">
      <NInput
        v-model:value="newTitle"
        :placeholder="t('selection.newAlbumPlaceholder')"
        :maxlength="200"
        :disabled="busy"
        data-test="new-album-title"
      />
      <NButton
        type="primary"
        attr-type="submit"
        :disabled="!trimmed || busy"
        data-test="create-album"
      >
        {{ t('selection.createAlbum') }}
      </NButton>
    </form>

    <div v-if="albumsQuery.isPending.value" class="py-8 flex justify-center"><NSpin /></div>
    <div v-else-if="albumsQuery.isError.value" class="py-8 text-center">
      <NButton size="small" @click="albumsQuery.refetch()">
        {{ t('selection.albumsFailed') }}
      </NButton>
    </div>
    <NEmpty v-else-if="albums.length === 0" :description="t('selection.noAlbums')" class="py-6" />
    <ul v-else class="album-list" data-test="album-list">
      <li v-for="album in albums" :key="album.id">
        <button
          type="button"
          class="album"
          :disabled="busy"
          :data-album-id="album.id"
          @click="emit('choose', album)"
        >
          <span class="cover" :style="coverStyle(album)" />
          <span class="flex-1 min-w-0 text-left">
            <span class="block truncate font-medium">{{ album.title }}</span>
            <span class="block text-xs opacity-60">
              {{ t('selection.albumCount', { count: album.asset_count }) }}
            </span>
          </span>
        </button>
      </li>
    </ul>
  </NModal>
</template>

<style scoped>
.album-list {
  max-height: 50vh;
  margin: 0;
  padding: 0;
  overflow-y: auto;
  list-style: none;
}

.album {
  width: 100%;
  display: flex;
  align-items: center;
  gap: 12px;
  padding: 6px;
  border: 0;
  border-radius: 6px;
  color: inherit;
  font: inherit;
  background: none;
  cursor: pointer;
}

.album:hover:not(:disabled) {
  background: rgb(128 128 128 / 15%);
}

.album:disabled {
  cursor: default;
  opacity: 0.6;
}

.cover {
  flex: none;
  width: 48px;
  height: 48px;
  border-radius: 4px;
  background: rgb(128 128 128 / 20%) center / cover no-repeat;
}
</style>
