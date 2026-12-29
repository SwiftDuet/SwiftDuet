import { StartWindow } from "./StartWindow.js"

/** @param {string} id */
const element = (id) => /** @type {HTMLElement} */ (document.getElementById(id))

element("openDialogs").onclick = () => StartWindow.openDialogs()
element("openBrowser").onclick = () => StartWindow.openBrowser()
element("openFrameless").onclick = () => StartWindow.openFrameless()
element("openSecrets").onclick = () => StartWindow.openSecrets()
element("openShapes").onclick = () => StartWindow.openShapes()
element("openOverlays").onclick = () => StartWindow.openOverlays()
element("openOpacity").onclick = () => StartWindow.openOpacity()
element("openDrop").onclick = () => StartWindow.openDrop()
element("openAppearance").onclick = () => StartWindow.openAppearance()
element("openBackdrops").onclick = () => StartWindow.openBackdrops()
element("openNotifications").onclick = () => StartWindow.openNotifications()
element("openShare").onclick = () => StartWindow.openShare()
element("openHotkeys").onclick = () => StartWindow.openHotkeys()
element("openFullScreen").onclick = () => StartWindow.openFullScreen()
element("openStatusItem").onclick = () => StartWindow.openStatusItem()
