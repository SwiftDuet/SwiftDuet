import { BrowserWindow } from "./BrowserWindow.js"

/** @param {string} id */
const element = (id) => /** @type {any} */ (document.getElementById(id))

for (const button of document.querySelectorAll("[data-url]")) {
  button.onclick = () => {
    element("url").value = /** @type {HTMLElement} */ (button).dataset.url
  }
}
element("openExternally").onclick = () => BrowserWindow.openExternally(element("url").value)

element("listen").onclick = () =>
  BrowserWindow.startListening(element("path").value, Number(element("timeout").value) || 60)
element("cancelListening").onclick = () => BrowserWindow.cancelListening()
element("openRedirectURI").onclick = () => BrowserWindow.openRedirectURI(element("query").value)
element("clearEvents").onclick = () => BrowserWindow.clearEvents()

BrowserWindow.listen("redirectURI", (uri) => {
  element("redirectURI").textContent = uri ?? "none"
  element("curl").textContent = `curl -i '${uri ?? "<redirect URI>"}?code=from-curl'`
  element("openRedirectURI").disabled = uri == null
  element("cancelListening").disabled = uri == null
  element("listen").disabled = uri != null
})

BrowserWindow.listen("events", (events) => {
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

element("url").value = "https://www.swift.org"
