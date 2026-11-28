import type { CSSProperties } from 'react'

/** The style of a row with this many buttons in its corner, for the float that keeps its text clear of them. */
export function asideStyle(items: number): CSSProperties {
  const style: CSSProperties & Record<'--aside-items', number> = { '--aside-items': items }
  return style
}
