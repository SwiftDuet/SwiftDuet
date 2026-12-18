import { SecretsWindow } from "./SecretsWindow.js"

/** @param {string} id */
const element = (id) => /** @type {any} */ (document.getElementById(id))

element("save").onclick = () => SecretsWindow.save(element("key").value, element("value").value)
element("read").onclick = () => SecretsWindow.read(element("key").value)
element("remove").onclick = () => SecretsWindow.remove(element("key").value)
element("listKeys").onclick = () => SecretsWindow.listKeys()
element("removeAll").onclick = () => SecretsWindow.removeAll()
element("clearEvents").onclick = () => SecretsWindow.clearEvents()

SecretsWindow.listen("keys", (keys) => {
  element("keys").textContent = keys.length == 0 ? "none" : keys.join(", ")
})

SecretsWindow.listen("events", (events) => {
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
