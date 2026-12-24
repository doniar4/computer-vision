// Игра: щипком взять кружок и отпустить его в зоне. Координаты — пиксели экрана.

export class Game {
  score = 0;
  ball = null;
  target = null;
  zoneColor = [255, 255, 255];
  heldBy = null; // id руки, которая держит кружок

  get zoneRadius() {
    return this.radius * 1.4;
  }

  resize(width, height) {
    const old = this.width ? { w: this.width, h: this.height } : null;
    this.width = width;
    this.height = height;
    this.radius = Math.max(28, Math.min(width, height) * 0.06);
    if (!old) {
      this.ball = { x: width / 2, y: height / 2 };
      this.#moveTarget();
      return;
    }
    for (const p of [this.ball, this.target]) {
      this.#place(p, (p.x / old.w) * width, (p.y / old.h) * height, p === this.target ? 0.2 : 0.1);
    }
  }

  // hands: [{ id, pinching, closed, x, y }], где x, y — середина между большим и указательным,
  // pinching — сглаженный щипок, closed — пальцы сведены именно в этом кадре
  update(hands) {
    const holder = hands.find((hand) => hand.id === this.heldBy);
    if (this.heldBy !== null && !holder?.pinching) {
      this.heldBy = null;
      if (this.#overTarget()) {
        this.score++;
        this.#moveTarget();
      }
    }

    for (const hand of hands) {
      const near = Math.hypot(hand.x - this.ball.x, hand.y - this.ball.y) < this.radius * 1.6;
      if (hand.pinching && near && this.heldBy === null) this.heldBy = hand.id;
      // Пальцы уже разжимаются: кружок остаётся на месте, а не уезжает за ними.
      if (hand.id === this.heldBy && hand.closed) {
        this.#place(
          this.ball,
          this.ball.x + (hand.x - this.ball.x) * 0.5,
          this.ball.y + (hand.y - this.ball.y) * 0.5,
        );
      }
    }
  }

  draw(ctx) {
    const { ball, target, radius } = this;
    const held = this.heldBy !== null;
    ctx.save();
    ctx.lineWidth = 4;
    const zone = this.zoneColor.map(Math.round).join(" ");
    ctx.strokeStyle = `rgb(${zone})`;
    ctx.fillStyle = `rgb(${zone} / 0.9)`;
    ctx.beginPath();
    ctx.arc(target.x, target.y, this.zoneRadius, 0, Math.PI * 2);
    ctx.fill();
    // Пунктирный край отходит от зоны, а над ней с кружком становится сплошным: можно отпускать.
    ctx.setLineDash(held && this.#overTarget() ? [] : [12, 9]);
    ctx.beginPath();
    ctx.arc(target.x, target.y, this.zoneRadius + 8, 0, Math.PI * 2);
    ctx.stroke();

    ctx.setLineDash([]);
    ctx.fillStyle = "#ff7a45";
    ctx.beginPath();
    ctx.arc(ball.x, ball.y, held ? radius * 0.9 : radius, 0, Math.PI * 2);
    ctx.fill();
    if (held) {
      ctx.strokeStyle = "#f1f5ee";
      ctx.stroke();
    }
    ctx.restore();
  }

  #overTarget() {
    return Math.hypot(this.ball.x - this.target.x, this.ball.y - this.target.y) < this.radius;
  }

  // Держим кружок и зону подальше от краёв: там кисть уже выходит из кадра
  // и щипок не распознать. Сверху и снизу к тому же кнопки.
  #place(p, x, y, margin = 0.1) {
    const side = Math.max(this.radius * 1.5, this.width * margin);
    const edge = Math.max(this.radius * 1.5 + 72, this.height * margin);
    p.x = Math.max(side, Math.min(this.width - side, x));
    p.y = Math.max(edge, Math.min(this.height - edge, y));
  }

  #moveTarget() {
    const target = { x: 0, y: 0 };
    let farthest = -1;
    // Из нескольких случайных мест берём самое далёкое от кружка.
    for (let i = 0; i < 6; i++) {
      const p = {};
      this.#place(p, Math.random() * this.width, Math.random() * this.height, 0.2);
      const d = Math.hypot(p.x - this.ball.x, p.y - this.ball.y);
      if (d > farthest) {
        farthest = d;
        Object.assign(target, p);
      }
    }
    this.target = target;
  }
}
