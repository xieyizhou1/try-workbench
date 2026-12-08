import type { Metadata } from 'next'
import { WorkspaceNav } from '@/components/workspace-nav'
import './globals.css'

export const metadata: Metadata = {
  title: 'OpenTryOn · 试穿工作台',
  description: '上传人物与商品照片，生成虚拟试穿效果，管理商品素材与生成历史。',
}

export default function RootLayout({
  children,
}: {
  children: React.ReactNode
}) {
  return (
    <html lang="zh-CN">
      <body className="font-sans bg-neutral-50"><WorkspaceNav />{children}</body>
    </html>
  )
}

