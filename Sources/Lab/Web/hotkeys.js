import { HotkeysWindow } from "./HotkeysWindow.js"

/** @param {string} id */
const element = (id) => /** @type {any} */ (document.getElementById(id))

element("register").onclick = () => HotkeysWindow.registerGlobalHotkey(element("choice").value)
element("remove").onclick = () => HotkeysWindow.removeGlobalHotkey()
element("answers").onchange = () => HotkeysWindow.setAnswersGlobalHotkey(element("answers").checked)
element("hideWindow").onclick = () => HotkeysWindow.hideWindow()
element("openSecondWindow").onclick = () => HotkeysWindow.openSecondWindow()
element("clearEvents").onclick = () => HotkeysWindow.clearEvents()

addEventListener("keydown", (event) => {
  if (["Meta", "Control", "Alt", "Shift"].includes(event.key)) {
    return
  }
  const isFunctionKey = /^F\d+$/.test(event.key)
  if (event.metaKey || event.ctrlKey || event.altKey || isFunctionKey) {
    const modifiers = [
      event.metaKey && "Meta",
      event.ctrlKey && "Control",
      event.altKey && "Alt",
      event.shiftKey && "Shift",
    ].filter(Boolean)
    HotkeysWindow.pageDidSee([...modifiers, event.code].join("+"))
  }
})

HotkeysWindow.listen("answersGlobalHotkey", (answers) => {
  element("answers").checked = answers
})

HotkeysWindow.listen("isSecond", (isSecond) => {
  element("openSecondWindow").hidden = isSecond
})

HotkeysWindow.listen("choices", (choices) => {
  element("choice").replaceChildren(...choices.map((choice) => new Option(choice)))
})

HotkeysWindow.listen("events", (events) => {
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
