import type { Metadata } from 'next'
import { WorkspaceNav } from '@/components/workspace-nav'
import './globals.css'

export const metadata: Metadata = {
  title: 'OpenTryOn · 试穿工作台',
  description: 'Virtual try-on application for fashion garments',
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

