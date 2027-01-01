// Goosh guest client: connects to the host phone's embedded server over the
// local Wi-Fi/hotspot, keeps a clock-sync estimate of (serverTime - clientTime),
// and schedules playback with the Web Audio API so every listener starts the
// same sample at (as close as possible to) the same instant.

const statusEl = document.getElementById("status");
const joinBtn = document.getElementById("joinBtn");
const joinHintEl = document.getElementById("joinHint");
const nowPlayingEl = document.getElementById("nowPlaying");
const trackTitleEl = document.getElementById("trackTitle");
const syncInfoEl = document.getElementById("syncInfo");
const discEl = document.getElementById("disc");
const progressFillEl = document.getElementById("progressFill");
const timeElapsedEl = document.getElementById("timeElapsed");
const timeTotalEl = document.getElementById("timeTotal");
const trimValueEl = document.getElementById("trimValue");
const trimButtons = document.querySelectorAll(".trim-btn");

let ws = null;
let audioCtx = null;
let currentSource = null;
let currentBuffer = null;
let decodedBuffers = new Map(); // trackId -> AudioBuffer
let latestState = null; // last "state" message from host
let hasJoined = false;

// The audioCtx.currentTime at which the track's virtual position-0 sits,
// i.e. elapsed = audioCtx.currentTime - virtualZeroAudioTime. Only valid
// while a source is actively scheduled/playing.
let virtualZeroAudioTime = null;
let progressAnimationHandle = null;

// Even after the initial scheduling, this device's audio clock can drift
// from the server's over the course of a long track (independent hardware
// oscillators tick at very slightly different rates). Periodically compare
// where playback actually is against where it *should* be and, if the gap
// has grown past a perceptible threshold, hard-reschedule to correct it.
const DRIFT_CHECK_INTERVAL_MS = 5000;
const DRIFT_RESYNC_THRESHOLD_MS = 70;
let driftCheckHandle = null;

// Clock sync: offsetMs = serverTime - clientTime, estimated via a
// Cristian's-algorithm style exchange, averaged over the samples with the
// lowest round-trip time (RTT) so network jitter doesn't skew the estimate.
let clockSamples = []; // {offsetMs, rttMs}
let clockOffsetMs = 0;

// Per-device manual trim: this phone's speaker/Bluetooth output latency (or
// simply the listener's ear) may differ from others, so let them nudge their
// own playback earlier/later independently of the shared clock-sync offset.
// Positive values delay local playback; negative values advance it. Persisted
// per-browser so it doesn't need to be re-tuned on every reconnect.
const TRIM_STORAGE_KEY = "goosh_manual_offset_ms";
let manualOffsetMs = parseInt(localStorage.getItem(TRIM_STORAGE_KEY) || "0", 10) || 0;

function updateTrimDisplay() {
  const sign = manualOffsetMs > 0 ? "+" : "";
  trimValueEl.textContent = `${sign}${manualOffsetMs}`;
}

function adjustManualOffset(delta) {
  manualOffsetMs = delta === "reset" ? 0 : manualOffsetMs + delta;
  localStorage.setItem(TRIM_STORAGE_KEY, String(manualOffsetMs));
  updateTrimDisplay();
  // Re-schedule immediately so the change is audible right away instead of
  // waiting for the next state broadcast from the host.
  if (hasJoined && latestState && latestState.isPlaying && currentBuffer) {
    scheduleSyncedPlayback(latestState, currentBuffer);
  }
}

trimButtons.forEach((btn) => {
  btn.addEventListener("click", () => {
    const raw = btn.dataset.adjust;
    adjustManualOffset(raw === "reset" ? "reset" : parseInt(raw, 10));
  });
});
updateTrimDisplay();

function wsUrl() {
  const proto = location.protocol === "https:" ? "wss:" : "ws:";
  return `${proto}//${location.host}/ws`;
}

function connect() {
  ws = new WebSocket(wsUrl());
  ws.onopen = () => {
    setStatus("متصل شد — در حال هماهنگ‌سازی ساعت…");
    startClockSync();
    if (hasJoined) {
      ws.send(JSON.stringify({ type: "listening" }));
    }
  };
  ws.onclose = () => {
    setStatus("اتصال قطع شد — تلاش مجدد…");
    setTimeout(connect, 1500);
  };
  ws.onerror = () => ws.close();
  ws.onmessage = (event) => handleMessage(JSON.parse(event.data));
}

function setStatus(text) {
  statusEl.textContent = text;
}

function handleMessage(msg) {
  if (msg.type === "pong") {
    const clientRecv = Date.now();
    const rtt = clientRecv - msg.clientTime;
    // Assume network delay is symmetric: the server's clock, at the moment
    // it stamped serverTime, corresponds to clientTime + rtt/2 locally.
    const offset = msg.serverTime - (msg.clientTime + rtt / 2);
    clockSamples.push({ offset, rtt });
    if (clockSamples.length > 8) clockSamples.shift();
    recomputeClockOffset();
    return;
  }

  if (msg.type === "state") {
    latestState = msg;
    if (hasJoined) applyState(msg);
    if (msg.track) {
      trackTitleEl.textContent = msg.track.title || "بدون عنوان";
      nowPlayingEl.hidden = false;
      if (hasJoined) ensureBuffered(msg.track);
    }
  }
}

function recomputeClockOffset() {
  if (clockSamples.length === 0) return;
  const best = [...clockSamples].sort((a, b) => a.rtt - b.rtt).slice(0, 4);
  clockOffsetMs = best.reduce((sum, s) => sum + s.offset, 0) / best.length;
}

function startClockSync() {
  const ping = () => {
    if (ws && ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify({ type: "ping", clientTime: Date.now() }));
    }
  };
  ping();
  setInterval(ping, 2000);
  // Give a couple of samples time to arrive before treating the app as ready.
  setTimeout(() => {
    setStatus("آماده اتصال به پخش مشترک");
    if (!hasJoined) {
      joinBtn.hidden = false;
      joinHintEl.hidden = false;
    }
  }, 700);
}

async function ensureBuffered(track) {
  if (decodedBuffers.has(track.id)) return decodedBuffers.get(track.id);
  setStatus(`در حال دریافت «${track.title || "آهنگ"}»…`);
  const res = await fetch(track.url);
  const arrayBuffer = await res.arrayBuffer();
  const buffer = await audioCtx.decodeAudioData(arrayBuffer);
  decodedBuffers.set(track.id, buffer);
  setStatus("پخش همزمان فعال");
  return buffer;
}

async function applyState(state) {
  if (!state.track) {
    stopPlayback();
    return;
  }

  const buffer = await ensureBuffered(state.track);
  // A newer message may have arrived while we were downloading; only the
  // latest state matters.
  if (state !== latestState) return;

  currentBuffer = buffer;
  timeTotalEl.textContent = formatTime(buffer.duration);

  if (!state.isPlaying) {
    stopPlayback();
    setStaticProgress(state.positionMs / 1000, buffer.duration);
    return;
  }

  scheduleSyncedPlayback(state, buffer);
}

function scheduleSyncedPlayback(state, buffer) {
  stopSource();

  const targetClientMs = state.asOfServerTime - clockOffsetMs + manualOffsetMs;
  const nowClientMs = Date.now();
  const lateByMs = nowClientMs - targetClientMs; // >0 means we're already late

  let audioStartAt;
  let bufferOffsetSec;
  if (lateByMs >= 0) {
    audioStartAt = audioCtx.currentTime + 0.05; // tiny safety lookahead
    bufferOffsetSec = state.positionMs / 1000 + lateByMs / 1000;
  } else {
    audioStartAt = audioCtx.currentTime + -lateByMs / 1000;
    bufferOffsetSec = state.positionMs / 1000;
  }

  if (bufferOffsetSec >= buffer.duration) {
    stopPlayback();
    return;
  }

  const source = audioCtx.createBufferSource();
  source.buffer = buffer;
  source.connect(audioCtx.destination);
  source.start(audioStartAt, bufferOffsetSec);
  currentSource = source;
  virtualZeroAudioTime = audioStartAt - bufferOffsetSec;

  discEl.classList.add("spinning");
  syncInfoEl.textContent = `آفست ساعت: ${clockOffsetMs.toFixed(0)}ms`;
  if (manualOffsetMs !== 0) {
    syncInfoEl.textContent += ` · تنظیم دستی: ${manualOffsetMs > 0 ? "+" : ""}${manualOffsetMs}ms`;
  }
  startProgressLoop(buffer.duration);
  startDriftChecking();
}

function stopSource() {
  if (currentSource) {
    try {
      currentSource.stop();
    } catch (_) {
      /* already stopped */
    }
    currentSource.disconnect();
    currentSource = null;
  }
  virtualZeroAudioTime = null;
}

function stopPlayback() {
  stopSource();
  stopProgressLoop();
  stopDriftChecking();
  discEl.classList.remove("spinning");
}

function startDriftChecking() {
  stopDriftChecking();
  driftCheckHandle = setInterval(() => {
    if (!currentSource || virtualZeroAudioTime === null || !currentBuffer) return;
    if (!latestState || !latestState.isPlaying) return;

    const nowServerEstimate = Date.now() + clockOffsetMs;
    const expectedElapsedSec =
      (latestState.positionMs +
        (nowServerEstimate - latestState.asOfServerTime) -
        manualOffsetMs) /
      1000;
    const actualElapsedSec = audioCtx.currentTime - virtualZeroAudioTime;
    const driftMs = (actualElapsedSec - expectedElapsedSec) * 1000;

    if (Math.abs(driftMs) > DRIFT_RESYNC_THRESHOLD_MS) {
      scheduleSyncedPlayback(latestState, currentBuffer);
    }
  }, DRIFT_CHECK_INTERVAL_MS);
}

function stopDriftChecking() {
  if (driftCheckHandle !== null) {
    clearInterval(driftCheckHandle);
    driftCheckHandle = null;
  }
}

function startProgressLoop(durationSec) {
  stopProgressLoop();
  const tick = () => {
    if (virtualZeroAudioTime === null || !audioCtx) return;
    const elapsed = Math.max(0, audioCtx.currentTime - virtualZeroAudioTime);
    if (elapsed >= durationSec) {
      stopPlayback();
      return;
    }
    setStaticProgress(elapsed, durationSec);
    progressAnimationHandle = requestAnimationFrame(tick);
  };
  progressAnimationHandle = requestAnimationFrame(tick);
}

function stopProgressLoop() {
  if (progressAnimationHandle !== null) {
    cancelAnimationFrame(progressAnimationHandle);
    progressAnimationHandle = null;
  }
}

function setStaticProgress(elapsedSec, durationSec) {
  const pct = durationSec > 0 ? (elapsedSec / durationSec) * 100 : 0;
  progressFillEl.style.width = `${Math.min(100, Math.max(0, pct))}%`;
  timeElapsedEl.textContent = formatTime(elapsedSec);
}

function formatTime(seconds) {
  if (!isFinite(seconds) || seconds < 0) seconds = 0;
  const m = Math.floor(seconds / 60)
    .toString()
    .padStart(2, "0");
  const s = Math.floor(seconds % 60)
    .toString()
    .padStart(2, "0");
  return `${m}:${s}`;
}

joinBtn.addEventListener("click", async () => {
  audioCtx = new (window.AudioContext || window.webkitAudioContext)();
  await audioCtx.resume();
  hasJoined = true;
  joinBtn.hidden = true;
  joinHintEl.hidden = true;
  nowPlayingEl.hidden = false;
  setStatus("در انتظار پخش…");
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify({ type: "listening" }));
  }
  if (latestState) applyState(latestState);
});

connect();
