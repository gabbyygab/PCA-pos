import type { Metadata, Viewport } from 'next'
import { Inter } from 'next/font/google'
import './globals.css'
import { Providers } from './providers'

const inter = Inter({
  variable: '--font-inter',
  subsets: ['latin'],
})

export const metadata: Metadata = {
  title: 'PCA — Car Wash POS',
  description: 'Point of sale and payroll for PCA car wash.',
}

export const viewport: Viewport = {
  width: 'device-width',
  initialScale: 1,
  // Lets the layout read the safe-area insets on notched phones.
  viewportFit: 'cover',
  themeColor: '#0a0a0a',
}

export default function RootLayout({ children }: LayoutProps<'/'>) {
  return (
    <html lang="en" className={`${inter.variable} h-full antialiased`}>
      <body className="h-dvh">
        <Providers>{children}</Providers>
      </body>
    </html>
  )
}
