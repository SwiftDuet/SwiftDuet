import { NotificationsWindow } from "./NotificationsWindow.js"

/** @param {string} id */
const element = (id) => /** @type {any} */ (document.getElementById(id))

element("post").onclick = () =>
  NotificationsWindow.post(
    element("id").value,
    element("title").value,
    element("body").value,
    element("hasButtons").checked,
    element("hasImage").checked,
    element("playsSound").checked,
  )
element("remove").onclick = () => NotificationsWindow.remove(element("id").value)
element("removeAll").onclick = () => NotificationsWindow.removeAll()
element("requestPermission").onclick = () => NotificationsWindow.requestPermission()
element("clearEvents").onclick = () => NotificationsWindow.clearEvents()

NotificationsWindow.listen("events", (events) => {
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
