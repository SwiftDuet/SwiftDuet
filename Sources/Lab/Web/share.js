import { ShareWindow } from "./ShareWindow.js"

/** @param {string} id */
const element = (id) => /** @type {any} */ (document.getElementById(id))

/** @param {number[] | null} anchor */
const share = (anchor) =>
  ShareWindow.share(
    element("text").value,
    element("link").value,
    element("includesFiles").checked,
    element("title").value,
    anchor,
  )

element("share").onclick = () => {
  const { x, y, width, height } = element("share").getBoundingClientRect()
  share([x, y, width, height])
}
element("shareFromPointer").onclick = () => share(null)
element("chooseFiles").onclick = () => ShareWindow.chooseFiles()
element("cancelSoon").onclick = () => ShareWindow.cancelSoon()
element("clearEvents").onclick = () => ShareWindow.clearEvents()

ShareWindow.listen("isAvailable", (isAvailable) => {
  element("availability").textContent = isAvailable ? "available" : "unavailable on this system"
})

ShareWindow.listen("fileNames", (names) => {
  element("files").textContent = names.join(", ")
})

ShareWindow.listen("events", (events) => {
  const list = element("events")
  list.replaceChildren(
    ...events.map((event) => {
      const item = document.createElement("li")
      item.textContent = event
      return item
    }),
  )
  list.scrollTop = list.scrollHeight
})
