import { OverlayWindow } from "./OverlayWindow.js"

/** @param {string} id */
const element = (id) => /** @type {HTMLElement} */ (document.getElementById(id))

const slot = element("slot")
const shown = /** @type {HTMLInputElement} */ (element("shown"))

const video = element("video")

/** Reports the placeholder bounds to the host window so the native calendar and video overlays track them. */
const place = () => {
  const rect = slot.getBoundingClientRect()
  OverlayWindow.place(rect.x, rect.y, rect.width, rect.height)
  const videoRect = video.getBoundingClientRect()
  OverlayWindow.placeVideo(videoRect.x, videoRect.y, videoRect.width, videoRect.height)
}

// Placeholder elements resize when calendar dimensions arrive and shift position when the window resizes.
const observer = new ResizeObserver(place)
observer.observe(slot)
observer.observe(video)
addEventListener("resize", place)

OverlayWindow.listen("isSupported", (isSupported) => {
  element("supported").hidden = !isSupported
  element("unsupported").hidden = isSupported
  element("stage").hidden = !isSupported
})

// Match the calendar placeholder size to the native control dimensions reported by Swift.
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

OverlayWindow.listen("videoNote", (note) => {
  element("videoNote").textContent = note
})

OverlayWindow.listen("videoProblem", (problem) => {
  element("problem").textContent = problem
})

element("choose").onclick = () => OverlayWindow.chooseVideo()
shown.onchange = () => OverlayWindow.setCalendarShown(shown.checked)
