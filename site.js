import { HANDS } from "./hands.js";

const SVG = "http://www.w3.org/2000/svg";
const CAPTIONS = {
  move: "Поднимите указательный палец и ведите всей кистью.",
  click: "Сведите большой и указательный, кольцо покажет, что щипок пойман. Отпустите — это клик.",
  scroll: "Поднимите два пальца и ведите рукой вверх, вниз или вбок.",
  desks: "Поднимите три пальца и взмахните влево или вправо.",
  tabs: "Поднимите четыре пальца, прижмите большой, замрите на миг и взмахните вбок.",
  volume: "Отведите большой и мизинец и ведите руку вверх или вниз.",
};
// Куда рука движется на картинке, пока показывает жест.
const MOVES = { move: [-28, -34], click: [0, 0], scroll: [0, -38], desks: [-38, 0], tabs: [-38, 0], volume: [0, -38] };
const calm = matchMedia("(prefers-reduced-motion: reduce)");

function make(tag, name, parent) {
  const element = document.createElementNS(SVG, tag);
  element.setAttribute("class", name);
  parent.append(element);
  return element;
}

// Рука по 21 точке: ладонь — многоугольник, пальцы — толстые линии.
class Hand {
  constructor(svg, joints) {
    this.palm = make("polygon", "palm", svg);
    this.fingers = Array.from({ length: 5 }, () => make("polyline", "finger", svg));
    this.joints = joints ? Array.from({ length: 21 }, () => make("circle", "joint", svg)) : [];
    this.contact = joints ? make("circle", "contact", svg) : null;
  }

  draw(points, [dx, dy] = [0, 0], pinched = 0) {
    const p = points.map(([x, y]) => [x + dx, y + dy]);
    const path = (ids) => ids.map((i) => p[i].join(",")).join(" ");
    this.palm.setAttribute("points", path([0, 1, 5, 9, 13, 17]));
    this.fingers.forEach((line, f) => line.setAttribute("points", path([1, 2, 3, 4].map((j) => j + f * 4))));
    this.joints.forEach((dot, i) => {
      dot.setAttribute("cx", p[i][0]);
      dot.setAttribute("cy", p[i][1]);
      dot.setAttribute("r", 3.6);
    });
    if (this.contact) {
      this.contact.setAttribute("cx", (p[4][0] + p[8][0]) / 2);
      this.contact.setAttribute("cy", (p[4][1] + p[8][1]) / 2);
      this.contact.setAttribute("r", 17 * pinched);
    }
  }
}

for (const item of document.querySelectorAll(".list li")) {
  const text = document.createElement("span");
  text.textContent = item.lastChild.textContent.trim();
  item.lastChild.replaceWith(text);
  const svg = document.createElementNS(SVG, "svg");
  svg.setAttribute("viewBox", "-150 -170 300 300");
  svg.setAttribute("aria-hidden", "true");
  item.prepend(svg);
  new Hand(svg, false).draw(HANDS[item.dataset.hand]);
}

const screen = document.getElementById("screen");
const caption = document.getElementById("caption");
const buttons = [...document.querySelectorAll(".choose button")];
const hand = new Hand(document.getElementById("hand"), true);
let shape = HANDS.point;
let shift = [0, 0];
let running = 0;

const mix = (a, b, k) => a.map((v, i) => v + (b[i] - v) * k);
const ease = (k) => (k < 0.5 ? 2 * k * k : 1 - (2 - 2 * k) ** 2 / 2);

function play(button) {
  const { hand: pose, act } = button.dataset;
  buttons.forEach((b) => b.setAttribute("aria-pressed", String(b === button)));
  caption.textContent = CAPTIONS[act];
  screen.classList.remove("play");
  screen.dataset.act = act;
  const from = shape, start = shift, goal = HANDS[pose], end = MOVES[act], pinched = act === "click" ? 1 : 0;
  const id = ++running;
  if (calm.matches) {
    shape = goal;
    hand.draw(shape, [0, 0], pinched);
    screen.classList.add("play");
    return;
  }
  const began = performance.now();
  const frame = (now) => {
    if (id !== running) return;
    // Сначала рука меняет жест, потом ведёт — и тогда же отвечает экран.
    const turn = Math.min(1, Math.max(0, now - began) / 320), lead = Math.min(1, Math.max(0, now - began - 480) / 900);
    shape = from.map((p, i) => mix(p, goal[i], ease(turn)));
    shift = lead > 0 ? mix([0, 0], end, ease(lead)) : mix(start, [0, 0], ease(turn));
    hand.draw(shape, shift, turn === 1 ? pinched : 0);
    if (lead > 0) screen.classList.add("play");
    if (lead < 1) requestAnimationFrame(frame);
  };
  requestAnimationFrame(frame);
}

buttons.forEach((button) => button.addEventListener("click", () => play(button)));
hand.draw(shape);
play(buttons[0]);
