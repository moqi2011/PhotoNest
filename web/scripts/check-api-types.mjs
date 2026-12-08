// 确认 src/api/schema.d.ts 与 docs/api/openapi.yaml 一致。
// 后端接口改动并重新导出 OpenAPI 后，运行 npm run gen:api 更新类型。
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const out = join(mkdtempSync(join(tmpdir(), 'photonest-api-')), 'schema.d.ts')
execFileSync(
  'npx',
  ['openapi-typescript', '../docs/api/openapi.yaml', '-o', out, '--silent'],
  { stdio: 'inherit' },
)
if (readFileSync(out, 'utf8') !== readFileSync('src/api/schema.d.ts', 'utf8')) {
  console.error('src/api/schema.d.ts 与 docs/api/openapi.yaml 不一致，请运行 npm run gen:api')
  process.exit(1)
}
console.log('API 类型与 OpenAPI 文档一致')
