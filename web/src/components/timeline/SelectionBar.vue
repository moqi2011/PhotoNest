<script setup lang="ts">
/** 多选时盖住顶栏的操作栏：已选数量与批量操作（由页面给出）。 */
import { useI18n } from 'vue-i18n'

import { ICONS, type IconName } from '@/components/icons'

export interface SelectionAction {
  key: string
  label: string
  icon: IconName
  /** 实心图标（例如都已收藏时的心形） */
  filled?: boolean
}

defineProps<{ count: number; busy: boolean; actions: readonly SelectionAction[] }>()
const emit = defineEmits<{ clear: []; action: [key: string] }>()

const { t } = useI18n()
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
        @click="emit('action', action.key)"
      >
        <svg class="icon" :class="{ filled: action.filled }" viewBox="0 0 24 24">
          <path :d="ICONS[action.icon]" />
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
