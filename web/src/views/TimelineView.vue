<script setup lang="ts">
// 时间线在 M1c 下一步实现：buckets 估算高度 → 按月加载 → 等高行布局 + 虚拟滚动（开发计划第 6 节）
import { NEmpty } from 'naive-ui'
import { useI18n } from 'vue-i18n'

const { t } = useI18n()
</script>

<template>
  <NEmpty :description="t('timeline.empty')" class="mt-24" />
</template>
