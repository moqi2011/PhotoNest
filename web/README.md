# PhotoNest Web

Vue 3 + TypeScript + Vite。技术选型见 `docs/02-系统架构与技术选型.md` 第 4 节。

## 开发

```bash
npm install
npm run dev          # http://localhost:5173，/api 代理到 http://127.0.0.1:8000（PHOTONEST_BACKEND 可改）
```

Django 需要在 8000 端口运行（见仓库根目录 README）。

## 检查

和后端一样，检查在测试主机上运行：

```bash
scripts/remote-test.sh web                  # 接口类型、类型检查、lint、格式、单元测试、构建
scripts/remote-test.sh web npm test         # 只跑指定命令
```

## 接口类型

`src/api/schema.d.ts` 由 `docs/api/openapi.yaml` 生成，不要手改。后端接口改动并运行
`scripts/export-openapi.sh` 后，在这里运行 `npm run gen:api`。两者不一致时 `npm run check:api` 失败。

## 目录

```
src/
├── api/          # 接口客户端（openapi-fetch）、生成的类型
├── stores/       # Pinia：登录状态等客户端状态
├── router/       # 路由与登录守卫
├── layouts/      # 页面框架
├── views/        # 页面
├── i18n/         # 界面文字（目前只有中文）
└── query.ts      # TanStack Query：服务端数据的缓存
```
