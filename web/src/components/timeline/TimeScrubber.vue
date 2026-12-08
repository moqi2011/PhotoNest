<script setup lang="ts">
/**
 * 右侧时间轴：按内容位置标出年份，拖动或点击跳转（文档 04 第 3.4 节）。
 * 位置与内容高度成正比：照片多的年份占的长度也长，与滚动条一致。
 */
import { computed, ref } from 'vue'

import { useElementSize } from '@/composables/useElementSize'
import { formatMonth } from '@/timeline/format'
import { type Month, monthAt } from '@/timeline/model'

const props = defineProps<{
  months: readonly Month[]
  monthStarts: ReadonlyMap<string, number>
  totalHeight: number
  scrollTop: number
  viewportHeight: number
}>()

const emit = defineEmits<{ seek: [offset: number] }>()

const track = ref<HTMLElement | null>(null)
const { height: trackHeight } = useElementSize(track)
const hoverY = ref<number | null>(null)
const dragging = ref(false)

/** 年份标签挨得太近时只保留前一个 */
const MIN_LABEL_GAP = 18

const yearLabels = computed(() => {
  if (props.totalHeight <= 0 || trackHeight.value <= 0) return []
  const labels: { year: string; y: number; offset: number }[] = []
  let lastYear = ''
  for (const month of props.months) {
    const year = month.key.slice(0, 4)
    if (year === lastYear) continue
    lastYear = year
    const offset = props.monthStarts.get(month.key) ?? 0
    const y = (offset / props.totalHeight) * trackHeight.value
    const previous = labels.at(-1)
    if (previous && y - previous.y < MIN_LABEL_GAP) continue
    labels.push({ year, y, offset })
  }
  return labels
})

/** 当前视口在时间轴上的位置 */
const indicatorY = computed(() => {
  if (props.totalHeight <= 0) return 0
  return (props.scrollTop / props.totalHeight) * trackHeight.value
})

function offsetAt(y: number): number {
  const fraction = Math.min(Math.max(y / Math.max(trackHeight.value, 1), 0), 1)
  return fraction * props.totalHeight
}

const hoverLabel = computed(() => {
  if (hoverY.value === null) return ''
  const month = monthAt(props.months, props.monthStarts, offsetAt(hoverY.value))
  return month ? formatMonth(month.key) : ''
})

function localY(event: PointerEvent): number {
  return event.clientY - (track.value?.getBoundingClientRect().top ?? 0)
}

function seek(y: number): void {
  // 让指针位置对应视口顶部，拖到底时正好显示最后一屏
  const max = Math.max(props.totalHeight - props.viewportHeight, 0)
  emit('seek', Math.min(offsetAt(y), max))
}

function onPointerDown(event: PointerEvent): void {
  dragging.value = true
  ;(event.currentTarget as HTMLElement).setPointerCapture(event.pointerId)
  seek(localY(event))
}

function onPointerMove(event: PointerEvent): void {
  hoverY.value = localY(event)
  if (dragging.value) seek(hoverY.value)
}

function onPointerUp(event: PointerEvent): void {
  dragging.value = false
  ;(event.currentTarget as HTMLElement).releasePointerCapture(event.pointerId)
}
</script>

<template>
  <div
    ref="track"
    data-test="scrubber"
    class="scrubber relative h-full w-14 select-none cursor-ns-resize touch-none"
    role="scrollbar"
    aria-orientation="vertical"
    :aria-valuenow="Math.round(scrollTop)"
    :aria-valuemax="Math.round(totalHeight)"
    @pointerdown="onPointerDown"
    @pointermove="onPointerMove"
    @pointerup="onPointerUp"
    @pointerleave="hoverY = dragging ? hoverY : null"
  >
    <span
      v-for="label in yearLabels"
      :key="label.year"
      class="absolute right-2 text-xs opacity-60 -translate-y-1/2"
      :style="{ top: `${label.y}px` }"
    >
      {{ label.year }}
    </span>
    <div
      class="absolute right-0 w-1 h-6 rounded bg-blue-500 -translate-y-1/2"
      :style="{ top: `${indicatorY}px` }"
    />
    <div
      v-if="hoverY !== null && hoverLabel"
      class="absolute right-14 px-2 py-0.5 rounded text-xs whitespace-nowrap text-white bg-gray-800 -translate-y-1/2 pointer-events-none"
      :style="{ top: `${hoverY}px` }"
    >
      {{ hoverLabel }}
    </div>
  </div>
</template>
