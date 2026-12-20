import { DropWindow } from "./DropWindow.js"

/** @param {string} id */
const element = (id) => /** @type {HTMLElement} */ (document.getElementById(id))

element("clear").onclick = () => DropWindow.clear()

DropWindow.listen("lastImage", (url) => {
  const image = /** @type {HTMLImageElement} */ (element("lastImage"))
  image.hidden = url === null
  if (url !== null) image.src = url
})

DropWindow.listen("drops", (drops) => {
  element("drops").replaceChildren(...drops.map((drop) => {
    const item = document.createElement("li")
    item.textContent = drop
    return item
  }))
})
