'use client'

import Link from 'next/link'
import { usePathname } from 'next/navigation'

const pages = [
  { href: '/', label: '试穿' },
  { href: '/products', label: '商品库' },
  { href: '/history', label: '生成历史' },
]

export function WorkspaceNav() {
  const pathname = usePathname()
  return (
    <header className="sticky top-0 z-10 border-b border-neutral-200 bg-white">
      <div className="mx-auto flex max-w-7xl flex-wrap items-center gap-x-7 gap-y-1 px-4 sm:px-6">
        <Link href="/" className="py-3 text-lg font-bold tracking-tight text-neutral-900">试穿工作台</Link>
        <nav aria-label="工作台" className="flex items-stretch gap-1 text-sm font-medium sm:gap-3">
          {pages.map(({ href, label }) => {
            const active = href === '/' ? pathname === '/' : pathname === href || pathname.startsWith(`${href}/`)
            return (
              <Link key={href} href={href} aria-current={active ? 'page' : undefined}
                className={`border-b-2 px-2.5 py-4 sm:px-3 ${active ? 'border-emerald-600 text-emerald-700' : 'border-transparent text-neutral-600 hover:text-neutral-900'}`}>
                {label}
              </Link>
            )
          })}
        </nav>
      </div>
    </header>
  )
}
