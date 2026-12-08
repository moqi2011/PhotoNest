/** 线条图标的路径（24×24，描边绘制）。 */
export const ICONS = {
  close: 'M6 6l12 12M18 6L6 18',
  back: 'M15 5l-7 7 7 7',
  heart: 'M12 20s-7-4.4-7-10a4 4 0 0 1 7-2.6A4 4 0 0 1 19 10c0 5.6-7 10-7 10z',
  album: 'M4 7h16v12H4zM7 4h10M10 11v5M7.5 13.5h5',
  download: 'M12 4v11m-4.5-4.5L12 15l4.5-4.5M5 19h14',
  delete: 'M5 7h14M10 7V4h4v3M7 7l1 13h8l1-13',
  /** 从相册移除 */
  remove: 'M4 7h16v12H4zM9 13h6',
  /** 设为封面 */
  cover: 'M4 5h16v14H4zM4 15l5-5 4 4 2-2 5 5',
  more: 'M12 6h.01M12 12h.01M12 18h.01',
} as const

export type IconName = keyof typeof ICONS
