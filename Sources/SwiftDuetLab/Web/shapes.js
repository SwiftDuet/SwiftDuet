import { ShapesWindow } from "./ShapesWindow.js"

/** @param {string} id */
const element = (id) => /** @type {HTMLElement} */ (document.getElementById(id))
const radius = /** @type {HTMLInputElement} */ (element("radius"))

ShapesWindow.listen("sizeText", (text) => {
  element("size").textContent = text
})

ShapesWindow.listen("kind", (kind) => {
  for (const input of document.querySelectorAll("input[name=kind]")) {
    const radio = /** @type {HTMLInputElement} */ (input)
    radio.checked = radio.value === kind
  }
  radius.disabled = kind !== "circular" && kind !== "continuous"
})

ShapesWindow.listen("radius", (value) => {
  radius.value = String(value)
  element("radiusText").textContent = `${value} pt`
})

element("kinds").onchange = (event) => {
  const radio = /** @type {HTMLInputElement} */ (event.target)
  ShapesWindow.setKind(/** @type {any} */ (radio.value))
}

radius.oninput = () => ShapesWindow.setRadius(Number(radius.value))
