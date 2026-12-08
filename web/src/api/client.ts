/**
 * 调用后端 /api/v1 的客户端。类型来自 docs/api/openapi.yaml（npm run gen:api）。
 *
 * - Web 用 Session Cookie 认证；写操作带 X-CSRFToken（文档 04 第 3.1 节）。
 * - 错误统一抛出 ApiError，字段对应后端的 {"error": {code, message, details}}。
 * - 任何请求返回 401 时调用 onUnauthorized（由路由设置为跳转登录页）。
 */
import createClient, { type Middleware } from 'openapi-fetch'

import type { paths } from './schema'

export const CSRF_COOKIE = 'csrftoken'
const SAFE_METHODS = new Set(['GET', 'HEAD', 'OPTIONS', 'TRACE'])

export class ApiError extends Error {
  readonly status: number
  readonly code: string
  readonly details: unknown

  constructor(status: number, code: string, message: string, details: unknown = {}) {
    super(message)
    this.name = 'ApiError'
    this.status = status
    this.code = code
    this.details = details
  }
}

interface ErrorBody {
  error?: { code?: unknown; message?: unknown; details?: unknown }
}

/** 把任意错误响应转换为 ApiError。后端以外的错误（如 Nginx 的 502 页面）给出通用信息。 */
export function toApiError(status: number, body: unknown): ApiError {
  const error = (body as ErrorBody | null)?.error
  if (error && typeof error.code === 'string' && typeof error.message === 'string') {
    return new ApiError(status, error.code, error.message, error.details ?? {})
  }
  const message = status >= 500 ? '服务器暂时不可用，请稍后重试' : `请求失败（${status}）`
  return new ApiError(status, `http_${status}`, message)
}

export function readCookie(name: string, cookies: string = document.cookie): string | null {
  for (const part of cookies.split(';')) {
    const [key, ...rest] = part.trim().split('=')
    if (key === name) return decodeURIComponent(rest.join('='))
  }
  return null
}

let unauthorizedHandler: (() => void) | null = null

export function onUnauthorized(handler: (() => void) | null): void {
  unauthorizedHandler = handler
}

const csrfMiddleware: Middleware = {
  onRequest({ request }) {
    if (!SAFE_METHODS.has(request.method)) {
      const token = readCookie(CSRF_COOKIE)
      if (token) request.headers.set('X-CSRFToken', token)
    }
    return request
  },
  onResponse({ response }) {
    if (response.status === 401) unauthorizedHandler?.()
    return response
  },
}

// 接口与页面同源（Nginx 或 Vite 开发代理）。用绝对地址，Node 中的 Request 不接受相对路径
export function createApiClient(baseUrl = globalThis.location?.origin ?? '') {
  const client = createClient<paths>({
    baseUrl,
    credentials: 'same-origin',
    // 每次请求时再取 globalThis.fetch，测试中可以替换
    fetch: (request) => globalThis.fetch(request),
  })
  client.use(csrfMiddleware)
  return client
}

export const api = createApiClient()

/** openapi-fetch 的结果：成功时返回 data，失败时抛出 ApiError。 */
export async function unwrap<T>(
  promise: Promise<{ data?: T; error?: unknown; response: Response }>,
): Promise<T> {
  const { data, error, response } = await promise
  if (!response.ok) throw toApiError(response.status, error)
  return data as T
}
