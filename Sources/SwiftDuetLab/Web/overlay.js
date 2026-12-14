import { OverlayWindow } from "./OverlayWindow.js"

/** @param {string} id */
const element = (id) => /** @type {HTMLElement} */ (document.getElementById(id))

const slot = element("slot")
const shown = /** @type {HTMLInputElement} */ (element("shown"))

/** Tells the window where the empty element is, so that the calendar covers it. */
const place = () => {
  const rect = slot.getBoundingClientRect()
  OverlayWindow.place(rect.x, rect.y, rect.width, rect.height)
}

// The element changes size when the calendar's size arrives, and moves, without changing size, when the window does.
new ResizeObserver(place).observe(slot)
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

shown.onchange = () => OverlayWindow.setCalendarShown(shown.checked)
