import { OpacityWindow } from "./OpacityWindow.js"

/** @param {string} id */
const element = (id) => /** @type {HTMLInputElement} */ (document.getElementById(id))

element("opacity").oninput = () => OpacityWindow.setOpacity(Number(element("opacity").value) / 100)
element("showFaded").onclick = () => OpacityWindow.showFaded()

OpacityWindow.listen("opacityText", (text) => {
  element("opacityText").textContent = text
})
