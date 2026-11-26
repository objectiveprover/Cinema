// The video player: Safari plays the HLS stream natively, with its own
// controls (captions and audio menus, AirPlay, picture in picture).
//
// The hook resumes where the title was left, reports the position to the
// page every 10 s, on pause and at the end, and sends a last report with
// sendBeacon when the tab goes away.

const REPORT_EVERY_MS = 10_000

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

    this.handleEvent("player:load", ({src, start, item, autoplay}) => {
      this.report(false)
      this.load(src, start, item, autoplay)
    })

    const {src, start, item, autoplay} = this.el.dataset
    this.load(src, parseFloat(start || "0"), item, autoplay === "true")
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
