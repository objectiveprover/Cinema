// The video player: Safari plays the HLS stream natively, with its own
// controls (captions and audio menus, AirPlay, picture in picture).
//
// The hook resumes where the title was left, reports the position to the
// page every 10 s, on pause and at the end, and sends a last report with
// sendBeacon when the tab goes away.

const REPORT_EVERY_MS = 10_000

// Back up to the player when a new title is loaded into it. Most of the way
// is a jump; only the last stretch glides, briefly, so a long list never
// streams past. With reduced motion it's all a jump.
const GLIDE_PX = 240
const GLIDE_MS = 180

const easeOut = (t) => 1 - (1 - t) ** 3

function backToTop() {
  const from = window.scrollY
  if (from <= 0) return

  const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches
  const glide = reduced ? 0 : Math.min(from, GLIDE_PX)
  window.scrollTo(0, glide)
  if (glide === 0) return

  // Timed from the first frame: its timestamp can be earlier than now.
  let begin = null
  const step = (now) => {
    begin ??= now
    const t = Math.min((now - begin) / GLIDE_MS, 1)
    window.scrollTo(0, glide * (1 - easeOut(t)))
    if (t < 1) requestAnimationFrame(step)
  }
  requestAnimationFrame(step)
}

export const Player = {
  mounted() {
    this.video = this.el
    this.lastReport = 0

    if (!this.video.canPlayType("application/vnd.apple.mpegurl")) {
      this.el.closest(".screen__frame")?.classList.add("screen__frame--unsupported")
    }

    this.onTime = () => {
      if (!this.video.paused && Date.now() - this.lastReport >= REPORT_EVERY_MS) this.report(false)
    }
    this.onPause = () => { if (!this.video.ended) this.report(false) }
    this.onEnded = () => this.report(true)
    this.onHide = () => this.beacon()

    this.video.addEventListener("timeupdate", this.onTime)
    this.video.addEventListener("pause", this.onPause)
    this.video.addEventListener("ended", this.onEnded)
    window.addEventListener("pagehide", this.onHide)

    this.handleEvent("player:load", ({src, start, item, poster, autoplay}) => {
      this.report(false)
      this.setPoster(poster)
      this.load(src, start, item, autoplay)
      backToTop()
    })

    const {src, start, item, autoplay} = this.el.dataset
    this.load(src, parseFloat(start || "0"), item, autoplay === "true")
  },

  // The element is ignored by page updates, so a new title's cover (the
  // episode's still, as in the list) is set here, before its stream loads.
  setPoster(poster) {
    if (poster) this.video.poster = poster
    else this.video.removeAttribute("poster")
  },

  load(src, start, item, autoplay) {
    this.item = item
    this.lastReport = Date.now()
    if (!src) {
      this.video.removeAttribute("src")
      this.video.load()
      return
    }

    this.video.src = src
    this.video.addEventListener("loadedmetadata", () => {
      if (start > 0 && start < this.video.duration - 5) this.video.currentTime = start
      if (autoplay) this.video.play().catch(() => {})
    }, {once: true})
  },

  position() {
    const {currentTime, duration} = this.video
    if (!this.item || !(currentTime > 0) || !Number.isFinite(duration)) return null
    return {item: this.item, position: currentTime, duration}
  },

  report(ended) {
    const position = this.position()
    if (!position) return
    this.lastReport = Date.now()
    this.pushEvent("progress", {...position, ended})
  },

  beacon() {
    const position = this.position()
    if (!position) return
    const body = new Blob([JSON.stringify({...position, ended: this.video.ended})], {type: "application/json"})
    navigator.sendBeacon("/progress", body)
  },

  destroyed() {
    this.beacon()
    window.removeEventListener("pagehide", this.onHide)
  },
}
