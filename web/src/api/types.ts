/** 常用的接口数据类型，免得到处写 components['schemas'][...]。 */
import type { components } from './schema'

type Schemas = components['schemas']

export type Me = Schemas['Me']
export type AssetListItem = Schemas['AssetListItem']
export type AssetDetail = Schemas['AssetDetail']
export type Album = Schemas['Album']
