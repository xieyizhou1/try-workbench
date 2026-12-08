'use client'

import { Suspense, useState, useMemo, useEffect } from 'react'
import { Card, CardHeader, CardTitle, CardContent } from '@/components/ui/card'
import { Button } from '@/components/ui/button'
import { ImageUpload } from '@/components/image-upload'
import { MultiImageUpload } from '@/components/multi-image-upload'
import { HiSparkles, HiUser, HiXMark, HiMagnifyingGlass, HiPhoto } from 'react-icons/hi2'
import Link from 'next/link'
import { useSearchParams } from 'next/navigation'
import { API_URL, assetFile, assetUrl, saveProduct, workspaceRequest, type HistoryDetail, type Product } from '@/lib/workspace'
import { jobLabels, useTryOnJob } from '@/lib/tryon-jobs'
import pricingConfig from '../pricing_config.json'

const WAN_MODEL = 'wan2.7-image'
const WAN_MAX_GARMENTS = 8
const MEDIA_MCP_MODEL = 'media-mcp'
const MEDIA_MCP_DEFAULT = process.env.NEXT_PUBLIC_MEDIA_MCP_DEFAULT === '1'
const WAN_ONLY = process.env.NEXT_PUBLIC_WAN_ONLY === '1'
type ModelPreset = { filename: string; label: string }

type Provider = typeof MEDIA_MCP_MODEL | typeof WAN_MODEL | 'nano-banana' | 'nano-banana-pro' | 'flux-2-pro' | 'flux-2-flex'

interface PricingConfig {
  models: {
    [key: string]: {
      pricing_strategy: string
      credits_per_image?: number
      credits_by_resolution?: { [key: string]: number }
      base_credits_by_mode?: { [key: string]: number }
      resolution_multipliers?: { [key: string]: number }
      input_image_multipliers?: { [key: string]: number }
      default_resolution?: string
      default_mode?: string
    }
  }
  fallback: {
    default_credits_per_image: number
  }
}

interface ImageDimensions {
  width: number
  height: number
}

function mapResolutionToNanoBananaPro(maxDimension: number): string {
  if (maxDimension <= 1500) {
    return '1K'
  } else if (maxDimension <= 3000) {
    return '2K'
  } else {
    return '4K'
  }
}

function findClosestResolution(
  width: number,
  height: number,
  availableResolutions: { [key: string]: number }
): string {
  const megapixels = (width * height) / 1_000_000
  let closestRes = '1024x1024'
  let minDiff = Infinity

  for (const [res, multiplier] of Object.entries(availableResolutions)) {
    // Parse resolution string like "1024x1024" to get dimensions
    const [resWidth, resHeight] = res.split('x').map(Number)
    const resMegapixels = (resWidth * resHeight) / 1_000_000
    const diff = Math.abs(resMegapixels - megapixels)
    
    if (diff < minDiff) {
      minDiff = diff
      closestRes = res
    }
  }

  return closestRes
}

function calculateCredits(
  provider: Provider,
  numGarmentImages: number,
  imageDimensions: ImageDimensions | null,
  pricingConfig: PricingConfig
): number {
  const modelConfig = pricingConfig.models[provider]
  if (!modelConfig) {
    return pricingConfig.fallback.default_credits_per_image
  }

  const totalInputImages = 1 + numGarmentImages // 1 model image + garment images

  switch (modelConfig.pricing_strategy) {
    case 'flat_rate':
      return modelConfig.credits_per_image || pricingConfig.fallback.default_credits_per_image

    case 'resolution_based':
      // Use image dimensions if available, otherwise use default
      if (imageDimensions) {
        const maxDimension = Math.max(imageDimensions.width, imageDimensions.height)
        const resolution = mapResolutionToNanoBananaPro(maxDimension)
        const creditsByRes = modelConfig.credits_by_resolution || {}
        return creditsByRes[resolution] || pricingConfig.fallback.default_credits_per_image
      }
      const defaultRes = modelConfig.default_resolution || '1K'
      const creditsByRes = modelConfig.credits_by_resolution || {}
      return creditsByRes[defaultRes] || pricingConfig.fallback.default_credits_per_image

    case 'dynamic':
      // For virtual try-on, we use multi-image mode
      const baseCredits = modelConfig.base_credits_by_mode?.['multi-image'] || 
                         modelConfig.base_credits_by_mode?.['image2image'] ||
                         pricingConfig.fallback.default_credits_per_image
      
      // Get resolution multiplier based on actual image dimensions
      let resolutionMultiplier = 1.0
      if (imageDimensions && modelConfig.resolution_multipliers) {
        const resolution = findClosestResolution(
          imageDimensions.width,
          imageDimensions.height,
          modelConfig.resolution_multipliers
        )
        resolutionMultiplier = modelConfig.resolution_multipliers[resolution] || 1.0
      } else {
        // Fallback to default resolution
        const defaultResolution = modelConfig.default_resolution || '1024x1024'
        resolutionMultiplier = modelConfig.resolution_multipliers?.[defaultResolution] || 1.0
      }
      
      // Get input image multiplier (cap at 8 images)
      const inputImageCount = Math.min(totalInputImages, 8)
      const inputImageMultiplier = modelConfig.input_image_multipliers?.[String(inputImageCount)] || 1.0
      
      return Math.round(baseCredits * resolutionMultiplier * inputImageMultiplier)

    default:
      return pricingConfig.fallback.default_credits_per_image
  }
}

export default function HomePage() {
  return <Suspense fallback={<p className="p-6 text-sm text-neutral-600">正在加载试穿工作台…</p>}><Home /></Suspense>
}

function Home() {
  const searchParams = useSearchParams()
  const historyId = searchParams.get('history')
  const productIds = searchParams.get('products')
  const [modelImage, setModelImage] = useState<File | null>(null)
  const [garmentImages, setGarmentImages] = useState<File[]>([])
  const [processingModel, setProcessingModel] = useState(false)
  const [processingGarments, setProcessingGarments] = useState(false)
  const [resultImage, setResultImage] = useState<string | null>(null)
  const [resultDetail, setResultDetail] = useState<HistoryDetail | null>(null)
  const [isGenerating, setIsGenerating] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [provider, setProvider] = useState<Provider>(MEDIA_MCP_DEFAULT ? MEDIA_MCP_MODEL : WAN_MODEL)
  const [modelPresets, setModelPresets] = useState<ModelPreset[]>([])
  const [loadingPreset, setLoadingPreset] = useState(false)
  const [savingPreset, setSavingPreset] = useState(false)
  const [presetMessage, setPresetMessage] = useState('')
  const [imageDimensions, setImageDimensions] = useState<ImageDimensions | null>(null)
  const [isModalOpen, setIsModalOpen] = useState(false)
  const [loadingSources, setLoadingSources] = useState(false)
  const [savedGarments, setSavedGarments] = useState<File[]>([])
  const [savingGarments, setSavingGarments] = useState<File[]>([])
  const [libraryMessage, setLibraryMessage] = useState('')
  const [historyWarning, setHistoryWarning] = useState('')
  const [savedTaskId, setSavedTaskId] = useState<string | null>(null)
  const media = provider === MEDIA_MCP_MODEL
  const queue = useTryOnJob(media)
  const queuedJob = media ? queue.job : null
  const activeJob = queuedJob?.state === 'queued' || queuedJob?.state === 'running'
  const resultId = queuedJob?.history_id
  const displayGenerating = isGenerating || (media && (queue.sending || activeJob))

  useEffect(() => {
    if (!resultId) return
    const controller = new AbortController()
    workspaceRequest<HistoryDetail>(`/history/${encodeURIComponent(resultId)}`, { signal: controller.signal })
      .then(detail => {
        if (controller.signal.aborted) return
        setSavedTaskId(detail.id)
        setResultImage(assetUrl(detail.result))
        setResultDetail(detail)
      })
      .catch(error => { if (!controller.signal.aborted) setHistoryWarning(error.message) })
    return () => controller.abort()
  }, [resultId])
  
  useEffect(() => {
    if (!historyId && !productIds) {
      setLoadingSources(false)
      return
    }
    const controller = new AbortController()
    const { signal } = controller
    setLoadingSources(true)
    setError(null)
    setResultImage(null)
    setResultDetail(null)
    setHistoryWarning('')
    setSavedTaskId(null)

    async function loadSources() {
      if (historyId) {
        const task = await workspaceRequest<HistoryDetail>(`/history/${encodeURIComponent(historyId)}`, { signal })
        if (!task.model) throw new Error('这笔旧任务没有保存原图。')
        const [model, ...garments] = await Promise.all([task.model, ...task.garments].map(asset => assetFile(asset, signal)))
        if (signal.aborted) return
        setModelImage(model)
        setGarmentImages(garments)
      } else if (productIds) {
        const ids = [...new Set(productIds.split(',').filter(Boolean))]
        if (ids.length > 8) throw new Error('一次最多可带入 8 件商品。')
        const products = await workspaceRequest<Product[]>('/products', { signal })
        const byId = new Map(products.map(product => [product.id, product]))
        const garments = await Promise.all(ids.map(id => {
          const product = byId.get(id)
          if (!product) throw new Error('所选商品已归档，请回商品库重新选择。')
          return assetFile(product.image, signal)
        }))
        if (signal.aborted) return
        setGarmentImages(garments)
        setSavedGarments(garments)
      }
    }

    loadSources()
      .catch(error => { if (!signal.aborted) setError(error.message) })
      .finally(() => { if (!signal.aborted) setLoadingSources(false) })
    return () => controller.abort()
  }, [historyId, productIds])

  // Create preview URLs for model and garment images
  const [modelPreviewUrl, setModelPreviewUrl] = useState<string | null>(null)
  const [garmentPreviewUrls, setGarmentPreviewUrls] = useState<string[]>([])
  
  // Update preview URLs when images change
  useEffect(() => {
    if (modelImage) {
      const url = URL.createObjectURL(modelImage)
      setModelPreviewUrl(url)
      return () => URL.revokeObjectURL(url)
    } else {
      setModelPreviewUrl(null)
    }
  }, [modelImage])
  
  useEffect(() => {
    const urls = garmentImages.map(file => URL.createObjectURL(file))
    setGarmentPreviewUrls(urls)
    return () => {
      urls.forEach(url => URL.revokeObjectURL(url))
    }
  }, [garmentImages])

  // Extract image dimensions when model image is uploaded (reuse preview URL)
  useEffect(() => {
    if (modelPreviewUrl) {
      const img = new Image()
      
      img.onload = () => {
        setImageDimensions({
          width: img.width,
          height: img.height
        })
      }
      
      img.onerror = () => {
        setImageDimensions(null)
      }
      
      img.src = modelPreviewUrl
    } else {
      setImageDimensions(null)
    }
  }, [modelPreviewUrl])

  // Calculate credits based on provider, number of images, and image dimensions
  const estimatedCredits = useMemo(() => {
    return calculateCredits(
      provider,
      garmentImages.length,
      imageDimensions,
      pricingConfig as PricingConfig
    )
  }, [provider, garmentImages.length, imageDimensions])

  const maxGarments = provider === WAN_MODEL || provider === MEDIA_MCP_MODEL ? WAN_MAX_GARMENTS : 10
  const tooManyGarments = garmentImages.length > maxGarments

  useEffect(() => {
    const controller = new AbortController()
    fetch(`${API_URL}/api/v1/model-presets`, { signal: controller.signal })
      .then(response => response.ok ? response.json() : [])
      .then(setModelPresets)
      .catch(() => {})
    return () => controller.abort()
  }, [])

  const selectModelPreset = async (preset: ModelPreset) => {
    setLoadingPreset(true)
    setError(null)
    try {
      const response = await fetch(`${API_URL}/api/v1/model-presets/${encodeURIComponent(preset.filename)}`)
      if (!response.ok) throw new Error('无法加载这张模特照片，请稍后重试。')
      const photo = await response.blob()
      setModelImage(new File([photo], preset.filename, { type: photo.type }))
    } catch {
      setError('无法加载这张模特照片，请稍后重试。')
    } finally {
      setLoadingPreset(false)
    }
  }

  async function saveModelPreset() {
    if (!modelImage || savingPreset) return
    const name = window.prompt('保存为预设模特。请输入模特名称。')?.trim()
    if (!name) return
    setSavingPreset(true)
    setPresetMessage('')
    try {
      const body = new FormData()
      body.set('name', name)
      body.set('image', modelImage)
      const response = await fetch(`${API_URL}/api/v1/model-presets`, { method: 'POST', body })
      const data = await response.json().catch(() => null)
      if (!response.ok || !data?.filename) throw new Error(data?.detail || '预设模特保存失败。')
      setModelPresets(current => [...current.filter(preset => preset.filename !== data.filename), data])
      setPresetMessage('已保存到预设模特。')
    } catch (error) {
      setPresetMessage(error instanceof Error ? error.message : '预设模特保存失败。')
    } finally {
      setSavingPreset(false)
    }
  }

  async function saveGarment(garment: File) {
    setSavingGarments(current => [...current, garment])
    setLibraryMessage('')
    try {
      const name = garment.name.replace(/\.[^.]+$/, '').slice(0, 120).trim() || '未命名商品'
      await saveProduct(name, 'other', garment)
      setSavedGarments(current => [...current, garment])
      setLibraryMessage(`已将「${name}」存入商品库，可在商品库调整名称和分类。`)
    } catch (error) {
      setLibraryMessage(error instanceof Error ? error.message : '商品保存失败')
    } finally {
      setSavingGarments(current => current.filter(file => file !== garment))
    }
  }

  const handleGenerate = async () => {
    if (!modelImage || garmentImages.length === 0) {
      setError('请上传一张人物照片和至少一张商品参考图')
      return
    }

    if (tooManyGarments) {
      setError(`当前模型最多支持 ${maxGarments} 张商品参考图。`)
      return
    }

    if (media && !window.confirm('确认将模特照和商品图发送给万相，提交一次全身试穿任务？')) return
    setHistoryWarning('')
    setSavedTaskId(null)
    setError(null)
    setResultImage(null)
    setResultDetail(null)

    try {
      const formData = new FormData()
      formData.append('model_image', modelImage)
      
      garmentImages.forEach((garment) => {
        formData.append('garment_images', garment)
      })
      
      if (media) {
        await queue.submit(formData)
        return
      }
      setIsGenerating(true)
      formData.append('provider', provider)
      formData.append('prompt', 'Create a realistic virtual try-on image showing the person wearing the provided garments. CRITICAL REQUIREMENTS - Preserve all details exactly: 1. GARMENT EXTRACTION: The garment images may contain people wearing the garments. IGNORE and EXTRACT ONLY the garment itself - do not use any person, model, or human figure from the garment images. Focus solely on the garment: its shape, design, patterns, colors, textures, and all visual details. Remove or ignore any human elements from garment images. 2. GARMENT PRESERVATION: Keep ALL garment details completely intact - patterns, colors, textures, designs, prints, logos, text, embroidery, sequins, and any decorative elements must remain identical to the original garment images. Do not alter, fade, or modify any garment features. 3. PERSON PRESERVATION: Keep the person\'s face, body shape, skin tone, hair, and physical characteristics exactly as shown in the FIRST image (model image). Only apply the extracted garments from the subsequent images to this person. Do not use any person from garment images. 4. PARTIAL GARMENT HANDLING: If the person in the model image is wearing a full-body outfit (dress, jumpsuit, etc.) but the provided garment is only upper-body (top, shirt, blouse) or lower-body (pants, jeans, skirt), place the provided garment correctly over the corresponding body part. For the remaining uncovered body parts, generate an appropriate complementary garment that matches: (a) the person\'s physical characteristics and body type, (b) the person\'s style and personality traits visible in the model image, (c) the style, color scheme, and design aesthetic of the provided garment. The complementary garment should create a cohesive, harmonious outfit that looks natural and well-coordinated. 5. FITTING: The extracted garments should fit naturally on the person\'s body from the first image, following their body contours and proportions realistically, while maintaining all original garment details from the garment images. 6. COMPOSITION: The first image is the model/person to dress. The following images contain garments (top, bottom, accessories, etc.) - extract ONLY the garments from these images, ignoring any people shown. Combine the extracted garments to create a cohesive outfit where each garment maintains its original appearance and fits the person naturally. 7. REALISM: The final image should look like a professional photograph of the person from the first image wearing the exact extracted garments (and complementary garments if needed), with realistic lighting, shadows, and fabric draping.')

      const response = await fetch(`${API_URL}/api/v1/virtual-tryon`, {
        method: 'POST',
        body: formData,
      })

      if (!response.ok) {
        const errorData = await response.json()
        throw new Error(errorData.detail || '试穿效果生成失败，请稍后重试')
      }

      const data = await response.json()
      
      if (data.success && data.image) {
        setResultImage(data.image)
        setHistoryWarning(data.history_warning ?? '')
        setSavedTaskId(data.history_id ?? null)
      } else {
        throw new Error('服务未返回图片，请稍后重试')
      }
    } catch (err) {
      console.error('Error generating try-on:', err)
      
      // Provide more specific error messages
      if (err instanceof TypeError && err.message.includes('fetch')) {
        setError('无法连接生成服务，请稍后重试。')
      } else if (err instanceof Error) {
        setError(err.message)
      } else {
        setError('生成试穿效果时发生错误，请稍后重试')
      }
    } finally {
      setIsGenerating(false)
    }
  }

  const comparisonModel = resultDetail ? (resultDetail.model ? assetUrl(resultDetail.model) : null) : modelPreviewUrl
  const comparisonGarments = resultDetail ? resultDetail.garments.map(assetUrl) : garmentPreviewUrls

  return (
    <div className="min-h-screen bg-neutral-50 flex" style={{ backgroundColor: '#f3f8f3' }}>
      {/* Main Content */}
      <main className="flex-1">
        {loadingSources && <p role="status" className="mx-auto max-w-7xl px-5 pt-4 text-sm text-neutral-600">正在载入原素材…</p>}
        {historyWarning && <p role="alert" className="mx-auto mt-4 max-w-7xl rounded-lg bg-amber-50 px-5 py-3 text-sm text-amber-900">{historyWarning}</p>}

        {/* Content Area */}
        <div className="p-5 sm:p-6 lg:p-10">
          <h1 className="mx-auto mb-5 max-w-7xl text-2xl font-bold tracking-tight text-neutral-900">虚拟试穿</h1>
          <div className="grid grid-cols-1 lg:grid-cols-2 gap-6 sm:gap-8 lg:gap-10 max-w-7xl mx-auto">
            {/* Left Panel - Input Form */}
            <div className="space-y-5 sm:space-y-6 lg:space-y-7">
              {/* Model Selection */}
              <Card className="!p-5 sm:!p-6">
                <CardHeader className="!mb-4 !pb-0">
                  <CardTitle className="!text-base sm:!text-lg font-semibold">选择生成模型</CardTitle>
                </CardHeader>
                <CardContent className="!pt-4">
                  <div className="grid grid-cols-2 sm:grid-cols-4 gap-2.5 sm:gap-3">
                    {MEDIA_MCP_DEFAULT && (
                      <button
                        type="button"
                        aria-pressed={provider === MEDIA_MCP_MODEL}
                        onClick={() => setProvider(MEDIA_MCP_MODEL)}
                        className={`px-3 py-2 rounded-lg border-2 text-sm font-medium ${provider === MEDIA_MCP_MODEL
                          ? 'border-primary-500 bg-primary-50 text-primary-700'
                          : 'border-neutral-200 bg-white text-neutral-700'}`}
                      >
                        万相 2.7 · 媒体 MCP
                      </button>
                    )}
                    {!MEDIA_MCP_DEFAULT && <button
                      type="button"
                      onClick={() => setProvider(WAN_MODEL)}
                      aria-pressed={provider === WAN_MODEL}
                      className={`px-3 py-2 rounded-lg border-2 text-sm font-medium ${provider === WAN_MODEL
                        ? 'border-primary-500 bg-primary-50 text-primary-700'
                        : 'border-neutral-200 bg-white text-neutral-700'}`}
                    >
                      万相 2.7
                    </button>}
                    {!WAN_ONLY && <>
                    <button
                      onClick={() => setProvider('nano-banana')}
                      className={`px-3 sm:px-4 py-2 sm:py-2.5 rounded-lg border-2 text-xs sm:text-sm font-medium transition-all ${
                        provider === 'nano-banana'
                          ? 'border-primary-500 bg-primary-50 text-primary-600 shadow-sm'
                          : 'border-neutral-200 bg-white text-neutral-700 hover:border-neutral-300 hover:bg-neutral-50'
                      }`}
                      style={provider === 'nano-banana' 
                        ? { backgroundColor: '#edf8f1', borderColor: '#177858', boxShadow: '0 1px 2px 0 rgb(0 0 0 / 0.05)' }
                        : { backgroundColor: '#ffffff', borderColor: '#d5e5da', boxShadow: '0 1px 2px 0 rgb(0 0 0 / 0.05)' }
                      }
                    >
                      Nano Banana
                    </button>
                    <button
                      onClick={() => setProvider('flux-2-pro')}
                      className={`px-3 sm:px-4 py-2 sm:py-2.5 rounded-lg border-2 text-xs sm:text-sm font-medium transition-all ${
                        provider === 'flux-2-pro'
                          ? 'border-primary-500 bg-primary-50 text-primary-600 shadow-sm'
                          : 'border-neutral-200 bg-white text-neutral-700 hover:border-neutral-300 hover:bg-neutral-50'
                      }`}
                      style={provider === 'flux-2-pro'
                        ? { backgroundColor: '#edf8f1', borderColor: '#177858', boxShadow: '0 1px 2px 0 rgb(0 0 0 / 0.05)' }
                        : { backgroundColor: '#ffffff', borderColor: '#d5e5da', boxShadow: '0 1px 2px 0 rgb(0 0 0 / 0.05)' }
                      }
                    >
                      Flux 2 Pro
                    </button>
                    <button
                      onClick={() => setProvider('nano-banana-pro')}
                      className={`px-3 sm:px-4 py-2 sm:py-2.5 rounded-lg border-2 text-xs sm:text-sm font-medium transition-all ${
                        provider === 'nano-banana-pro'
                          ? 'border-primary-500 bg-primary-50 text-primary-600 shadow-sm'
                          : 'border-neutral-200 bg-white text-neutral-700 hover:border-neutral-300 hover:bg-neutral-50'
                      }`}
                      style={provider === 'nano-banana-pro'
                        ? { backgroundColor: '#edf8f1', borderColor: '#177858', boxShadow: '0 1px 2px 0 rgb(0 0 0 / 0.05)' }
                        : { backgroundColor: '#ffffff', borderColor: '#d5e5da', boxShadow: '0 1px 2px 0 rgb(0 0 0 / 0.05)' }
                      }
                    >
                      Nano Banana Pro
                    </button>
                    <button
                      onClick={() => setProvider('flux-2-flex')}
                      className={`px-3 sm:px-4 py-2 sm:py-2.5 rounded-lg border-2 text-xs sm:text-sm font-medium transition-all ${
                        provider === 'flux-2-flex'
                          ? 'border-primary-500 bg-primary-50 text-primary-600 shadow-sm'
                          : 'border-neutral-200 bg-white text-neutral-700 hover:border-neutral-300 hover:bg-neutral-50'
                      }`}
                      style={provider === 'flux-2-flex'
                        ? { backgroundColor: '#edf8f1', borderColor: '#177858', boxShadow: '0 1px 2px 0 rgb(0 0 0 / 0.05)' }
                        : { backgroundColor: '#ffffff', borderColor: '#d5e5da', boxShadow: '0 1px 2px 0 rgb(0 0 0 / 0.05)' }
                      }
                    >
                      Flux 2 Flex
                    </button>
                    </>}
                  </div>
                </CardContent>
              </Card>

              {/* 人物照片 Upload */}
              <Card className="!p-5 sm:!p-6">
                <CardHeader className="!mb-4 !pb-0">
                  <CardTitle className="!text-base sm:!text-lg font-semibold">人物照片</CardTitle>
                </CardHeader>
                <CardContent className="!pt-4">
                  <ImageUpload
                    label="上传人物照片"
                    description="上传一张清晰的人物或模特照片，支持 iPhone HEIC/HEIF，自动转换为 JPG"
                    onImageChange={setModelImage}
                    onProcessingChange={setProcessingModel}
                    currentImage={modelImage}
                    layout="grid"
                    gridCols={3}
                  />
                  {modelImage && (
                    <Button variant="outline" className="mt-3 px-3 py-1.5 text-xs"
                      disabled={savingPreset || processingModel} onClick={() => void saveModelPreset()}>
                      {savingPreset ? '正在保存…' : '保存为预设模特'}
                    </Button>
                  )}
                  {presetMessage && <p role="status" className="mt-2 text-sm text-neutral-700">{presetMessage}</p>}
                  {modelPresets.length > 0 && (
                    <fieldset className="mt-4">
                      <legend className="mb-2 text-sm font-medium text-neutral-700">预设模特</legend>
                      <div className="grid grid-cols-3 gap-2">
                        {modelPresets.map(preset => (
                          <button
                            type="button"
                            key={preset.filename}
                            disabled={loadingPreset || displayGenerating || processingModel}
                            onClick={() => selectModelPreset(preset)}
                            className="overflow-hidden rounded-lg border border-neutral-200 text-left hover:border-neutral-500"
                          >
                            <img
                              src={`${API_URL}/api/v1/model-presets/${encodeURIComponent(preset.filename)}`}
                              alt=""
                              loading="lazy"
                              className="aspect-square w-full object-cover"
                            />
                            <span className="block truncate p-1.5 text-xs">{preset.label}</span>
                          </button>
                        ))}
                      </div>
                    </fieldset>
                  )}
                </CardContent>
              </Card>

              {/* Garment Images Upload */}
              <Card className="!p-5 sm:!p-6">
                <CardHeader className="!mb-4 !pb-0">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <CardTitle className="!text-base sm:!text-lg font-semibold">商品参考图</CardTitle>
                    <Link href="/products" className="text-sm font-medium text-emerald-700 hover:underline">从商品库选取</Link>
                  </div>
                </CardHeader>
                <CardContent className="!pt-4">
                  <MultiImageUpload
                    label="上传商品参考图"
                    description="可上传多张商品图，支持 JPG、PNG、WebP、HEIC/HEIF，每张不超过 20 MB"
                    onImagesChange={setGarmentImages}
                    onProcessingChange={setProcessingGarments}
                    currentImages={garmentImages}
                    maxFiles={maxGarments}
                    categories={['上衣', '牛仔裤', '围巾', '帽子', '眼镜', '鞋子', '外套']}
                    layout="grid"
                    gridCols={4}
                  />
                  {garmentImages.some(file => !savedGarments.includes(file)) && (
                    <details className="mt-4 rounded-lg border border-neutral-200 px-3 py-2 text-sm">
                      <summary className="cursor-pointer font-medium text-neutral-700">将素材存入商品库</summary>
                      <ul className="mt-2 divide-y divide-neutral-100">
                        {garmentImages.filter(file => !savedGarments.includes(file)).map((file, index) => (
                          <li key={`${file.name}-${index}`} className="flex items-center justify-between gap-3 py-2">
                            <span className="min-w-0 truncate" title={file.name}>{file.name}</span>
                            <button type="button" disabled={savingGarments.includes(file)}
                              onClick={() => void saveGarment(file)} className="shrink-0 font-medium text-emerald-700 hover:underline disabled:text-neutral-500">
                              {savingGarments.includes(file) ? '正在保存…' : '存入'}
                            </button>
                          </li>
                        ))}
                      </ul>
                    </details>
                  )}
                  {libraryMessage && <p role="status" className="mt-3 text-sm text-neutral-700">{libraryMessage}</p>}
                </CardContent>
              </Card>

              {/* 预计费用 */}
              <div className="bg-gradient-to-br from-teal-50 to-emerald-50 border border-teal-200/60 rounded-xl p-4 sm:p-5 shadow-sm" style={{ backgroundColor: '#edf9f3', borderColor: '#b8dfcd', boxShadow: '0 1px 3px 0 rgb(0 0 0 / 0.1), 0 1px 2px -1px rgb(0 0 0 / 0.1)' }}>
                <div className="flex items-center justify-between flex-wrap gap-2 sm:gap-3 mb-2.5 sm:mb-3">
                  <div className="flex items-center gap-2">
                    <span className="text-base sm:text-lg">💰</span>
                    <span className="text-xs sm:text-sm font-semibold text-teal-900">预计费用</span>
                  </div>
                  <span className="text-lg sm:text-xl font-bold text-teal-900">
                    {provider === MEDIA_MCP_MODEL ? '按媒体 MCP 服务计费' : provider === WAN_MODEL ? '¥0.20 / 张（北京地域）' : `${estimatedCredits} 积分`}
                  </span>
                </div>
                <div className="pt-2.5 sm:pt-3 border-t border-teal-200/50 space-y-1">
                  {imageDimensions && (
                    <p className="text-xs text-teal-700/90">
                      图片分辨率： <span className="font-medium">{imageDimensions.width}×{imageDimensions.height}px</span>
                    </p>
                  )}
                  {garmentImages.length > 0 && (
                    <p className="text-xs text-teal-700/90">
                      <span className="font-medium">{1 + garmentImages.length}</span> 张参考图
                    </p>
                  )}
                </div>
              </div>

              {provider === MEDIA_MCP_MODEL && (
                <p className="text-xs text-neutral-600">生成时会将人物和商品参考图发送至媒体 MCP 服务，并提交一张图片的生成请求。</p>
              )}
              {media && (queuedJob || queue.message) && (
                <div role="status" className="space-y-2 rounded-lg bg-neutral-50 p-3 text-sm text-neutral-700">
                  {queuedJob && <p className="font-medium">{jobLabels[queuedJob.state]}</p>}
                  {queue.id && <p className="break-all text-xs">工作台任务编号 {queue.id}</p>}
                  {(queue.message || queuedJob?.message) && <p className="break-words">{queue.message || queuedJob?.message}</p>}
                  {queuedJob?.state === 'uncertain' && (
                    <Button variant="outline" onClick={() => {
                      if (window.confirm('请先核对供应商任务和账单。开始新任务后，下一次生成可能另外扣费。确认开始新任务？')) {
                        queue.startNew()
                      }
                    }}>已核对，开始新任务</Button>
                  )}
                </div>
              )}
              {media && !queue.ready && queue.message && (
                <a className="text-sm underline" href="/api/v1/workspace-login">打开工作台登录页</a>
              )}
              {savedTaskId && (
                <Link href={`/history/${savedTaskId}`} className="block text-sm font-medium text-emerald-700 hover:underline">
                  查看本次生成记录
                </Link>
              )}
              {/* Generate Button */}
              <Button
                onClick={handleGenerate}
                disabled={!modelImage || garmentImages.length === 0 || tooManyGarments || displayGenerating || loadingPreset || loadingSources || processingModel || processingGarments || (media && (!queue.ready || queue.checking || queuedJob?.state === 'uncertain'))}
                className="w-full py-3 sm:py-3.5 text-sm sm:text-base font-semibold shadow-md hover:shadow-lg transition-shadow"
                variant="primary"
              >
                {displayGenerating ? (
                  <span className="flex items-center justify-center gap-2">
                    <svg
                      className="animate-spin h-5 w-5 text-white"
                      xmlns="http://www.w3.org/2000/svg"
                      fill="none"
                      viewBox="0 0 24 24"
                    >
                      <circle
                        className="opacity-25"
                        cx="12"
                        cy="12"
                        r="10"
                        stroke="currentColor"
                        strokeWidth="4"
                      ></circle>
                      <path
                        className="opacity-75"
                        fill="currentColor"
                        d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"
                      ></path>
                    </svg>
                    <span>{queuedJob ? jobLabels[queuedJob.state] : '正在提交…'}</span>
                  </span>
                ) : (
                  <span className="flex items-center justify-center gap-2">
                    <HiSparkles className="w-4 h-4 sm:w-5 sm:h-5" />
                    <span>{media ? (queue.id && !queuedJob ? '用同一任务编号重试' : '生成全身试穿图') : provider === WAN_MODEL ? '生成试穿效果' : `生成试穿效果（约 ${estimatedCredits} 积分）`}</span>
                  </span>
                )}
              </Button>

              {/* Error Message */}
              {error && (
                <div className="bg-red-50 border border-red-200/60 text-red-700 px-4 py-3 rounded-lg shadow-sm">
                  <p className="text-xs sm:text-sm font-medium">{error}</p>
                </div>
              )}
            </div>

            {/* Right Panel - Image Output */}
            <div>
              <Card className="h-full !p-5 sm:!p-6">
                <CardHeader className="!mb-4 !pb-0">
                  <CardTitle className="!text-base sm:!text-lg font-semibold">试穿效果</CardTitle>
                </CardHeader>
                <CardContent className="!pt-4">
                  <div className="w-full min-h-[400px] sm:min-h-[500px] lg:min-h-[600px] flex flex-col items-center justify-center gap-5 sm:gap-6">
                    {resultImage ? (
                      <>
                        <div className="relative w-full aspect-square rounded-xl overflow-hidden border-2 border-neutral-200 shadow-md">
                          <img
                            src={resultImage}
                            alt="虚拟试穿效果"
                            className="w-full h-full object-contain bg-neutral-50"
                          />
                        </div>
                        <Button
                          onClick={() => setIsModalOpen(true)}
                          variant="outline"
                          className="flex items-center gap-2 px-4 sm:px-5 py-2 sm:py-2.5 text-xs sm:text-sm font-medium"
                        >
                          <HiMagnifyingGlass className="w-4 h-4 sm:w-5 sm:h-5" />
                          <span>预览与对比</span>
                        </Button>
                      </>
                    ) : (
                      <div className="text-center px-4">
                        <div className="w-24 h-24 sm:w-28 sm:h-28 mx-auto mb-4 sm:mb-5 rounded-xl image-placeholder flex items-center justify-center" style={{ background: 'linear-gradient(135deg, #eaf3ec 0%, #f3f8f3 100%)', boxShadow: 'inset 0 2px 4px 0 rgb(0 0 0 / 0.05)' }}>
                          <HiPhoto className="w-12 h-12 sm:w-14 sm:h-14 text-neutral-400" />
                        </div>
                        <p className="text-base sm:text-lg font-semibold text-neutral-700 mb-1.5 sm:mb-2">暂无试穿效果</p>
                        <p className="text-xs sm:text-sm text-neutral-500 max-w-sm mx-auto">上传人物与商品照片，生成后即可在这里查看效果</p>
                      </div>
                    )}
                  </div>
                </CardContent>
              </Card>
            </div>
          </div>
        </div>
      </main>

      {/* Comparison Modal */}
      {isModalOpen && resultImage && (
        <div 
          className="fixed inset-0 z-50 flex items-center justify-center bg-black/60 backdrop-blur-sm"
          onClick={() => setIsModalOpen(false)}
        >
          <div 
            className="relative bg-white rounded-lg shadow-xl max-w-7xl w-full mx-4 max-h-[90vh] overflow-y-auto"
            onClick={(e) => e.stopPropagation()}
            style={{ backgroundColor: '#ffffff', boxShadow: '0 20px 25px -5px rgb(0 0 0 / 0.1), 0 10px 10px -5px rgb(0 0 0 / 0.04)' }}
          >
            {/* Modal Header */}
            <div className="sticky top-0 bg-white border-b border-neutral-200 px-4 sm:px-6 lg:px-8 py-3.5 sm:py-4 flex items-center justify-between z-10" style={{ borderColor: '#d5e5da' }}>
              <h2 className="text-lg sm:text-xl font-bold text-neutral-900 tracking-tight">试穿效果对比</h2>
              <button
                onClick={() => setIsModalOpen(false)}
                className="p-1.5 sm:p-2 rounded-lg hover:bg-neutral-100 transition-colors"
                aria-label="关闭预览"
              >
                <HiXMark className="w-5 h-5 sm:w-6 sm:h-6 text-neutral-600" />
              </button>
            </div>

            {/* Modal Content */}
            <div className="p-4 sm:p-6 lg:p-8">
              <div className="grid grid-cols-1 lg:grid-cols-3 gap-4 sm:gap-6 lg:gap-8">
                {/* 人物照片 */}
                <div className="space-y-2.5 sm:space-y-3">
                  <h3 className="text-xs font-semibold text-neutral-700 uppercase tracking-wider">人物照片</h3>
                  {comparisonModel ? (
                    <div className="relative w-full aspect-square rounded-xl overflow-hidden border-2 border-neutral-200 bg-neutral-50 shadow-sm">
                      <img
                        src={comparisonModel}
                        alt="人物照片"
                        className="w-full h-full object-contain"
                      />
                    </div>
                  ) : (
                    <div className="w-full aspect-square rounded-xl border-2 border-dashed border-neutral-300 flex items-center justify-center bg-neutral-50">
                      <p className="text-sm text-neutral-400">暂无人物照片</p>
                    </div>
                  )}
                </div>

                {/* Garment Images */}
                <div className="space-y-2.5 sm:space-y-3">
                  <h3 className="text-xs font-semibold text-neutral-700 uppercase tracking-wider">
                    商品参考图（{comparisonGarments.length}）
                  </h3>
                  {comparisonGarments.length > 0 ? (
                    <div className="grid grid-cols-2 gap-2.5 sm:gap-3">
                      {comparisonGarments.map((url, index) => (
                        <div
                          key={index}
                          className="relative aspect-square rounded-xl overflow-hidden border-2 border-neutral-200 bg-neutral-50 shadow-sm"
                        >
                          <img
                            src={url}
                            alt={`商品参考图 ${index + 1}`}
                            className="w-full h-full object-contain"
                          />
                        </div>
                      ))}
                    </div>
                  ) : (
                    <div className="w-full aspect-square rounded-xl border-2 border-dashed border-neutral-300 flex items-center justify-center bg-neutral-50">
                      <p className="text-sm text-neutral-400">暂无商品参考图</p>
                    </div>
                  )}
                </div>

                {/* 生成结果 */}
                <div className="space-y-2.5 sm:space-y-3">
                  <h3 className="text-xs font-semibold text-neutral-700 uppercase tracking-wider">生成结果</h3>
                  <div className="relative w-full aspect-square rounded-xl overflow-hidden border-2 border-primary-500 bg-neutral-50 shadow-md" style={{ borderColor: '#177858' }}>
                    <img
                      src={resultImage}
                      alt="虚拟试穿效果"
                      className="w-full h-full object-contain"
                    />
                  </div>
                </div>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
