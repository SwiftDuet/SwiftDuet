import { DialogsWindow } from "./DialogsWindow.js"

/** @param {string} id */
const element = (id) => /** @type {any} */ (document.getElementById(id))

const buttonList = element("buttons")
const fieldList = element("fields")

/**
 * Adds a row to the list of fields.
 *
 * @param {string} title
 * @param {string} initialValue
 * @param {boolean} hideCharacters
 */
function addField(title = "", initialValue = "", hideCharacters = false) {
  const row = document.createElement("li")
  row.innerHTML = `
    <input class="title" placeholder="No title">
    <input class="initialValue" placeholder="Empty">
    <label class="inline"><input type="checkbox"> Hide the characters</label>
    <button>Remove</button>`
  row.querySelector(".title").value = title
  row.querySelector(".initialValue").value = initialValue
  row.querySelector("input[type=checkbox]").checked = hideCharacters
  row.querySelector("button").onclick = () => row.remove()
  fieldList.append(row)
}

/** Fields currently configured in the field list. */
const fields = () =>
  [...fieldList.querySelectorAll("li")].map((row) => ({
    title: row.querySelector(".title").value,
    initialValue: row.querySelector(".initialValue").value,
    hideCharacters: row.querySelector("input[type=checkbox]").checked,
  }))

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

/** Button rows currently in the button list. */
const rows = () => [...buttonList.querySelectorAll("li")]

/**
 * Fills the form.
 *
 * @param {{ title: string, message: string, fields?: [string, string, boolean?][], buttons: string[], cancel?: number }} dialog
 */
function fill(dialog) {
  element("title").value = dialog.title
  element("message").value = dialog.message
  fieldList.replaceChildren()
  for (const [title, initialValue, hideCharacters] of dialog.fields ?? []) {
    addField(title, initialValue, hideCharacters)
  }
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
    fields: [["Name", "Holidays"]],
    buttons: ["Cancel", "Rename"],
    cancel: 0,
  },
  signIn: {
    title: "Sign in to the library",
    message: "The Tab key goes from one field to the other.",
    fields: [["Username", ""], ["Password", "", true]],
    buttons: ["Cancel", "Sign In"],
    cancel: 0,
  },
  untitledField: {
    title: "What's the album's name?",
    message: "The field has no title of its own.",
    fields: [["", "Holidays"]],
    buttons: ["Cancel", "OK"],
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
    message: "The title is Desktop.shared.standardTexts.dialogTitle.",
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
element("addField").onclick = () => addField(`Field ${fields().length + 1}`)

element("present").onclick = () => {
  const cancelIndex = rows().findIndex((row) => row.querySelector("input[type=radio]").checked)
  const dismissAfter = element("dismissAfter").value
  DialogsWindow.presentModalDialog({
    title: element("title").value,
    message: element("message").value,
    fields: fields(),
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

element("standardTextsInPortuguese").onchange = () =>
  DialogsWindow.setStandardTextsInPortuguese(element("standardTextsInPortuguese").checked)
DialogsWindow.listen("standardTextsArePortuguese", (isPortuguese) => {
  element("standardTextsInPortuguese").checked = isPortuguese
})

element("setDialogTitle").onclick = () => DialogsWindow.setDialogTitle(element("dialogTitle").value)
DialogsWindow.listen("dialogTitle", (title) => {
  element("dialogTitle").value = title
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
