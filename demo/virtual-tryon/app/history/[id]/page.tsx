'use client'

import Image from 'next/image'
import Link from 'next/link'
import { useParams } from 'next/navigation'
import { useEffect, useState } from 'react'
import { assetUrl, dateLabel, providerLabel, workspaceRequest, type Asset, type HistoryDetail } from '@/lib/workspace'

function SourceImage({ asset, label }: { asset: Asset; label: string }) {
  return (
    <figure className="min-w-0 overflow-hidden rounded-xl border border-neutral-200 bg-white">
      <Image unoptimized width={400} height={400} src={assetUrl(asset)} alt={label} className="aspect-square w-full bg-neutral-100 object-contain" />
      <figcaption className="space-y-0.5 p-3">
        <p className="text-sm font-semibold">{label}</p>
        <p className="truncate text-xs text-neutral-500" title={asset.filename}>{asset.filename}</p>
      </figcaption>
    </figure>
  )
}

export default function HistoryDetailPage() {
  const { id } = useParams<{ id: string }>()
  const [record, setRecord] = useState<HistoryDetail | null>(null)
  const [error, setError] = useState('')

  useEffect(() => {
    const controller = new AbortController()
    workspaceRequest<HistoryDetail>(`/history/${encodeURIComponent(id)}`, { signal: controller.signal })
      .then(setRecord)
      .catch(error => { if (!controller.signal.aborted) setError(error.message) })
    return () => controller.abort()
  }, [id])

  const detail = record?.id === id ? record : null
  return (
    <main className="mx-auto max-w-7xl space-y-5 px-4 py-7 sm:px-6 lg:py-10">
      <Link className="text-sm font-medium text-neutral-600 hover:text-emerald-700" href="/history">← 返回历史</Link>
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <h1 className="text-2xl font-bold tracking-tight text-neutral-900">试穿详情</h1>
          {detail && <p className="mt-1 text-sm text-neutral-600">{dateLabel(detail.created_at)} · {providerLabel(detail.provider)}</p>}
        </div>
        {detail?.model && (
          <Link href={`/?history=${detail.id}`} className="rounded-lg bg-emerald-600 px-4 py-2 text-sm font-semibold text-white hover:bg-emerald-700">
            用这套素材再生成
          </Link>
        )}
      </div>
      {error && <p role="alert" className="rounded-lg bg-red-50 p-3 text-sm text-red-800">{error}</p>}
      {!detail && !error && <p role="status" className="text-sm text-neutral-600">正在加载任务…</p>}
      {detail && (
        <div className="grid items-start gap-5 lg:grid-cols-[minmax(0,2fr)_minmax(0,3fr)]">
          <section className="overflow-hidden rounded-xl border border-neutral-200 bg-white">
            <h2 className="px-4 py-3 text-sm font-semibold">试穿成片</h2>
            <Image unoptimized width={720} height={960} priority src={assetUrl(detail.result)} alt="试穿成片" className="h-auto max-h-[70vh] w-full bg-neutral-100 object-contain" />
          </section>
          <section>
            <h2 className="mb-3 text-sm font-semibold">任务原图</h2>
            {detail.model ? (
              <div className="grid grid-cols-2 gap-3 sm:grid-cols-3">
                <SourceImage asset={detail.model} label="模特原图" />
                {detail.garments.map((asset, index) => (
                  <SourceImage key={`${asset.url}-${index}`} asset={asset} label={`商品原图 ${index + 1}`} />
                ))}
              </div>
            ) : <p className="rounded-xl border border-neutral-200 bg-white p-4 text-sm text-neutral-600">这笔旧任务当时只保存了成片。</p>}
          </section>
        </div>
      )}
    </main>
  )
}
