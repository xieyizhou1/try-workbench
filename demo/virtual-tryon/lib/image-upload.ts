export const IMAGE_ACCEPT = {
  'image/*': ['.jpeg', '.jpg', '.png', '.webp', '.heic', '.heif'],
}
export const MAX_IMAGE_BYTES = 20 * 1024 * 1024

export async function prepareImage(file: File, maxBytes = MAX_IMAGE_BYTES, signal?: AbortSignal): Promise<File> {
  if (file.size > maxBytes) throw new Error(`图片不能超过 ${maxBytes / 1024 / 1024} MB`)
  if (!file.size) throw new Error('图片为空，请重新选择')
  const heic = /\.(heic|heif)$/i.test(file.name) || /^image\/(heic|heif)(-sequence)?$/i.test(file.type)
  if (!heic) return file
  const body = new FormData()
  body.set('image', file)
  let response: Response
  try {
    response = await fetch(`${process.env.NEXT_PUBLIC_API_URL ?? ''}/api/v1/images/normalize`, { method: 'POST', body, signal })
  } catch (error) {
    if (signal?.aborted) throw error
    throw new Error('照片转换服务连接失败，请稍后重试')
  }
  if (!response.ok) {
    const result = await response.json().catch(() => null)
    throw new Error(typeof result?.detail === 'string' ? result.detail : '照片转换失败，请重新选择图片')
  }
  const blob = await response.blob()
  if (blob.type !== 'image/jpeg') throw new Error('照片转换结果无效，请稍后重试')
  if (!blob.size || blob.size > maxBytes) throw new Error('转换后的图片过大或为空，请选择较小的照片')
  const name = file.name.replace(/\.[^.]*$/, '') || '照片'
  return new File([blob], `${name}.jpg`, { type: 'image/jpeg', lastModified: file.lastModified })
}
