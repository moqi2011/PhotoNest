<script setup lang="ts">
import { computed, ref } from 'vue'

import type { AssetListItem } from '@/api/types'
import { formatDuration } from '@/timeline/format'
import { thumbhashDataUrl } from '@/timeline/thumbhash'

const props = defineProps<{ asset: AssetListItem; width: number; height: number }>()
defineEmits<{ open: [] }>()

const loaded = ref(false)
const failed = ref(false)
const placeholder = computed(() => thumbhashDataUrl(props.asset.thumbhash))
const duration = computed(() =>
  props.asset.type === 'video' ? formatDuration(props.asset.duration_ms) : '',
)
</script>

<template>
  <div
    class="tile absolute overflow-hidden bg-gray-200 dark:bg-gray-700"
    :data-asset-id="asset.id"
    role="button"
    tabindex="0"
    :aria-label="asset.local_date"
    :style="{
      width: `${width}px`,
      height: `${height}px`,
      backgroundImage: placeholder ? `url(${placeholder})` : undefined,
    }"
    @click="$emit('open')"
    @keydown.enter="$emit('open')"
  >
    <img
      v-if="asset.urls.thumb && !failed"
      :src="asset.urls.thumb"
      alt=""
      decoding="async"
      draggable="false"
      class="w-full h-full object-cover transition-opacity duration-200"
      :class="loaded ? 'opacity-100' : 'opacity-0'"
      @load="loaded = true"
      @error="failed = true"
    />
    <span v-if="asset.type === 'live_photo'" class="badge top-1.5 left-1.5">LIVE</span>
    <span v-if="duration" class="badge bottom-1.5 right-1.5">{{ duration }}</span>
    <span v-if="asset.is_favorite" class="badge bottom-1.5 left-1.5" aria-label="收藏">♥</span>
  </div>
</template>

<style scoped>
.tile {
  cursor: pointer;
  background-size: cover;
  background-position: center;
}

.tile:focus-visible {
  outline: 3px solid #3b82f6;
  outline-offset: 2px;
  z-index: 1;
}

.badge {
  position: absolute;
  padding: 0 0.35rem;
  border-radius: 0.25rem;
  font-size: 0.7rem;
  line-height: 1.25rem;
  color: #fff;
  background: rgb(0 0 0 / 45%);
  pointer-events: none;
}
</style>
