import { FullScreenWindow } from "./FullScreenWindow.js"

/** @param {string} id */
const element = (id) => /** @type {any} */ (document.getElementById(id))

element("toggleFullScreen").onclick = () => FullScreenWindow.toggleFullScreen()
element("enterAndExit").onclick = () => FullScreenWindow.enterAndExit()
element("maximizeWindow").onclick = () => FullScreenWindow.maximizeWindow()
element("minimizeWindow").onclick = () => FullScreenWindow.minimizeWindow()
element("restoreWindow").onclick = () => FullScreenWindow.restoreWindow()
element("closeWindow").onclick = () => FullScreenWindow.closeWindow()
element("openSecondWindow").onclick = () => FullScreenWindow.openSecondWindow()
element("clearEvents").onclick = () => FullScreenWindow.clearEvents()

FullScreenWindow.listen("state", (state) => {
  element("state").textContent = state
})

FullScreenWindow.listen("isSecond", (isSecond) => {
  element("openSecondWindow").hidden = isSecond
})

FullScreenWindow.listen("events", (events) => {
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
