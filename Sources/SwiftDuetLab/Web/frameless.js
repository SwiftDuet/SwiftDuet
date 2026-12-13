import { FramelessWindow } from "./FramelessWindow.js"

FramelessWindow.listen("sizeText", (text) => {
  /** @type {HTMLElement} */ (document.getElementById("size")).textContent = text
})
