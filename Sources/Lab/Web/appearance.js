import { AppearanceWindow } from "./AppearanceWindow.js"

/** @param {string} id */
const element = (id) => /** @type {any} */ (document.getElementById(id))

element("clearEvents").onclick = () => AppearanceWindow.clearEvents()

const dark = matchMedia("(prefers-color-scheme: dark)")

/** The page's `prefers-color-scheme`, `light` or `dark`. */
const scheme = () => (dark.matches ? "dark" : "light")

element("scheme").textContent = scheme()
dark.addEventListener("change", () => {
  element("scheme").textContent = scheme()
  AppearanceWindow.pageDidChangeColorScheme(scheme())
})

AppearanceWindow.listen("appearance", (appearance) => {
  element("appearance").textContent = appearance
})

AppearanceWindow.listen("events", (events) => {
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
