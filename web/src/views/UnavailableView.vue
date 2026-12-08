<script setup lang="ts">
import { NButton, NResult } from 'naive-ui'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'

import { safeNext } from '@/router'

const { t } = useI18n()
const route = useRoute()
const router = useRouter()

function retry(): void {
  void router.replace(safeNext(route.query.next))
}
</script>

<template>
  <NResult
    status="warning"
    :title="t('unavailable.title')"
    :description="t('unavailable.description')"
    class="pt-24"
  >
    <template #footer>
      <NButton type="primary" data-test="retry" @click="retry">{{ t('common.retry') }}</NButton>
    </template>
  </NResult>
</template>
