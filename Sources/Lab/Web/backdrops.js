import { BackdropsWindow } from "./BackdropsWindow.js"

const frameless = /** @type {HTMLInputElement} */ (document.getElementById("frameless"))

for (const button of /** @type {NodeListOf<HTMLElement>} */ (document.querySelectorAll("[data-backdrop]"))) {
  button.onclick = () => BackdropsWindow.show(button.dataset.backdrop ?? "", frameless.checked)
}
