<script setup lang="ts">
import { NButton, NDropdown, NLayout, NLayoutContent, NLayoutHeader } from 'naive-ui'
import { computed } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'

import { useAuthStore } from '@/stores/auth'

const { t } = useI18n()
const auth = useAuthStore()
const router = useRouter()
const route = useRoute()

const displayName = computed(() => auth.user?.display_name || auth.user?.username || '')
const userMenu = computed(() => [{ label: t('auth.logout'), key: 'logout' }])

// 按路由名判断高亮：RouterLink 的 isActive 对空路径的子路由（时间线）在所有页面都成立，
// 相册详情 /albums/:id 也不是 /albums 的子路由
const nav = [
  { to: { name: 'timeline' }, label: 'nav.timeline', routes: ['timeline'] },
  { to: { name: 'albums' }, label: 'nav.albums', routes: ['albums', 'album'] },
] as const

function isCurrent(routes: readonly string[]): boolean {
  return typeof route.name === 'string' && routes.includes(route.name)
}

async function onUserMenu(key: string): Promise<void> {
  if (key === 'logout') {
    await auth.logout()
    await router.push({ name: 'login' })
  }
}
</script>

<template>
  <NLayout class="h-full">
    <NLayoutHeader bordered class="h-14 px-4 flex items-center gap-6">
      <RouterLink
        :to="{ name: 'timeline' }"
        class="text-lg font-semibold no-underline text-inherit"
      >
        {{ t('app.name') }}
      </RouterLink>
      <nav class="flex gap-1">
        <RouterLink
          v-for="item in nav"
          :key="item.label"
          v-slot="{ navigate }"
          :to="item.to"
          custom
        >
          <NButton
            :type="isCurrent(item.routes) ? 'primary' : 'default'"
            quaternary
            @click="navigate"
          >
            {{ t(item.label) }}
          </NButton>
        </RouterLink>
      </nav>
      <div class="flex-1" />
      <NDropdown :options="userMenu" trigger="click" @select="onUserMenu">
        <NButton quaternary data-test="user-menu">{{ displayName }}</NButton>
      </NDropdown>
    </NLayoutHeader>
    <NLayoutContent class="h-[calc(100%-3.5rem)]" content-style="height: 100%">
      <RouterView />
    </NLayoutContent>
  </NLayout>
</template>
