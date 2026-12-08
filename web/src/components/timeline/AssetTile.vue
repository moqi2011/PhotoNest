<script setup lang="ts">
import { computed, onBeforeUnmount, ref } from 'vue'

import type { AssetListItem } from '@/api/types'
import { formatDuration } from '@/timeline/format'
import { thumbhashDataUrl } from '@/timeline/thumbhash'

const props = defineProps<{
  asset: AssetListItem
  width: number
  height: number
  /** 已选中 */
  selected?: boolean
  /** 正在多选：点击切换选择，而不是打开大图 */
  selecting?: boolean
}>()
const emit = defineEmits<{
  open: []
  /** range：按住 Shift，选中从上次点选的照片到这一张 */
  select: [range: boolean]
}>()

/** 触屏上长按进入多选 */
const LONG_PRESS_MS = 500
const MOVE_TOLERANCE = 10
let pressTimer: ReturnType<typeof setTimeout> | undefined
let pressStart: { x: number; y: number } | null = null
/** 长按后松手会触发一次 click，不要把刚选中的又取消 */
let suppressClick = false

function onPointerDown(event: PointerEvent): void {
  if (event.pointerType !== 'touch') return
  pressStart = { x: event.clientX, y: event.clientY }
  clearTimeout(pressTimer)
  pressTimer = setTimeout(() => {
    pressStart = null
    suppressClick = true
    emit('select', false)
  }, LONG_PRESS_MS)
}

function onPointerMove(event: PointerEvent): void {
  if (!pressStart) return
  const dx = event.clientX - pressStart.x
  const dy = event.clientY - pressStart.y
  if (Math.hypot(dx, dy) > MOVE_TOLERANCE) cancelPress()
}

function cancelPress(): void {
  clearTimeout(pressTimer)
  pressStart = null
}

onBeforeUnmount(cancelPress)

function onClick(event: MouseEvent): void {
  if (suppressClick) {
    suppressClick = false
    return
  }
  if (props.selecting || event.shiftKey) emit('select', event.shiftKey)
  else emit('open')
}

function onKeydown(event: KeyboardEvent): void {
  if (event.key === 'Enter' && !props.selecting) {
    emit('open')
  } else if (event.key === ' ' || event.key === 'Enter') {
    event.preventDefault()
    emit('select', event.shiftKey)
  }
}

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
    :class="{ selected, selecting }"
    :data-asset-id="asset.id"
    :data-selected="selected ? '' : undefined"
    role="button"
    tabindex="0"
    :aria-label="asset.local_date"
    :aria-pressed="selecting ? Boolean(selected) : undefined"
    :style="{
      width: `${width}px`,
      height: `${height}px`,
      backgroundImage: placeholder ? `url(${placeholder})` : undefined,
    }"
    @click="onClick"
    @keydown="onKeydown"
    @pointerdown="onPointerDown"
    @pointermove="onPointerMove"
    @pointerup="cancelPress"
    @pointercancel="cancelPress"
    @contextmenu="selecting && $event.preventDefault()"
  >
    <img
      v-if="asset.urls.thumb && !failed"
      :src="asset.urls.thumb"
      alt=""
      decoding="async"
      draggable="false"
      class="thumb w-full h-full object-cover"
      :class="loaded ? 'opacity-100' : 'opacity-0'"
      @load="loaded = true"
      @error="failed = true"
    />
    <span v-if="asset.type === 'live_photo'" class="badge top-1.5 left-1.5">LIVE</span>
    <span v-if="duration" class="badge bottom-1.5 right-1.5">{{ duration }}</span>
    <span v-if="asset.is_favorite" class="badge bottom-1.5 left-1.5" aria-label="收藏">♥</span>
    <span
      class="check"
      data-test="tile-check"
      aria-hidden="true"
      @click.stop="emit('select', $event.shiftKey)"
    >
      <svg viewBox="0 0 24 24" width="14" height="14">
        <path d="M5 12.5l4.5 4.5L19 7.5" fill="none" stroke="currentColor" stroke-width="3" />
      </svg>
    </span>
  </div>
</template>

<style scoped>
.tile {
  cursor: pointer;
  background-size: cover;
  background-position: center;
  /* 长按选择时不弹出系统的图片菜单 */
  -webkit-touch-callout: none;
  user-select: none;
}

.thumb {
  transition:
    opacity 0.2s,
    transform 0.15s;
}

/* 选中：照片缩小，露出一圈高亮底色 */
.tile.selected {
  background: rgb(59 130 246 / 25%) !important;
}

.tile.selected .thumb {
  transform: scale(0.86);
  border-radius: 4px;
}

.check {
  position: absolute;
  top: 6px;
  right: 6px;
  width: 22px;
  height: 22px;
  display: flex;
  align-items: center;
  justify-content: center;
  border: 2px solid #fff;
  border-radius: 50%;
  color: transparent;
  background: rgb(0 0 0 / 25%);
  box-shadow: 0 0 2px rgb(0 0 0 / 50%);
  opacity: 0;
  transition: opacity 0.15s;
}

.tile:hover .check,
.tile:focus-visible .check,
.tile.selecting .check {
  opacity: 1;
}

.check:hover {
  background: rgb(0 0 0 / 45%);
}

.tile.selected .check {
  color: #fff;
  border-color: #3b82f6;
  background: #3b82f6;
}

/* 触屏没有悬停：只在多选时显示 */
@media (hover: none) {
  .tile:hover:not(.selecting) .check {
    opacity: 0;
  }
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
