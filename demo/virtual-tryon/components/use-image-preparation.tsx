'use client'

import { useCallback, useEffect, useRef, useState } from 'react'
import { prepareImage } from '@/lib/image-upload'

export function useImagePreparation(onProcessingChange?: (processing: boolean) => void) {
  const [processing, setProcessing] = useState(false)
  const [error, setError] = useState('')
  const active = useRef<AbortController | null>(null)
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false; active.current?.abort() }
  }, [])

  const prepare = useCallback(async (files: File[]): Promise<File[] | null> => {
    if (active.current) return null
    const controller = new AbortController()
    active.current = controller
    setError('')
    setProcessing(true)
    onProcessingChange?.(true)
    try {
      const prepared = await Promise.all(files.map(file => prepareImage(file, undefined, controller.signal)))
      return controller.signal.aborted ? null : prepared
    } catch (error) {
      if (!controller.signal.aborted) setError(error instanceof Error ? error.message : '图片处理失败，请重新选择')
      controller.abort()
      return null
    } finally {
      active.current = null
      if (mounted.current) {
        setProcessing(false)
        onProcessingChange?.(false)
      }
    }
  }, [onProcessingChange])
  return { prepare, processing, error, setError }
}

export function ImagePreparationStatus({ processing, error }: { processing: boolean; error: string }) {
  return <>
    {processing && <p role="status" className="mb-2 text-sm text-primary-700">正在处理照片，HEIC 将自动转换为 JPG…</p>}
    {error && <p role="alert" className="mb-2 text-sm text-red-700">{error}</p>}
  </>
}
