import { prepareImage } from './image-upload'

export const API_URL = process.env.NEXT_PUBLIC_API_URL ?? ''
const WORKSPACE = '/api/v1/workspace'

export const CATEGORIES = [
  ['top', '上衣'],
  ['bottom', '裤子／半裙'],
  ['shoes', '鞋子'],
  ['dress', '连衣裙'],
  ['accessory', '配饰'],
  ['other', '其他'],
] as const

export type Asset = { url: string; filename: string }
export type Product = { id: string; name: string; category: string; image: Asset; archived: boolean }
export type HistoryItem = {
  id: string
  created_at: string
  provider: string
  garment_count: number
  result: Asset
}
export type HistoryDetail = HistoryItem & { model: Asset | null; garments: Asset[] }

export function assetUrl(asset: Asset) {
  return `${API_URL}${asset.url}`
}

export const categoryLabel = (category: string) => CATEGORIES.find(([key]) => key === category)?.[1] ?? category
export const dateLabel = (date: string) => new Date(date).toLocaleString('zh-CN', {
  dateStyle: 'medium',
  timeStyle: 'short',
})
export const providerLabel = (provider: string) => provider === 'media-mcp' ? '万相 · 媒体 MCP' : provider

export async function workspaceRequest<T>(path: string, init?: RequestInit): Promise<T> {
  const response = await fetch(`${API_URL}${WORKSPACE}${path}`, init)
  if (!response.ok) {
    const body = await response.json().catch(() => null)
    throw new Error(typeof body?.detail === 'string' ? body.detail : '请求失败，请稍后重试')
  }
  return response.json()
}

export async function assetFile(asset: Asset, signal: AbortSignal) {
  const response = await fetch(assetUrl(asset), { signal })
  if (!response.ok) throw new Error('素材图片无法读取')
  const blob = await response.blob()
  return new File([blob], asset.filename, { type: blob.type })
}

export async function saveProduct(name: string, category: string, image?: File, existing?: Product) {
  const body = new FormData()
  body.set('name', name)
  body.set('category', category)
  if (image) body.set('image', await prepareImage(image, 12 * 1024 * 1024))
  if (existing) body.set('archived', String(existing.archived))
  return workspaceRequest<Product>(existing ? `/products/${existing.id}` : '/products', {
    method: existing ? 'PATCH' : 'POST',
    body,
  })
}
