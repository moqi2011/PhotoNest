/**
 * 等高行布局（justified layout）：每行照片高度相同、宽度按比例，行宽恰好铺满容器。
 *
 * 逐张往当前行里放，直到铺满时的行高降到目标行高以下；这时比较放进最后一张与否，
 * 取行高更接近目标的一种，把这一行等比缩放到正好铺满。最后一行照片不够时不放大、左对齐。
 */

export interface LayoutOptions {
  /** 容器宽度（像素） */
  width: number
  /** 目标行高 */
  rowHeight: number
  /** 照片之间的间距 */
  gap: number
  /** 行高最多放大到目标行高的倍数，避免一行只有一张很窄的照片时被放得过大 */
  maxStretch?: number
}

export interface Tile<T> {
  item: T
  x: number
  width: number
}

export interface Row<T> {
  height: number
  tiles: Tile<T>[]
}

/** 宽高比，缺失或异常（照片还没处理完）时按正方形 */
export function aspectRatio(width: number | null | undefined, height: number | null | undefined) {
  if (!width || !height || width <= 0 || height <= 0) return 1
  // 限制极端比例（超长全景、截长图），一张照片不至于占满一行或细成一条线
  return Math.min(Math.max(width / height, 0.25), 4)
}

export function justify<T>(
  items: readonly T[],
  aspect: (item: T) => number,
  { width, rowHeight, gap, maxStretch = 1.5 }: LayoutOptions,
): Row<T>[] {
  const rows: Row<T>[] = []
  if (width <= 0) return rows

  type Pending = { item: T; aspect: number }
  // 照片按宽高比排成一行、恰好铺满容器宽度时的行高
  const fitHeight = (row: readonly Pending[]) =>
    (width - gap * (row.length - 1)) / row.reduce((sum, p) => sum + p.aspect, 0)

  /** 输出一行。fill 时行尾对齐容器右边，否则按 height 排列、左对齐。 */
  const emit = (row: readonly Pending[], height: number, fill: boolean) => {
    let x = 0
    const tiles = row.map(({ item, aspect: a }, index) => {
      // 铺满的行最后一张取剩余宽度，消除逐张取整的误差
      const last = index === row.length - 1
      const tileWidth = fill && last ? width - x : Math.round(a * height)
      const tile = { item, x, width: Math.max(tileWidth, 1) }
      x += tile.width + gap
      return tile
    })
    rows.push({ height: Math.round(height), tiles })
  }

  /** 让一行铺满；放大太多时（比如只有一张竖图）不铺满，保持最大行高。 */
  const emitFitted = (row: readonly Pending[]) => {
    const height = fitHeight(row)
    const limit = rowHeight * maxStretch
    if (height <= limit) emit(row, height, true)
    else emit(row, limit, false)
  }

  let pending: Pending[] = []
  for (const item of items) {
    const next = { item, aspect: aspect(item) }
    const withNext = [...pending, next]
    if (fitHeight(withNext) > rowHeight) {
      // 还没放满
      pending = withNext
      continue
    }
    // 放进这一张就会低于目标行高：比较放与不放，哪种行高更接近目标
    const without = pending.length > 0 ? Math.abs(fitHeight(pending) - rowHeight) : Infinity
    if (without < Math.abs(fitHeight(withNext) - rowHeight)) {
      emitFitted(pending)
      pending = [next]
    } else {
      emitFitted(withNext)
      pending = []
    }
  }
  // 剩下的照片不够铺满一行（否则上面已经输出）：不放大，按目标行高左对齐
  if (pending.length > 0) emit(pending, rowHeight, false)
  return rows
}

/** 按容器宽度选目标行高：手机上小一些，一行能放下 3~4 张 */
export function targetRowHeight(containerWidth: number): number {
  if (containerWidth < 480) return 110
  if (containerWidth < 900) return 160
  return 220
}
