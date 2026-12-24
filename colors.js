// Цвет зоны подбирается под то, что за ней: на белой стене зона чёрная, на тёмной — белая,
// на цветном фоне добавляется оттенок противоположного цвета.

const linear = (v) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);

// Яркость, как её видит глаз: 0 — чёрный, 1 — белый.
export const luminance = ([r, g, b]) =>
  0.2126 * linear(r / 255) + 0.7152 * linear(g / 255) + 0.0722 * linear(b / 255);

// wasDark — была ли зона тёмной; запас вокруг границы не даёт ей мигать.
export function contrastColor(rgb, wasDark = false) {
  const dark = luminance(rgb) > (wasDark ? 0.15 : 0.21);
  const max = Math.max(...rgb);
  const saturation = max ? (max - Math.min(...rgb)) / max : 0;
  const tint = saturation > 0.25 ? saturation * 0.2 : 0;
  const base = dark ? 0 : 255;
  // Инверсия цвета фона даёт противоположный оттенок, подмешиваем её чуть-чуть.
  const color = rgb.map((v) => Math.round(base + (255 - v - base) * tint));
  return { color, dark };
}
