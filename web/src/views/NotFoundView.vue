<script setup lang="ts">
import { NButton, NResult } from 'naive-ui'
import { useI18n } from 'vue-i18n'

const { t } = useI18n()
</script>

<template>
  <NResult status="404" :title="t('notFound.title')" class="mt-24">
    <template #footer>
      <RouterLink :to="{ name: 'timeline' }">
        <NButton>{{ t('notFound.back') }}</NButton>
      </RouterLink>
    </template>
  </NResult>
</template>
