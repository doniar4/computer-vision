import { FilesetResolver, HandLandmarker } from "./vendor/vision_bundle.mjs";
import { GESTURE_NAMES, HandTracker } from "./gestures.js";
import { Game } from "./game.js";
import { contrastColor } from "./colors.js";

// MediaPipe по умолчанию отправляет в Google метрики использования (не видео).
// Гасим такие запросы здесь; если что-то пропустим, их всё равно запретит CSP из index.html.
const realFetch = window.fetch.bind(window);
window.fetch = (input, init) => {
  const url = new URL(input instanceof Request ? input.url : input, location.href);
  if (url.protocol.startsWith("http") && url.origin !== location.origin) {
    return Promise.resolve(new Response(""));
  }
  return realFetch(input, init);
};

const $ = (id) => document.getElementById(id);
const video = $("video");
const canvas = $("overlay");
const ctx = canvas.getContext("2d");
const legend = [...document.querySelectorAll("#gestures li")];
const FINGERTIPS = new Set([4, 8, 12, 16, 20]);

let landmarker = null;
let stream = null;
let game = null;
let tracker = null;
let hands = [];
let lastFrame = -1;

// Крошечный холст: в него сжимается кусок видео под зоной, чтобы узнать средний цвет.
const SAMPLE = 8;
const sampleCtx = Object.assign(document.createElement("canvas"), { width: SAMPLE, height: SAMPLE })
  .getContext("2d", { willReadFrequently: true });
let zone = { color: [255, 255, 255], dark: false };
let sampledAt = 0;

async function loadLandmarker() {
  const files = await FilesetResolver.forVisionTasks("vendor/wasm");
  const create = (delegate) =>
    HandLandmarker.createFromOptions(files, {
      baseOptions: { modelAssetPath: "vendor/hand_landmarker.task", delegate },
      runningMode: "VIDEO",
      numHands: 2,
    });
  try {
    return await create("GPU");
  } catch (error) {
    console.warn("Видеокарта недоступна, считаю на процессоре:", error);
    return create("CPU");
  }
}

function explain(error) {
  switch (error?.name) {
    case "NotAllowedError":
      return "Нет доступа к камере. Разрешите её в настройках сайта (значок слева от адреса) и нажмите кнопку ещё раз.";
    case "NotFoundError":
      return "Камера не найдена. Подключите её и нажмите кнопку ещё раз.";
    case "NotReadableError":
      return "Камера занята другим приложением. Закройте его и нажмите кнопку ещё раз.";
    default:
      return `Не получилось запустить: ${error?.message ?? error}. Обновите страницу и попробуйте снова.`;
  }
}

async function start() {
  $("start").disabled = true;
  $("status").textContent = "Разрешите доступ к камере…";
  try {
    if (!navigator.mediaDevices) throw new Error("откройте страницу через http://localhost:8000");
    stream = await navigator.mediaDevices.getUserMedia({
      audio: false,
      video: { facingMode: "user", width: { ideal: 1280 }, height: { ideal: 720 } },
    });
    stream.getVideoTracks()[0].addEventListener("ended", () => stop("Камера отключилась."));
    video.srcObject = stream;
    await video.play();
    $("status").textContent = "Загружаю модель…";
    landmarker ??= await loadLandmarker();
    if (!stream) return; // камеру отключили, пока грузилась модель

    game = new Game();
    tracker = new HandTracker();
    hands = [];
    lastFrame = -1;
    $("status").textContent = "";
    $("points").textContent = "0";
    $("intro").hidden = true;
    $("hud").hidden = false;
    resize();
    requestAnimationFrame(loop);
  } catch (error) {
    console.warn(error);
    stop(explain(error));
  } finally {
    $("start").disabled = false;
  }
}

function stop(message = "") {
  stream?.getTracks().forEach((track) => track.stop());
  stream = null;
  game = null;
  video.srcObject = null;
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  $("hud").hidden = true;
  $("intro").hidden = false;
  $("status").textContent = message;
}

function resize() {
  if (!game) return;
  const ratio = window.devicePixelRatio || 1;
  canvas.width = Math.round(canvas.clientWidth * ratio);
  canvas.height = Math.round(canvas.clientHeight * ratio);
  ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
  game.resize(canvas.clientWidth, canvas.clientHeight);
}

// Точка кадра (0…1) → пиксель экрана: видео заполняет экран с обрезкой и отражено, как в зеркале.
function toScreen(point) {
  const { width, height } = game;
  const scale = Math.max(width / video.videoWidth, height / video.videoHeight);
  return {
    x: width / 2 + (0.5 - point.x) * video.videoWidth * scale,
    y: height / 2 + (point.y - 0.5) * video.videoHeight * scale,
  };
}

// Подстраивает цвет зоны под видео за ней. Цвет меняется плавно.
function updateZoneColor(now) {
  if (now - sampledAt > 150) {
    sampledAt = now;
    const { width, height, target, zoneRadius } = game;
    const scale = Math.max(width / video.videoWidth, height / video.videoHeight);
    const size = (zoneRadius * 2) / scale;
    const x = video.videoWidth / 2 - (target.x - width / 2) / scale - size / 2;
    const y = video.videoHeight / 2 + (target.y - height / 2) / scale - size / 2;
    sampleCtx.drawImage(video, x, y, size, size, 0, 0, SAMPLE, SAMPLE);
    const { data } = sampleCtx.getImageData(0, 0, SAMPLE, SAMPLE);
    const sum = [0, 0, 0];
    for (let i = 0; i < data.length; i += 4) for (let c = 0; c < 3; c++) sum[c] += data[i + c];
    zone = contrastColor(sum.map((v) => v / (SAMPLE * SAMPLE)), zone.dark);
  }
  game.zoneColor = game.zoneColor.map((v, c) => v + (zone.color[c] - v) * 0.25);
}

function loop(now) {
  if (!stream) return;
  if (video.readyState >= 2 && video.currentTime !== lastFrame) {
    lastFrame = video.currentTime;
    try {
      processFrame(now);
    } catch (error) {
      console.error(error);
      stop(explain(error));
      return;
    }
  }
  requestAnimationFrame(loop);
}

function processFrame(now) {
  const result = landmarker.detectForVideo(video, now);
  hands = tracker.update(
    result.landmarks.map((points, i) => ({ points, world: result.worldLandmarks[i] })),
    now,
  );

  game.update(
    hands.map((hand) => {
      const thumb = toScreen(hand.points[4]);
      const index = toScreen(hand.points[8]);
      return {
        id: hand.id,
        pinching: hand.gesture === "pinch",
        closed: hand.raw === "pinch" && hand.seen === now,
        x: (thumb.x + index.x) / 2,
        y: (thumb.y + index.y) / 2,
      };
    }),
  );
  if ($("points").value !== String(game.score)) $("points").value = game.score;

  const active = new Set(hands.map((hand) => hand.gesture));
  for (const item of legend) item.classList.toggle("active", active.has(item.dataset.gesture));

  updateZoneColor(now);
  ctx.clearRect(0, 0, game.width, game.height);
  game.draw(ctx);
  // Руку, пропавшую на пару кадров, помним для игры, но не рисуем.
  for (const hand of hands) if (hand.seen === now) drawHand(hand);
}

function drawHand(hand) {
  const points = hand.points.map(toScreen);
  ctx.lineWidth = 3;
  ctx.strokeStyle = "rgb(241 245 238 / 0.75)";
  ctx.beginPath();
  for (const { start, end } of HandLandmarker.HAND_CONNECTIONS) {
    ctx.moveTo(points[start].x, points[start].y);
    ctx.lineTo(points[end].x, points[end].y);
  }
  ctx.stroke();

  points.forEach((p, i) => {
    const tip = FINGERTIPS.has(i);
    ctx.fillStyle = tip ? "#5be3c0" : "#f1f5ee";
    ctx.strokeStyle = "#14201f";
    ctx.lineWidth = 2;
    ctx.beginPath();
    ctx.arc(p.x, p.y, tip ? 9 : 4, 0, Math.PI * 2);
    ctx.fill();
    if (tip) ctx.stroke();
  });

  const name = GESTURE_NAMES[hand.gesture];
  if (!name) return;
  ctx.font = '600 18px "Avenir Next", "Segoe UI", system-ui, sans-serif';
  const width = ctx.measureText(name).width + 28;
  const top = Math.min(...points.map((p) => p.y));
  const middle = (Math.min(...points.map((p) => p.x)) + Math.max(...points.map((p) => p.x))) / 2;
  const x = Math.max(8, Math.min(game.width - width - 8, middle - width / 2));
  const y = Math.max(72, top - 56);
  ctx.fillStyle = "#f1f5ee";
  ctx.beginPath();
  ctx.roundRect(x, y, width, 36, 18);
  ctx.fill();
  ctx.fillStyle = "#14201f";
  ctx.textBaseline = "middle";
  ctx.fillText(name, x + 14, y + 19);
}

$("start").addEventListener("click", start);
$("stop").addEventListener("click", () => stop());
window.addEventListener("resize", resize);
