'use client'

import Image from 'next/image'
import Link from 'next/link'
import { useEffect, useState } from 'react'
import { Button } from '@/components/ui/button'
import { assetUrl, dateLabel, providerLabel, workspaceRequest, type HistoryItem } from '@/lib/workspace'
import { jobLabels, listTryOnJobs, type TryOnJob } from '@/lib/tryon-jobs'

type HistoryPage = { items: HistoryItem[]; has_more: boolean }

export default function HistoryPage() {
  const [items, setItems] = useState<HistoryItem[]>([])
  const [hasMore, setHasMore] = useState(false)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')
  const [jobs, setJobs] = useState<TryOnJob[]>([])

  useEffect(() => {
    const controller = new AbortController()
    workspaceRequest<HistoryPage>('/history', { signal: controller.signal })
      .then(page => {
        setItems(page.items)
        setHasMore(page.has_more)
      })
      .catch(error => { if (!controller.signal.aborted) setError(error.message) })
      .finally(() => { if (!controller.signal.aborted) setLoading(false) })
    return () => controller.abort()
  }, [])

  useEffect(() => {
    const controller = new AbortController()
    const { signal } = controller
    let timer: ReturnType<typeof setTimeout>
    let latestResult: string | null | undefined
    async function pollJobs() {
      try {
        const { items: recent } = await listTryOnJobs(signal)
        if (signal.aborted) return
        setJobs(recent)
        const result = recent.find(job => job.history_id)?.history_id ?? null
        if (latestResult !== undefined && result !== latestResult && result) {
          const page = await workspaceRequest<HistoryPage>('/history', { signal })
          if (signal.aborted) return
          setItems(current => {
            const ids = new Set(page.items.map(item => item.id))
            return [...page.items, ...current.filter(item => !ids.has(item.id))]
          })
        }
        latestResult = result
        timer = setTimeout(pollJobs, recent.some(job => job.state === 'queued' || job.state === 'running') ? 3500 : 12000)
      } catch {
        if (!signal.aborted) timer = setTimeout(pollJobs, 12000)
      }
    }
    void pollJobs()
    return () => {
      controller.abort()
      clearTimeout(timer)
    }
  }, [])

  async function loadMore() {
    setLoading(true)
    setError('')
    try {
      const page = await workspaceRequest<HistoryPage>(`/history?offset=${items.length}`)
      setItems(current => [...current, ...page.items.filter(item => !current.some(existing => existing.id === item.id))])
      setHasMore(page.has_more)
    } catch (error) {
      setError(error instanceof Error ? error.message : '历史记录加载失败')
    } finally {
      setLoading(false)
    }
  }

  return (
    <main className="mx-auto max-w-7xl px-4 py-7 sm:px-6 lg:py-10">
      <h1 className="mb-5 text-2xl font-bold tracking-tight text-neutral-900">生成历史</h1>
      {error && <p role="alert" className="mb-4 rounded-lg bg-red-50 p-3 text-sm text-red-800">{error}</p>}
      {jobs.some(job => job.state !== 'succeeded') && (
        <ul aria-label="任务状态" className="mb-5 space-y-2">
          {jobs.filter(job => job.state !== 'succeeded').map(job => (
            <li key={job.id} className="space-y-1 rounded-lg border border-neutral-200 bg-white p-3 text-sm">
              <p className="font-medium">{jobLabels[job.state]}</p>
              <p className="break-all text-xs text-neutral-600">工作台任务编号 {job.id}</p>
              {job.message && <p className="break-words text-neutral-700">{job.message}</p>}
            </li>
          ))}
        </ul>
      )}
      {items.length > 0 && (
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-5">
          {items.map(item => (
            <Link href={`/history/${item.id}`} key={item.id}
              className="overflow-hidden rounded-xl border border-neutral-200 bg-white hover:border-emerald-400 focus-visible:ring-2 focus-visible:ring-emerald-600">
              <Image unoptimized width={360} height={480} src={assetUrl(item.result)} alt="试穿成片" loading="lazy"
                className="aspect-[3/4] w-full bg-neutral-100 object-contain" />
              <div className="space-y-1 p-3">
                <p className="text-sm font-semibold">{dateLabel(item.created_at)}</p>
                <p className="text-xs text-neutral-600">{providerLabel(item.provider)} · {item.garment_count ? `${item.garment_count} 件商品` : '仅成片'}</p>
              </div>
            </Link>
          ))}
        </div>
      )}
      {loading && <p role="status" className="mt-4 text-sm text-neutral-600">正在加载历史…</p>}
      {!loading && !error && items.length === 0 && (
        <div className="rounded-xl border border-dashed border-neutral-300 p-8 text-center text-sm text-neutral-600">
          <p>生成一张试穿图后，成片和原素材会出现在这里。</p>
          <Link className="mt-2 inline-block font-medium text-emerald-700 hover:underline" href="/">前往试穿</Link>
        </div>
      )}
      {hasMore && <Button variant="outline" className="mt-5" disabled={loading} onClick={() => void loadMore()}>加载更多</Button>}
    </main>
  )
}
