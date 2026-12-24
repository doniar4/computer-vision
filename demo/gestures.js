// Распознавание жестов по 21 точке руки. Номера точек:
// 0 — запястье, 4 — кончик большого, 5/9/13/17 — основания пальцев, 8/12/16/20 — их кончики.

export const GESTURE_NAMES = {
  palm: "Ладонь",
  fist: "Кулак",
  pinch: "Щипок",
  point: "Указательный палец",
};

const PINCH_ON = 0.3; // щипок начинается, когда зазор меньше 30% длины ладони
const PINCH_OFF = 0.45; // и заканчивается, когда больше 45%, чтобы не дрожал на границе
const HOLD_FRAMES = 3; // столько кадров подряд нужно, чтобы сменить название
const LOST_MS = 300; // столько помним руку, пропавшую из кадра

const dist = (a, b) => Math.hypot(a.x - b.x, a.y - b.y, a.z - b.z);

// Палец выпрямлен, если его кончик дальше от запястья, чем средний сустав.
// Углы в суставах для этого не годятся: в данных модели они слишком шумят.
const isStraight = (points, base) =>
  dist(points[base + 3], points[0]) > dist(points[base + 1], points[0]) * 1.05;

// points — точки в реальных (метрических) координатах, поэтому поворот руки
// и расстояние до камеры почти не влияют на результат.
export function classify(points, wasPinching = false) {
  const palm = dist(points[0], points[9]) || 1;
  const gap = dist(points[4], points[8]) / palm;
  // В кулаке большой палец тоже рядом с указательным, но кончик указательного поджат к ладони.
  const indexTucked = dist(points[8], points[0]) < dist(points[5], points[0]) * 1.1;
  if (gap < (wasPinching ? PINCH_OFF : PINCH_ON) && !indexTucked) return "pinch";

  const [index, middle, ring, pinky] = [5, 9, 13, 17].map((base) => isStraight(points, base));
  if (index && middle && ring && pinky) return "palm";
  if (index && !middle && !ring && !pinky) return "point";
  if (!index && !middle && !ring && !pinky) return "fist";
  return null;
}

// Сопоставляет руки между кадрами и сглаживает смену жеста.
export class HandTracker {
  #hands = [];
  #nextId = 1;

  update(detected, now) {
    const free = new Set(this.#hands);
    for (const { points, world } of detected) {
      let hand = null;
      let best = 0.25; // максимальный сдвиг запястья за кадр, в долях кадра
      for (const candidate of free) {
        const d = Math.hypot(candidate.points[0].x - points[0].x, candidate.points[0].y - points[0].y);
        if (d < best) [best, hand] = [d, candidate];
      }
      if (hand) free.delete(hand);
      else {
        hand = { id: this.#nextId++, gesture: null, next: null, frames: 0 };
        this.#hands.push(hand);
      }

      const raw = classify(world, hand.gesture === "pinch");
      hand.frames = raw === hand.next ? hand.frames + 1 : 1;
      hand.next = raw;
      if (hand.frames >= HOLD_FRAMES) hand.gesture = raw;
      hand.raw = raw; // жест этого кадра, без сглаживания
      hand.points = points;
      hand.seen = now;
    }
    this.#hands = this.#hands.filter((hand) => now - hand.seen < LOST_MS);
    return this.#hands;
  }
}
