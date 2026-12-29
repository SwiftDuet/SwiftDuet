import { BackdropWindow } from "./BackdropWindow.js"

BackdropWindow.listen("name", (name) => {
  const title = document.getElementById("name")
  if (title) {
    title.textContent = name
  }
})
