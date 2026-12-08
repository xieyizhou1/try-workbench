/** @type {import('next').NextConfig} */
const nextConfig = {
  reactStrictMode: true,
  outputFileTracingRoot: __dirname,
  devIndicators: false,
  images: { unoptimized: true },
  experimental: {
    // One person and up to eight 20 MB garment images, plus multipart headers.
    middlewareClientMaxBodySize: '192mb',
    proxyTimeout: 600_000,
  },
  async rewrites() {
    const upstream = process.env.OPENTRYON_API_UPSTREAM || 'http://127.0.0.1:8100'
    return [{ source: '/api/v1/:path*', destination: `${upstream.replace(/\/$/, '')}/api/v1/:path*` }]
  },
}

module.exports = nextConfig
