// 用官方 thumbhash 包（与前端解码用的是同一个）生成 ThumbHash 的测试向量：编码结果供 tests/test_thumbhash.py
// 检查服务端的 Python 移植逐字节一致；解码结果（decoded）供 App 的 Dart 解码器（mobile/lib/common/thumbhash.dart）比对。
// 由 scripts/gen-thumbhash-vectors.sh 在 Web 检查的镜像中运行，JSON 输出到 stdout。
import { readFileSync } from 'node:fs'
import { deflateSync } from 'node:zlib'

import { rgbaToThumbHash, thumbHashToRGBA } from 'thumbhash'

const version = JSON.parse(readFileSync('node_modules/thumbhash/package.json', 'utf8')).version

// 固定种子的伪随机数（mulberry32），每次生成的图片相同
function random(seed) {
  return () => {
    seed = (seed + 0x6d2b79f5) | 0
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

/** pixel(x, y) 返回 [r, g, b, a]，取值 0~255 */
function image(w, h, pixel) {
  const rgba = new Uint8Array(w * h * 4)
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      rgba.set(pixel(x, y).map((v) => Math.max(0, Math.min(255, Math.round(v)))), (y * w + x) * 4)
    }
  }
  return rgba
}

const gradient = (w, h) => (x, y) => [
  (255 * x) / (w - 1),
  (255 * y) / (h - 1),
  128 + 100 * Math.sin((x + y) / 9),
  255,
]

function noise(w, h, seed, alpha) {
  const next = random(seed)
  return image(w, h, () => [next() * 255, next() * 255, next() * 255, alpha ? next() * 255 : 255])
}

// 模拟照片：天空、地平线、一个亮色物体，加少量噪点
function photo(w, h, seed) {
  const next = random(seed)
  return image(w, h, (x, y) => {
    const sky = y < h * 0.55
    const sun = (x - w * 0.7) ** 2 + (y - h * 0.3) ** 2 < (Math.min(w, h) * 0.12) ** 2
    const base = sun ? [255, 220, 120] : sky ? [90 + y, 150 + y / 2, 235] : [60, 110 - y / 3, 40]
    return [...base.map((v) => v + (next() - 0.5) * 30), 255]
  })
}

// 透明背景上的圆形，边缘半透明。颜色处处相同，所以 L/P/Q 通道是常数（AC 只有浮点噪声）。
// 不用 (230, 60, 90)：它的 q = 170/255，31.5 + 31.5·q 恰好是 52.5，取整结果取决于浮点误差。
const disc = (w, h) => (x, y) => {
  const d = Math.hypot(x - w / 2, y - h / 2) / (Math.min(w, h) / 2)
  return [230, 61, 90, d < 0.8 ? 255 : d < 1 ? 255 * (1 - d) * 5 : 0]
}

const cases = [
  ['1x1 纯色', 1, 1, image(1, 1, () => [200, 30, 40, 255])],
  ['纯色（AC 全为 0）', 8, 8, image(8, 8, () => [128, 128, 128, 255])],
  ['完全透明', 4, 4, image(4, 4, () => [10, 20, 30, 0])],
  ['渐变 横图', 100, 60, image(100, 60, gradient(100, 60))],
  ['渐变 竖图', 60, 100, image(60, 100, gradient(60, 100))],
  ['渐变 方图', 100, 100, image(100, 100, gradient(100, 100))],
  // lx/ly 的计算恰好遇到 .5：JS 的 Math.round 向上取整，Python 的 round 会取偶数
  ['取整 .5 不透明 98x63（7×63/98 = 4.5）', 98, 63, image(98, 63, gradient(98, 63))],
  ['取整 .5 透明 100x50（5×50/100 = 2.5）', 100, 50, image(100, 50, disc(100, 50))],
  ['噪点 不透明', 37, 23, noise(37, 23, 1, false)],
  ['噪点 透明', 23, 37, noise(23, 37, 2, true)],
  ['透明背景上的圆', 64, 64, image(64, 64, disc(64, 64))],
  ['模拟照片 横图', 100, 75, photo(100, 75, 3)],
  ['模拟照片 竖图', 75, 100, photo(75, 100, 4)],
]

const vectors = cases.map(([name, w, h, rgba]) => {
  const hash = rgbaToThumbHash(w, h, rgba)
  const decoded = thumbHashToRGBA(hash)
  return {
    name,
    w,
    h,
    rgba_deflate_b64: deflateSync(rgba, { level: 9 }).toString('base64'),
    thumbhash_b64: Buffer.from(hash).toString('base64'),
    decoded: {
      w: decoded.w,
      h: decoded.h,
      rgba_deflate_b64: deflateSync(decoded.rgba, { level: 9 }).toString('base64'),
    },
  }
})

process.stdout.write(
  JSON.stringify(
    {
      comment: '由 scripts/gen-thumbhash-vectors.sh 生成，不要手改',
      thumbhash_version: version,
      cases: vectors,
    },
    null,
    2,
  ) + '\n',
)
