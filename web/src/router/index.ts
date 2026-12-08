import { createRouter, createWebHistory, type Router } from 'vue-router'

import { onUnauthorized } from '@/api/client'
import AppLayout from '@/layouts/AppLayout.vue'
import { useAuthStore } from '@/stores/auth'

declare module 'vue-router' {
  interface RouteMeta {
    /** 不需要登录即可访问 */
    public?: boolean
  }
}

export const routes = [
  {
    path: '/login',
    name: 'login',
    component: () => import('@/views/LoginView.vue'),
    meta: { public: true },
  },
  {
    path: '/',
    component: AppLayout,
    children: [
      { path: '', name: 'timeline', component: () => import('@/views/TimelineView.vue') },
      { path: 'albums', name: 'albums', component: () => import('@/views/AlbumsView.vue') },
      {
        path: 'albums/:id',
        name: 'album',
        component: () => import('@/views/AlbumView.vue'),
        props: true,
      },
    ],
  },
  {
    // 检查登录状态失败（服务器不可用、限流等）时显示，重试后回到原地址
    path: '/unavailable',
    name: 'unavailable',
    component: () => import('@/views/UnavailableView.vue'),
    meta: { public: true },
  },
  {
    path: '/:pathMatch(.*)*',
    name: 'not-found',
    component: () => import('@/views/NotFoundView.vue'),
    meta: { public: true },
  },
]

/** 只允许站内路径作为登录后的跳转目标，防止开放重定向。 */
export function safeNext(next: unknown): string {
  return typeof next === 'string' && next.startsWith('/') && !next.startsWith('//') ? next : '/'
}

export function installGuards(router: Router): void {
  router.beforeEach(async (to) => {
    if (to.name === 'unavailable') return
    const auth = useAuthStore()
    try {
      await auth.ensureSession()
    } catch {
      // 不能让导航卡住而白屏
      return { name: 'unavailable', query: { next: to.fullPath } }
    }
    if (to.name === 'login' && auth.user) return safeNext(to.query.next)
    if (!to.meta.public && !auth.user) {
      return { name: 'login', query: to.fullPath === '/' ? {} : { next: to.fullPath } }
    }
  })

  // 会话过期（例如在别处退出登录）后，任何请求返回 401 都回到登录页
  onUnauthorized(() => {
    const auth = useAuthStore()
    if (!auth.user) return
    auth.clear()
    const current = router.currentRoute.value
    if (!current.meta.public) {
      void router.push({ name: 'login', query: { next: current.fullPath, expired: '1' } })
    }
  })
}

export function createAppRouter(): Router {
  const router = createRouter({ history: createWebHistory(), routes })
  installGuards(router)
  return router
}
