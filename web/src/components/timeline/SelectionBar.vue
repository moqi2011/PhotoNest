<script setup lang="ts">
/** 多选时盖住顶栏的操作栏：已选数量与批量操作。 */
import { computed } from 'vue'
import { useI18n } from 'vue-i18n'

const props = defineProps<{
  count: number
  /** 选中的照片都已收藏：按钮变为“取消收藏” */
  allFavorite: boolean
  busy: boolean
}>()
const emit = defineEmits<{
  clear: []
  favorite: [favorite: boolean]
  addToAlbum: []
  download: []
  delete: []
}>()

const { t } = useI18n()

/** 图标路径（24×24，描边） */
const ICONS = {
  close: 'M6 6l12 12M18 6L6 18',
  heart: 'M12 20s-7-4.4-7-10a4 4 0 0 1 7-2.6A4 4 0 0 1 19 10c0 5.6-7 10-7 10z',
  album: 'M4 7h16v12H4zM7 4h10M10 11v5M7.5 13.5h5',
  download: 'M12 4v11m-4.5-4.5L12 15l4.5-4.5M5 19h14',
  delete: 'M5 7h14M10 7V4h4v3M7 7l1 13h8l1-13',
} as const

const actions = computed(() => [
  {
    key: 'favorite',
    icon: ICONS.heart,
    filled: props.allFavorite,
    label: props.allFavorite ? t('selection.unfavorite') : t('selection.favorite'),
    run: () => emit('favorite', !props.allFavorite),
  },
  {
    key: 'album',
    icon: ICONS.album,
    label: t('selection.addToAlbum'),
    run: () => emit('addToAlbum'),
  },
  {
    key: 'download',
    icon: ICONS.download,
    label: t('selection.download'),
    run: () => emit('download'),
  },
  { key: 'delete', icon: ICONS.delete, label: t('selection.delete'), run: () => emit('delete') },
])
</script>

<template>
  <Teleport to="body">
    <div class="selection-bar" data-test="selection-bar" role="toolbar">
      <button
        type="button"
        class="bar-button round"
        :title="t('selection.clear')"
        :aria-label="t('selection.clear')"
        data-test="selection-clear"
        @click="emit('clear')"
      >
        <svg class="icon" viewBox="0 0 24 24"><path :d="ICONS.close" /></svg>
      </button>
      <span class="font-medium whitespace-nowrap" data-test="selection-count">
        {{ t('selection.count', { count }) }}
      </span>
      <div class="flex-1" />
      <button
        v-for="action in actions"
        :key="action.key"
        type="button"
        class="bar-button"
        :disabled="busy"
        :title="action.label"
        :aria-label="action.label"
        :data-test="`selection-${action.key}`"
        @click="action.run"
      >
        <svg
          class="icon"
          :class="{ filled: 'filled' in action && action.filled }"
          viewBox="0 0 24 24"
        >
          <path :d="action.icon" />
        </svg>
        <span class="label">{{ action.label }}</span>
      </button>
    </div>
  </Teleport>
</template>

<style scoped>
.selection-bar {
  position: fixed;
  top: 0;
  left: 0;
  right: 0;
  z-index: 50;
  height: 3.5rem;
  padding: 0 0.75rem;
  display: flex;
  align-items: center;
  gap: 0.5rem;
  box-sizing: border-box;
  color: #fff;
  background: #1e3a8a;
  box-shadow: 0 1px 4px rgb(0 0 0 / 30%);
}

.bar-button {
  height: 36px;
  padding: 0 10px;
  display: flex;
  align-items: center;
  border: 0;
  border-radius: 6px;
  color: #fff;
  font: inherit;
  background: none;
  cursor: pointer;
}

.bar-button.round {
  width: 36px;
  padding: 0;
  justify-content: center;
  border-radius: 50%;
}

.bar-button:hover:not(:disabled) {
  background: rgb(255 255 255 / 15%);
}

.bar-button:focus-visible {
  outline: 2px solid #fff;
  outline-offset: -2px;
}

.bar-button:disabled {
  cursor: default;
  opacity: 0.5;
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

.icon.filled {
  fill: currentColor;
}

.label {
  margin-left: 0.375rem;
}

/* 窄屏只显示图标 */
@media (width < 768px) {
  .label {
    display: none;
  }
}
</style>
