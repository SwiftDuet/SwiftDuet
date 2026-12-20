import { DropWindow } from "./DropWindow.js"

/** @param {string} id */
const element = (id) => /** @type {HTMLElement} */ (document.getElementById(id))

element("clear").onclick = () => DropWindow.clear()

DropWindow.listen("drops", (drops) => {
  element("drops").replaceChildren(...drops.map((drop) => {
    const item = document.createElement("li")
    item.textContent = drop
    return item
  }))
})

// DIAGNOSTIC (temporary): what the page sees of a drag. It keeps the web engine from opening what is dropped.
const pane = () => element("diagnostic")
const add = (text) => { pane().textContent += "\n" + text }
const describe = (event) => {
  const transfer = event.dataTransfer
  if (transfer === null) return `${event.type}: no dataTransfer`
  const lines = [
    `${event.type}: types ${JSON.stringify([...transfer.types])}`
      + ` effectAllowed ${transfer.effectAllowed} dropEffect ${transfer.dropEffect}`,
  ]
  for (const file of transfer.files) lines.push(`  file ${JSON.stringify(file.name)} ${file.type || "(no type)"} ${file.size} bytes`)
  for (const item of transfer.items) lines.push(`  item ${item.kind} ${item.type || "(no type)"}`)
  if (event.type === "drop") {
    for (const type of transfer.types) {
      if (type !== "Files") lines.push(`  ${type}: ${JSON.stringify(transfer.getData(type).slice(0, 200))}`)
    }
  }
  return lines.join("\n")
}
let lastOver = ""
document.addEventListener("dragenter", (event) => {
  if (event.relatedTarget === null) pane().textContent = describe(event)
}, true)
// After be.js, which sets dropEffect: shows where the drag is and what the page answers, once per change.
document.addEventListener("dragover", (event) => {
  event.preventDefault()
  const zone = event.target instanceof Element ? event.target.closest("[data-be-drop]") : null
  const over = `dragover: zone ${zone === null ? "none" : zone.getAttribute("data-be-drop")}`
    + ` dropEffect ${event.dataTransfer?.dropEffect} effectAllowed ${event.dataTransfer?.effectAllowed}`
  if (over !== lastOver) add(over)
  lastOver = over
})
document.addEventListener("dragleave", (event) => {
  if (event.relatedTarget === null) add("dragleave: left the page")
}, true)
// Before be.js, on the window, so that it shows even if be.js fails.
window.addEventListener("drop", (event) => add(describe(event)), true)
document.addEventListener("drop", (event) => {
  event.preventDefault()
  add("drop: be.js has handled it")
})
window.addEventListener("error", (event) => add(`error: ${event.message}`))
window.addEventListener("unhandledrejection", (event) => add(`unhandled rejection: ${event.reason}`))
