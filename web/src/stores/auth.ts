import { defineStore } from 'pinia'
import { ref } from 'vue'

import { api, ApiError, unwrap } from '@/api/client'
import type { Me } from '@/api/types'

export const useAuthStore = defineStore('auth', () => {
  const user = ref<Me | null>(null)
  // 是否已向后端确认过登录状态（页面加载后只确认一次）
  const checked = ref(false)

  /** 取得 CSRF Cookie，并确认当前是否已登录。 */
  async function ensureSession(): Promise<void> {
    if (checked.value) return
    await unwrap(api.GET('/api/v1/auth/csrf'))
    try {
      user.value = await unwrap(api.GET('/api/v1/me'))
    } catch (error) {
      if (!(error instanceof ApiError && error.status === 401)) throw error
      user.value = null
    }
    checked.value = true
  }

  async function login(username: string, password: string): Promise<void> {
    user.value = await unwrap(api.POST('/api/v1/auth/login', { body: { username, password } }))
    checked.value = true
  }

  async function logout(): Promise<void> {
    try {
      await unwrap(api.POST('/api/v1/auth/logout'))
    } finally {
      clear()
    }
  }

  /** 会话失效（任何请求返回 401）时调用。 */
  function clear(): void {
    user.value = null
    checked.value = true
  }

  return { user, checked, ensureSession, login, logout, clear }
})
