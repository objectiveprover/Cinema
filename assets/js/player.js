// The video player: Safari plays the HLS stream natively, with its own
// controls (captions and audio menus, AirPlay, picture in picture).
//
// The hook resumes where the title was left, reports the position to the
// page every 10 s, on pause and at the end, and sends a last report with
// sendBeacon when the tab goes away.
//
// A title split over several files plays one part at a time: `offset` is
// the seconds before the part, `total` the whole title's duration, and
// `last` whether it's the last part. Positions are reported in the whole
// title; a part that isn't the last pushes `part_ended`, and the page loads
// the next one.
//
// Subtitles: the page picks a track by name with `player:subtitles` (null
// turns them off). A track the stream doesn't have (one just downloaded)
// comes with a new stream, loaded where the video was. The hook tells the
// page which track is on screen, also when it's changed from Safari's menu.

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
    this.onEnded = () => {
      if (this.part.last) return this.report(true)
      this.report(false)
      this.pushEvent("part_ended", {})
    }
    this.onHide = () => this.beacon()

    this.video.addEventListener("timeupdate", this.onTime)
    this.video.addEventListener("pause", this.onPause)
    this.video.addEventListener("ended", this.onEnded)
    window.addEventListener("pagehide", this.onHide)

    this.onTracksChanged = () => this.reportSubtitles()
    this.onTrackAdded = () => this.applyWanted()
    this.video.textTracks.addEventListener("change", this.onTracksChanged)
    this.video.textTracks.addEventListener("addtrack", this.onTrackAdded)
    this.video.textTracks.addEventListener("removetrack", this.onTracksChanged)

    this.handleEvent("player:subtitles", ({label, src}) => this.showSubtitles(label, src))

    // `resume`: another version of the title in the player, which goes on
    // from where it is, playing if it was.
    this.handleEvent("player:load", ({src, start, item, poster, autoplay, resume, offset, total, last}) => {
      const here = resume && item === this.item ? this.position() : null
      const playing = here !== null && !this.video.paused
      const part = {offset: offset || 0, total: total || null, last: last !== false}
      this.report(false)
      this.setPoster(poster)
      // Another version goes on from the same moment of the title.
      const from = here ? Math.max(here.position - part.offset, 0) : start
      this.load(src, from, item, autoplay || playing, part)
      if (!(part.offset > 0)) backToTop()
    })

    const {src, start, item, autoplay, offset, total, last} = this.el.dataset
    this.load(src, parseFloat(start || "0"), item, autoplay === "true", {
      offset: parseFloat(offset || "0"),
      total: total ? parseFloat(total) : null,
      last: last !== "false",
    })
  },

  // The element is ignored by page updates, so a new title's cover (the
  // episode's still, as in the list) is set here, before its stream loads.
  setPoster(poster) {
    if (poster) this.video.poster = poster
    else this.video.removeAttribute("poster")
  },

  subtitleTracks() {
    return Array.from(this.video.textTracks).filter((t) => t.kind !== "metadata" && t.kind !== "chapters")
  },

  setSubtitles(label) {
    for (const track of this.subtitleTracks()) track.mode = track.label === label ? "showing" : "disabled"
  },

  showSubtitles(label, src) {
    if (label === null || this.subtitleTracks().some((t) => t.label === label)) {
      this.wanted = undefined
      this.setSubtitles(label)
      this.reportSubtitles()
      return
    }
    if (!src || !this.video.currentSrc) return

    // Not in this stream: the same video again, from where it is, with it.
    const {currentTime, paused} = this.video
    this.load(src, currentTime, this.item, !paused)
    this.wanted = label
  },

  // Safari adds a new stream's tracks one by one, and picks its default
  // among them: the one asked for wins whenever it's there, until the next
  // title or choice.
  applyWanted() {
    if (this.wanted === undefined) return
    if (this.subtitleTracks().some((t) => t.label === this.wanted)) this.setSubtitles(this.wanted)
  },

  reportSubtitles() {
    const showing = this.subtitleTracks().find((t) => t.mode === "showing")
    const label = showing ? showing.label : null
    if (label === this.reported) return
    this.reported = label
    this.pushEvent("subtitles_showing", {label})
  },

  load(src, start, item, autoplay, part = this.part) {
    this.item = item
    this.part = part || {offset: 0, total: null, last: true}
    this.wanted = undefined
    this.lastReport = Date.now()
    if (!src) {
      this.video.removeAttribute("src")
      this.video.load()
      return
    }

    this.video.src = src
    this.video.addEventListener("loadedmetadata", () => {
      if (start > 0 && start < this.video.duration - 5) this.video.currentTime = start
      this.applyWanted()
      if (autoplay) this.video.play().catch(() => {})
    }, {once: true})
    this.video.addEventListener("canplay", () => this.applyWanted(), {once: true})
  },

  position() {
    const {currentTime, duration} = this.video
    if (!this.item || !(currentTime > 0) || !Number.isFinite(duration)) return null
    const {offset, total} = this.part
    return {item: this.item, position: offset + currentTime, duration: total || offset + duration}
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
    const ended = this.video.ended && this.part.last
    const body = new Blob([JSON.stringify({...position, ended})], {type: "application/json"})
    navigator.sendBeacon("/progress", body)
  },

  destroyed() {
    this.beacon()
    window.removeEventListener("pagehide", this.onHide)
    this.video.textTracks.removeEventListener("change", this.onTracksChanged)
    this.video.textTracks.removeEventListener("addtrack", this.onTrackAdded)
    this.video.textTracks.removeEventListener("removetrack", this.onTracksChanged)
  },
}
