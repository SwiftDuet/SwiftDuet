import { OverlayWindow } from "./OverlayWindow.js"

/** @param {string} id */
const element = (id) => /** @type {HTMLElement} */ (document.getElementById(id))

const slot = element("slot")
const shown = /** @type {HTMLInputElement} */ (element("shown"))

const video = element("video")

/** Tells the window where the empty elements are, so that the calendar and the video player cover them. */
const place = () => {
  const rect = slot.getBoundingClientRect()
  OverlayWindow.place(rect.x, rect.y, rect.width, rect.height)
  if (!video.hidden) {
    const rect = video.getBoundingClientRect()
    OverlayWindow.placeVideo(rect.x, rect.y, rect.width, rect.height)
  }
}

// The elements change size when the calendar's size arrives, and can move, without changing size, when the window does.
const observer = new ResizeObserver(place)
observer.observe(slot)
observer.observe(video)
addEventListener("resize", place)

OverlayWindow.listen("isSupported", (isSupported) => {
  element("supported").hidden = !isSupported
  element("unsupported").hidden = isSupported
  element("stage").hidden = !isSupported
})

// The element has the calendar's size, which only Swift knows.
OverlayWindow.listen("calendarWidth", (width) => {
  slot.style.width = `${width}px`
})
OverlayWindow.listen("calendarHeight", (height) => {
  slot.style.height = `${height}px`
})

OverlayWindow.listen("chosenDate", (date) => {
  element("date").textContent = date || "—"
})

OverlayWindow.listen("calendarName", (name) => {
  element("name").textContent = name
})

OverlayWindow.listen("hasVideo", (hasVideo) => {
  video.hidden = !hasVideo
  element("player").hidden = !hasVideo
})

OverlayWindow.listen("videoNote", (note) => {
  element("videoNote").textContent = note
})

OverlayWindow.listen("videoProblem", (problem) => {
  element("problem").textContent = problem
})

element("choose").onclick = () => OverlayWindow.chooseVideo()
shown.onchange = () => OverlayWindow.setCalendarShown(shown.checked)
