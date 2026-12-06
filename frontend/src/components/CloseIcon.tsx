/** The X of close, remove and dismiss buttons, and the minus and plus of round buttons, drawn so that their ink is centred
 *  on the middle of their box (a text character such as × or ✕ is centred by its font box, not by its ink, so where it
 *  sits depends on the machine's font). All three use the same 12-unit drawing and round caps; the plus has a thinner
 *  stroke and longer arms, which is the size and weight of the ＋ character it replaced.
 *  `size` is the scale in whole pixels: the drawing is size x size (the X's ink is just over half of it: 17 matches a ✕ at
 *  16px, 14 a × at 16px); whole pixels keep the ink on the same pixel grid as its button.
 *  By default the box is one line tall (rounded up to a whole pixel, styles.css .close-icon), so a button that takes its
 *  height from its text keeps it, and as wide as the character it replaced, so the button keeps its width: `width` in
 *  whole pixels, by default ceil(0.76 x size), the advance of the old ✕ or ×; the drawing is cropped evenly on both sides,
 *  so the ink keeps its size and stays centred. `square` is for a button of fixed size (a circle): the box is
 *  size x size and centred in it, so pick a size with the same parity as the button. */
export const CLOSE_PATH = 'M3.4 3.4 8.6 8.6M8.6 3.4 3.4 8.6'
const MINUS_PATH = 'M3.75 6h4.5'
const PLUS_PATH = 'M3.575 6h4.85M6 3.575v4.85'

type Props = { size?: number; square?: boolean; width?: number }

function Glyph({ d, cls, size, square = false, width, stroke = 1.1 }: Props & { d: string; cls: string; size: number; stroke?: number }) {
  const w = square ? size : (width ?? Math.ceil(size * 0.76))
  const vw = (12 * w) / size
  return <svg className={square ? `${cls} square` : cls} viewBox={square ? '0 0 12 12' : `${(12 - vw) / 2} 0 ${vw} 12`} aria-hidden="true" focusable="false" style={{ width: w, height: square ? size : undefined }}><path d={d} fill="none" stroke="currentColor" strokeWidth={stroke} strokeLinecap="round" /></svg>
}

export default function CloseIcon({ size = 17, ...rest }: Props) {
  return <Glyph d={CLOSE_PATH} cls="close-icon" size={size} {...rest} />
}

export function MinusIcon({ size = 17, ...rest }: Props) {
  return <Glyph d={MINUS_PATH} cls="close-icon" size={size} {...rest} />
}

export function PlusIcon({ size = 17, ...rest }: Props) {
  return <Glyph d={PLUS_PATH} cls="close-icon" size={size} stroke={0.75} {...rest} />
}
