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

// DIAGNOSTIC (temporary, not to commit): what the page sees of a drag, on dragenter and on drop. It keeps the web
// engine from opening what is dropped.
const describe = (event) => {
  const transfer = event.dataTransfer
  if (transfer === null) return `${event.type}: no dataTransfer`
  const lines = [`${event.type}: types ${JSON.stringify([...transfer.types])}`]
  for (const file of transfer.files) lines.push(`  file ${JSON.stringify(file.name)} ${file.type || "(no type)"} ${file.size} bytes`)
  for (const item of transfer.items) lines.push(`  item ${item.kind} ${item.type}`)
  if (event.type === "drop") {
    for (const type of transfer.types) {
      if (type !== "Files") lines.push(`  ${type}: ${JSON.stringify(transfer.getData(type).slice(0, 200))}`)
    }
  }
  return lines.join("\n")
}
document.addEventListener("dragenter", (event) => {
  if (event.relatedTarget === null) element("diagnostic").textContent = describe(event)
}, true)
document.addEventListener("dragover", (event) => event.preventDefault())
document.addEventListener("drop", (event) => {
  event.preventDefault()
  element("diagnostic").textContent += "\n" + describe(event)
}, true)
