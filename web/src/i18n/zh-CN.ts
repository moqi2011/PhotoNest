// 界面文字。目前只有中文（文档 02 第 4 节），新文字统一加在这里。
export default {
  app: { name: 'PhotoNest' },
  nav: { timeline: '照片', albums: '相册' },
  auth: {
    title: '登录 PhotoNest',
    username: '用户名',
    password: '密码',
    login: '登录',
    logout: '退出登录',
    required: '请输入用户名和密码',
    expired: '登录已失效，请重新登录',
  },
  common: { retry: '重试' },
  timeline: {
    empty: '还没有照片。用 iPhone 上的 PhotoNest 备份后，照片会出现在这里。',
    loadFailed: '照片加载失败',
    monthFailed: '这个月的照片加载失败，点击重试',
  },
  albums: { empty: '还没有相册' },
  notFound: { title: '页面不存在', back: '返回照片' },
  unavailable: { title: '暂时无法连接 PhotoNest', description: '请稍后重试' },
  errors: { network: '网络连接失败，请检查网络后重试' },
}
