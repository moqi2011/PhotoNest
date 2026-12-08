<script setup lang="ts">
/** 我的相册：封面网格，最近更新的在前。 */
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { NButton, NEmpty, NResult, NSpin } from 'naive-ui'
import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'

import { albumKeys, createAlbum, fetchAlbums } from '@/albums/api'
import type { Album } from '@/api/types'
import AlbumFormDialog from '@/components/albums/AlbumFormDialog.vue'
import { useTask } from '@/composables/useTask'
import { thumbhashDataUrl } from '@/timeline/thumbhash'

const { t } = useI18n()
const router = useRouter()
const queryClient = useQueryClient()
const { busy, run } = useTask()

const albumsQuery = useQuery({ queryKey: albumKeys.list(), queryFn: fetchAlbums })
const albums = computed(() => albumsQuery.data.value ?? [])

const creating = ref(false)

function create(value: { title: string; description: string }): Promise<void> {
  return run(async () => {
    const album = await createAlbum(value.title, value.description)
    void queryClient.invalidateQueries({ queryKey: albumKeys.all })
    creating.value = false
    await router.push({ name: 'album', params: { id: album.id } })
  })
}

function coverStyle(album: Album) {
  const layers = [album.cover?.urls.thumb, thumbhashDataUrl(album.cover?.thumbhash)]
    .filter(Boolean)
    .map((url) => `url(${url})`)
  return layers.length ? { backgroundImage: layers.join(', ') } : {}
}
</script>

<template>
  <div class="h-full overflow-y-auto">
    <div class="max-w-[1400px] mx-auto px-4 pb-8">
      <div class="h-16 flex items-center justify-between">
        <h1 class="m-0 text-xl font-semibold">{{ t('albums.title') }}</h1>
        <NButton type="primary" data-test="new-album" @click="creating = true">
          {{ t('albums.create') }}
        </NButton>
      </div>

      <div v-if="albumsQuery.isPending.value" class="py-24 flex justify-center"><NSpin /></div>
      <NResult
        v-else-if="albumsQuery.isError.value"
        status="error"
        :title="t('albums.loadFailed')"
        class="pt-16"
      >
        <template #footer>
          <NButton @click="albumsQuery.refetch()">{{ t('common.retry') }}</NButton>
        </template>
      </NResult>
      <NEmpty
        v-else-if="albums.length === 0"
        :description="t('albums.empty')"
        class="pt-24"
        data-test="albums-empty"
      >
        <template #extra>
          <p class="m-0 text-sm opacity-60">{{ t('albums.emptyHint') }}</p>
        </template>
      </NEmpty>
      <ul v-else class="grid" data-test="albums">
        <li v-for="album in albums" :key="album.id">
          <RouterLink
            :to="{ name: 'album', params: { id: album.id } }"
            class="card"
            :data-album-id="album.id"
          >
            <span class="cover" :style="coverStyle(album)" />
            <span class="block mt-2 truncate font-medium">{{ album.title }}</span>
            <span class="block text-sm opacity-60">
              {{ t('albums.count', { count: album.asset_count }) }}
            </span>
          </RouterLink>
        </li>
      </ul>
    </div>

    <AlbumFormDialog
      v-model:show="creating"
      :heading="t('albums.createTitle')"
      :busy="busy"
      @submit="create"
    />
  </div>
</template>

<style scoped>
.grid {
  margin: 0;
  padding: 0;
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(170px, 1fr));
  gap: 20px 16px;
  list-style: none;
}

.card {
  display: block;
  color: inherit;
  text-decoration: none;
}

.cover {
  display: block;
  aspect-ratio: 1;
  border-radius: 8px;
  background: rgb(128 128 128 / 15%) center / cover no-repeat;
  transition: filter 0.15s;
}

.card:hover .cover,
.card:focus-visible .cover {
  filter: brightness(0.9);
}

.card:focus-visible {
  outline: none;
}

.card:focus-visible .cover {
  outline: 3px solid #3b82f6;
  outline-offset: 2px;
}
</style>
