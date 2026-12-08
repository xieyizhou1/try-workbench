import { useEffect, useRef, useState } from 'react'
import { API_URL } from './workspace'

export type TryOnJob = {
  id: string
  state: 'queued' | 'running' | 'succeeded' | 'failed' | 'uncertain'
  history_id: string | null
  message: string | null
}

export const jobLabels: Record<TryOnJob['state'], string> = {
  queued: '等待生成',
  running: '正在生成',
  succeeded: '生成完成',
  failed: '生成失败',
  uncertain: '生成结果待核对',
}

const jobStorage = 'try-workbench.job.v1'
const dismissedStorage = 'try-workbench.dismissed-job.v1'
const uuid = /^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i
const rejectedStatuses = [400, 401, 403, 413, 415, 422, 429]
const jobsUrl = `${API_URL}/api/v1/workspace/tryon/jobs`

class JobRequestError extends Error {
  constructor(readonly status: number, message: string) {
    super(message)
  }
}

async function jobRequest<T>(path: string, init?: RequestInit): Promise<T> {
  const response = await fetch(jobsUrl + path, { ...init, cache: 'no-store' })
  if (!response.ok) {
    const body = await response.json().catch(() => null)
    throw new JobRequestError(response.status, typeof body?.detail === 'string'
      ? body.detail : '无法确认服务器响应，请核对这笔任务。')
  }
  return response.json()
}

export function listTryOnJobs(signal: AbortSignal) {
  return jobRequest<{ items: TryOnJob[] }>('', { signal })
}

const active = (job: TryOnJob) => job.state === 'queued' || job.state === 'running'

export function useTryOnJob(enabled: boolean) {
  const [id, setId] = useState<string | null>(null)
  const [job, setJob] = useState<TryOnJob | null>(null)
  const [ready, setReady] = useState(false)
  const [sending, setSending] = useState(false)
  const [checking, setChecking] = useState(false)
  const [message, setMessage] = useState('')
  const sendingRef = useRef(false)

  useEffect(() => {
    if (!enabled) return
    const controller = new AbortController()
    setReady(false)

    async function restore() {
      const stored = localStorage.getItem(jobStorage)
      const savedId = stored && uuid.test(stored) ? stored : null
      const { items } = await listTryOnJobs(controller.signal)
      if (controller.signal.aborted) return
      const dismissed = localStorage.getItem(dismissedStorage)
      // Reattach to an in-flight task from iOS or another browser before opening a new one.
      const previous = items.find(item => item.id === savedId)
      const shared = items.find(active) ?? (items[0]?.state === 'uncertain' && items[0].id !== dismissed ? items[0] : undefined)
      setJob(previous ?? (savedId ? null : shared ?? null))
      setId(savedId ?? shared?.id ?? null)
      setReady(true)
    }

    restore().catch(error => {
      if (!controller.signal.aborted) setMessage(error.message || '无法读取任务记录，请刷新后再试。')
    })
    return () => controller.abort()
  }, [enabled])

  // A pending upload is queried by its original ID. A missing record still allows retrying that same ID.
  const track = enabled && Boolean(id) && (!job || active(job))
  useEffect(() => {
    if (!track || !id || sending) return
    const path = `/${encodeURIComponent(id)}`
    const controller = new AbortController()
    let timer: ReturnType<typeof setTimeout>
    async function poll() {
      setChecking(true)
      try {
        const next = await jobRequest<TryOnJob>(path, { signal: controller.signal })
        if (controller.signal.aborted) return
        setJob(next)
        setMessage('')
        if (!active(next)) return
      } catch (error) {
        if (controller.signal.aborted) return
        setMessage(error instanceof JobRequestError && error.status === 404
          ? '服务器暂未查到这笔任务。可用同一编号重试，请使用同一套照片。'
          : '暂时无法查询任务，请保留该编号。')
      } finally {
        if (!controller.signal.aborted) setChecking(false)
      }
      timer = setTimeout(poll, 3500)
    }
    void poll()
    return () => {
      controller.abort()
      clearTimeout(timer)
    }
  }, [id, sending, track])

  async function submit(body: FormData) {
    if (!ready || sendingRef.current || (job && (active(job) || job.state === 'uncertain'))) return
    const retryId = !job ? id : null
    const nextId = retryId ?? crypto.randomUUID()
    // The ID must survive refresh before any chargeable request can be made.
    try { localStorage.setItem(jobStorage, nextId) }
    catch {
      setMessage('浏览器无法保存任务编号，请允许网站存储后再试。')
      return
    }
    body.set('client_id', nextId)
    body.set('ai_consent', 'true')
    sendingRef.current = true
    setSending(true)
    setChecking(false)
    setId(nextId)
    setJob(null)
    setMessage('')
    try {
      setJob(await jobRequest<TryOnJob>('', { method: 'POST', body, signal: AbortSignal.timeout(240000) }))
    } catch (error) {
      if (error instanceof JobRequestError && rejectedStatuses.includes(error.status)) {
        if (!retryId) {
          localStorage.removeItem(jobStorage)
          setId(null)
        }
        setMessage(error.message)
      } else {
        setMessage('上传结果待核对。系统会查询原任务编号，请勿另起一笔。')
      }
    } finally {
      sendingRef.current = false
      setSending(false)
    }
  }

  function startNew() {
    if (job?.state !== 'uncertain') return
    try {
      localStorage.setItem(dismissedStorage, job.id)
      localStorage.removeItem(jobStorage)
    } catch {
      setMessage('浏览器无法更新任务记录，请允许网站存储后再试。')
      return
    }
    setId(null)
    setJob(null)
    setMessage('')
  }

  return { id, job, ready, sending, checking, message, submit, startNew }
}
