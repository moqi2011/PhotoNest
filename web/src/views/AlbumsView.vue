<script setup lang="ts">
// 相册列表在 M1c 后续步骤实现
import { NEmpty } from 'naive-ui'
import { useI18n } from 'vue-i18n'

const { t } = useI18n()
</script>

<template>
  <NEmpty :description="t('albums.empty')" class="pt-24" />
</template>
