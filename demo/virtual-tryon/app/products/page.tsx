'use client'

import Image from 'next/image'
import Link from 'next/link'
import { useEffect, useState, type FormEvent } from 'react'
import { Button } from '@/components/ui/button'
import { assetUrl, CATEGORIES, categoryLabel, saveProduct, workspaceRequest, type Product } from '@/lib/workspace'

const fieldClass = 'w-full rounded-lg border border-neutral-300 bg-white px-3 py-2 text-sm'
const maxSelected = 8

export default function ProductsPage() {
  const [products, setProducts] = useState<Product[]>([])
  const [selected, setSelected] = useState<string[]>([])
  const [filter, setFilter] = useState('')
  const [search, setSearch] = useState('')
  const [showArchived, setShowArchived] = useState(false)
  const [editor, setEditor] = useState<Product | 'new' | null>(null)
  const [loading, setLoading] = useState(true)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [status, setStatus] = useState('')

  useEffect(() => {
    const controller = new AbortController()
    workspaceRequest<Product[]>('/products?include_archived=true', { signal: controller.signal })
      .then(setProducts)
      .catch(error => { if (!controller.signal.aborted) setError(error.message) })
      .finally(() => { if (!controller.signal.aborted) setLoading(false) })
    return () => controller.abort()
  }, [])

  const visible = products.filter(product =>
    product.archived === showArchived &&
    (!filter || filter === product.category) &&
    product.name.toLowerCase().includes(search.trim().toLowerCase())
  )

  function remember(product: Product) {
    setProducts(current => [product, ...current.filter(item => item.id !== product.id)])
  }

  function openEditor(product: Product | 'new') {
    setError('')
    setStatus('')
    setEditor(product)
  }

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const form = new FormData(event.currentTarget)
    const image = form.get('image')
    setBusy(true)
    setError('')
    setStatus('')
    try {
      const product = await saveProduct(
        String(form.get('name') ?? ''),
        String(form.get('category') ?? ''),
        image instanceof File && image.size > 0 ? image : undefined,
        editor && editor !== 'new' ? editor : undefined,
      )
      remember(product)
      setStatus(`已保存 ${product.name}`)
      setEditor(null)
    } catch (error) {
      setError(error instanceof Error ? error.message : '保存失败')
    } finally {
      setBusy(false)
    }
  }

  async function toggleArchive(product: Product) {
    setBusy(true)
    setError('')
    setStatus('')
    try {
      const saved = await saveProduct(product.name, product.category, undefined, { ...product, archived: !product.archived })
      remember(saved)
      setSelected(current => current.filter(id => id !== product.id))
      if (editor && editor !== 'new' && editor.id === product.id) setEditor(null)
      setStatus(saved.archived ? `已归档 ${product.name}` : `已恢复 ${product.name}`)
    } catch (error) {
      setError(error instanceof Error ? error.message : '修改归档状态失败')
    } finally {
      setBusy(false)
    }
  }

  return (
    <main className="mx-auto max-w-7xl px-4 py-7 sm:px-6 lg:py-10">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h1 className="text-2xl font-bold tracking-tight text-neutral-900">商品库</h1>
        <Button variant="primary" disabled={busy || loading} onClick={() => openEditor('new')}>新增商品</Button>
      </div>
      {error && <p role="alert" className="mt-4 rounded-lg bg-red-50 p-3 text-sm text-red-800">{error}</p>}
      {status && <p role="status" className="mt-4 text-sm text-neutral-700">{status}</p>}

      {editor && (
        <form key={editor === 'new' ? 'new' : editor.id} onSubmit={submit} className="mt-5 rounded-xl border border-neutral-200 bg-white p-4 sm:p-5">
          <h2 className="mb-3 text-base font-semibold">{editor === 'new' ? '新增商品' : '编辑商品'}</h2>
          <div className="grid items-start gap-3 sm:grid-cols-3">
            <label className="grid gap-1 text-sm font-medium">商品名称
              <input name="name" className={fieldClass} required maxLength={120} defaultValue={editor === 'new' ? '' : editor.name} />
            </label>
            <label className="grid gap-1 text-sm font-medium">分类
              <select aria-label="分类" name="category" className={fieldClass} defaultValue={editor === 'new' ? 'other' : editor.category}>
                {CATEGORIES.map(([key, label]) => <option value={key} key={key}>{label}</option>)}
              </select>
            </label>
            <label className="grid gap-1 text-sm font-medium">{editor === 'new' ? '商品图片' : '替换图片'}
              <input type="file" name="image" className={fieldClass} accept=".jpg,.jpeg,.png,.webp,.heic,.heif" required={editor === 'new'} />
              <span className="text-xs font-normal text-neutral-500">支持 iPhone HEIC/HEIF，自动转换为 JPG；每张不超过 12 MB</span>
            </label>
          </div>
          <div className="mt-4 flex gap-2">
            <Button type="submit" variant="primary" disabled={busy}>{busy ? '正在保存…' : '保存商品'}</Button>
            <Button type="button" variant="outline" disabled={busy} onClick={() => setEditor(null)}>取消</Button>
          </div>
        </form>
      )}

      <div className="my-5 flex flex-wrap items-end justify-between gap-3">
        <div className="flex flex-wrap gap-2">
          <input aria-label="搜索商品" className="rounded-lg border border-neutral-300 bg-white px-3 py-2 text-sm" placeholder="搜索商品名称" value={search} onChange={event => setSearch(event.target.value)} />
          <select aria-label="按分类筛选" className="rounded-lg border border-neutral-300 bg-white px-3 py-2 text-sm" value={filter} onChange={event => setFilter(event.target.value)}>
            <option value="">全部分类</option>
            {CATEGORIES.map(([key, label]) => <option value={key} key={key}>{label}</option>)}
          </select>
          <Button type="button" variant="outline" aria-pressed={showArchived} onClick={() => setShowArchived(value => !value)}>
            {showArchived ? '返回在用商品' : '查看归档'}
          </Button>
        </div>
        {selected.length > 0 && (
          <div className="flex items-center gap-3">
            <button type="button" className="text-sm text-neutral-600 underline" onClick={() => setSelected([])}>清空</button>
            <Link href={`/?products=${selected.join(',')}`} className="rounded-lg bg-emerald-600 px-4 py-2 text-sm font-semibold text-white hover:bg-emerald-700">
              带入试穿（{selected.length}/{maxSelected}）
            </Link>
          </div>
        )}
      </div>

      {loading ? <p role="status" className="text-sm text-neutral-600">正在加载商品…</p> : visible.length === 0 ? (
        <p className="rounded-xl border border-dashed border-neutral-300 p-8 text-center text-sm text-neutral-600">
          {showArchived ? '没有匹配的归档商品' : search || filter ? '没有匹配的商品' : '还没有商品。上传一张商品图开始。'}
        </p>
      ) : (
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-5">
          {visible.map(product => {
            const checked = selected.includes(product.id)
            return (
              <article key={product.id} className={`min-w-0 overflow-hidden rounded-xl border bg-white ${checked ? 'border-emerald-600 ring-1 ring-emerald-600' : 'border-neutral-200'}`}>
                <label className="relative block">
                  <Image unoptimized width={480} height={480} src={assetUrl(product.image)} alt={product.name} loading="lazy" className="aspect-square w-full bg-neutral-100 object-contain" />
                  {!product.archived && (
                    <input aria-label={`选择 ${product.name}`} type="checkbox" checked={checked} disabled={!checked && selected.length >= maxSelected}
                      onChange={event => {
                        const selectedNow = event.currentTarget.checked
                        setSelected(current => selectedNow ? [...current, product.id] : current.filter(id => id !== product.id))
                      }}
                      className="absolute right-2 top-2 h-5 w-5 accent-emerald-600" />
                  )}
                </label>
                <div className="space-y-1 p-3">
                  <h2 title={product.name} className="truncate text-sm font-semibold">{product.name}</h2>
                  <p className="text-xs text-neutral-500">{categoryLabel(product.category)}</p>
                  <div className="flex flex-wrap gap-x-3 gap-y-1 pt-2 text-xs">
                    <button type="button" className="font-medium text-emerald-700 hover:underline" disabled={busy} onClick={() => openEditor(product)}>编辑</button>
                    <button type="button" className="text-neutral-600 hover:underline" disabled={busy} onClick={() => void toggleArchive(product)}>
                      {product.archived ? '恢复' : '归档'}
                    </button>
                  </div>
                </div>
              </article>
            )
          })}
        </div>
      )}
    </main>
  )
}
