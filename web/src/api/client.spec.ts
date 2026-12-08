import { afterEach, describe, expect, it, vi } from 'vitest'

import { ApiError, createApiClient, onUnauthorized, readCookie, toApiError, unwrap } from './client'

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function mockFetch(response: () => Response) {
  const fetch = vi.fn<(request: Request) => Promise<Response>>(async () => response())
  vi.stubGlobal('fetch', fetch)
  return fetch
}

afterEach(() => {
  vi.unstubAllGlobals()
  onUnauthorized(null)
  document.cookie = 'csrftoken=; expires=Thu, 01 Jan 1970 00:00:00 GMT'
})

describe('toApiError', () => {
  it('解析后端的统一错误格式', () => {
    const error = toApiError(409, {
      error: { code: 'asset_exists', message: '这张照片已经备份过', details: { asset_id: 'x' } },
    })
    expect(error).toBeInstanceOf(ApiError)
    expect(error).toMatchObject({
      status: 409,
      code: 'asset_exists',
      message: '这张照片已经备份过',
      details: { asset_id: 'x' },
    })
  })

  it('非后端的错误页给出通用提示', () => {
    expect(toApiError(502, '<html>Bad Gateway</html>')).toMatchObject({
      code: 'http_502',
      message: '服务器暂时不可用，请稍后重试',
    })
    expect(toApiError(404, undefined).code).toBe('http_404')
  })
})

describe('readCookie', () => {
  it('按名称读取并解码', () => {
    expect(readCookie('csrftoken', 'a=1; csrftoken=ab%3Dc; b=2')).toBe('ab=c')
    expect(readCookie('missing', 'a=1')).toBeNull()
  })
})

describe('createApiClient', () => {
  it('写操作带 CSRF Token，读操作不带', async () => {
    document.cookie = 'csrftoken=token123'
    const fetch = mockFetch(() => jsonResponse(200, {}))
    const client = createApiClient('http://localhost')

    await client.GET('/api/v1/me')
    await client.POST('/api/v1/auth/logout')

    const [get, post] = fetch.mock.calls.map(([request]) => request)
    expect(get?.headers.get('X-CSRFToken')).toBeNull()
    expect(post?.headers.get('X-CSRFToken')).toBe('token123')
    expect(post?.credentials).toBe('same-origin')
  })

  it('401 时通知登录失效，并以 ApiError 抛出', async () => {
    mockFetch(() =>
      jsonResponse(401, { error: { code: 'not_authenticated', message: '未登录', details: {} } }),
    )
    const handler = vi.fn()
    onUnauthorized(handler)
    const client = createApiClient('http://localhost')

    await expect(unwrap(client.GET('/api/v1/me'))).rejects.toMatchObject({
      status: 401,
      code: 'not_authenticated',
    })
    expect(handler).toHaveBeenCalledOnce()
  })

  it('成功时返回数据', async () => {
    mockFetch(() => jsonResponse(200, { status: 'ok' }))
    const client = createApiClient('http://localhost')
    await expect(unwrap(client.GET('/api/v1/server/ping'))).resolves.toEqual({ status: 'ok' })
  })
})
