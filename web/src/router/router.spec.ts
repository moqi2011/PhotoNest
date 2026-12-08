import { createPinia, setActivePinia } from 'pinia'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { createMemoryHistory, createRouter } from 'vue-router'

import { useAuthStore } from '@/stores/auth'

import { installGuards, routes, safeNext } from '.'

const ME = { id: 'u1', username: 'mama', display_name: '妈妈' }

function stubBackend(loggedIn: boolean) {
  vi.stubGlobal(
    'fetch',
    vi.fn(async (request: Request) => {
      const path = new URL(request.url).pathname
      if (path === '/api/v1/auth/csrf') return new Response(null, { status: 204 })
      if (path === '/api/v1/me' && loggedIn) return Response.json(ME)
      return Response.json(
        { error: { code: 'not_authenticated', message: '未登录', details: {} } },
        { status: 401 },
      )
    }),
  )
}

async function navigate(path: string) {
  const router = createRouter({ history: createMemoryHistory(), routes })
  installGuards(router)
  await router.push(path)
  return router.currentRoute.value
}

describe('路由守卫', () => {
  beforeEach(() => {
    setActivePinia(createPinia())
    vi.unstubAllGlobals()
  })

  it('未登录时跳转登录页并记住原地址', async () => {
    stubBackend(false)
    const route = await navigate('/albums')
    expect(route.name).toBe('login')
    expect(route.query.next).toBe('/albums')
  })

  it('已登录时直接进入，访问登录页会被送回', async () => {
    stubBackend(true)
    expect((await navigate('/albums')).name).toBe('albums')
    expect(useAuthStore().user?.username).toBe('mama')
    expect((await navigate('/login?next=/albums')).name).toBe('albums')
  })

  it('页面不存在时不要求登录', async () => {
    stubBackend(false)
    expect((await navigate('/no/such/page')).name).toBe('not-found')
  })
})

describe('safeNext', () => {
  it.each([
    ['/albums', '/albums'],
    ['/albums?x=1', '/albums?x=1'],
    ['//evil.example.com', '/'],
    ['https://evil.example.com', '/'],
    [undefined, '/'],
    [['/a', '/b'], '/'],
  ])('%s → %s', (input, expected) => {
    expect(safeNext(input)).toBe(expected)
  })
})
