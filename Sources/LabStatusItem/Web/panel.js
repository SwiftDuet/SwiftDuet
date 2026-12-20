import { PanelWindow } from "./PanelWindow.js"

/** @param {string} id */
const element = (id) => /** @type {HTMLElement} */ (document.getElementById(id))

PanelWindow.listen("openingTime", (time) => {
  element("openingTime").textContent = time == null ? "…" : `${time.toFixed(0)} ms`
})

PanelWindow.listen("openings", (openings) => {
  element("openings").textContent = `no. ${openings}`
})
