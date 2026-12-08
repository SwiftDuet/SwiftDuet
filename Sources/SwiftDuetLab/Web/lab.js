import { DialogsWindow } from "./DialogsWindow.js"

/** @param {string} id */
const element = (id) => /** @type {any} */ (document.getElementById(id))

const buttonList = element("buttons")

/**
 * Adds a row to the list of buttons.
 *
 * @param {string} title
 * @param {boolean} isCancel
 */
function addButton(title, isCancel = false) {
  const row = document.createElement("li")
  row.innerHTML = `
    <input>
    <label class="inline"><input type="radio" name="cancel"> Cancel action</label>
    <button>Remove</button>`
  row.querySelector("input").value = title
  row.querySelector("input[type=radio]").checked = isCancel
  row.querySelector("button").onclick = () => row.remove()
  buttonList.append(row)
}

/** The rows of the list of buttons. */
const rows = () => [...buttonList.querySelectorAll("li")]

/**
 * Fills the form.
 *
 * @param {{ title: string, message: string, input?: string, initialValue?: string, buttons: string[], cancel?: number }} dialog
 */
function fill(dialog) {
  element("title").value = dialog.title
  element("message").value = dialog.message
  element("input").value = dialog.input ?? "none"
  element("initialValue").value = dialog.initialValue ?? ""
  buttonList.replaceChildren()
  dialog.buttons.forEach((title, index) => addButton(title, index === dialog.cancel))
  if (dialog.cancel === undefined) {
    document.querySelector("input[name=cancel][value='']").checked = true
  }
}

const presets = {
  save: {
    title: "Save the changes to “Notes”?",
    message: "Your changes are lost if you don't save them.",
    buttons: ["Don't Save", "Cancel", "Save"],
    cancel: 1,
  },
  rename: {
    title: "Rename the album",
    message: "The new name is shown on every device.",
    input: "text",
    initialValue: "Holidays",
    buttons: ["Cancel", "Rename"],
    cancel: 0,
  },
  copies: {
    title: "How many copies?",
    message: "Whole numbers only; anything else gives nil.",
    input: "integer",
    initialValue: "1",
    buttons: ["Cancel", "Print"],
    cancel: 0,
  },
  scale: {
    title: "Scale",
    message: "The starting value is shown with your decimal separator.",
    input: "double",
    initialValue: "1.5",
    buttons: ["Cancel", "Apply"],
    cancel: 0,
  },
  noCancel: {
    title: "Choose one",
    message: "The Escape key does nothing, and closing the window runs no action.",
    buttons: ["Left", "Right"],
  },
  primaryCancels: {
    title: "The update is installed",
    message: "Return and Escape both choose OK.",
    buttons: ["OK"],
    cancel: 0,
  },
  noTitle: {
    title: "",
    message: "The title is Desktop.shared.defaultDialogTitle.",
    buttons: ["Cancel", "OK"],
    cancel: 0,
  },
  long: {
    title: "A long message",
    message: Array(12).fill("The dialog grows with its message, and wraps it at the dialog's width.").join(" "),
    buttons: ["Cancel", "OK"],
    cancel: 0,
  },
}

for (const button of document.querySelectorAll("[data-preset]")) {
  button.onclick = () => fill(presets[button.dataset.preset])
}

element("addButton").onclick = () => addButton(`Button ${rows().length + 1}`)

element("present").onclick = () => {
  const cancelIndex = rows().findIndex((row) => row.querySelector("input[type=radio]").checked)
  const dismissAfter = element("dismissAfter").value
  DialogsWindow.presentModalDialog({
    title: element("title").value,
    message: element("message").value,
    input: element("input").value,
    initialValue: element("initialValue").value === "" ? null : element("initialValue").value,
    buttons: rows().map((row) => row.querySelector("input").value),
    cancelIndex: cancelIndex >= 0 ? cancelIndex : null,
    runsBeforeAnyAction: element("beforeAnyAction").checked,
    presentAfter: Number(element("presentAfter").value) || 0,
    dismissAfter: dismissAfter === "" ? null : Number(dismissAfter),
    presentsTwice: element("presentsTwice").checked,
  })
}

element("acknowledgement").onclick = () =>
  DialogsWindow.presentAcknowledgement(element("title").value, element("message").value)
element("binaryOption").onclick = () =>
  DialogsWindow.presentBinaryOption(element("title").value, element("message").value)

element("setDefaultTitle").onclick = () => DialogsWindow.setDefaultDialogTitle(element("defaultTitle").value)
DialogsWindow.listen("defaultDialogTitle", (title) => {
  element("defaultTitle").value = title
})

for (const name of ["openFile", "openFiles", "openDirectory", "saveFile", "printPage", "clearEvents"]) {
  element(name).onclick = () => DialogsWindow[name]()
}

DialogsWindow.listen("events", (events) => {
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

fill(presets.save)
