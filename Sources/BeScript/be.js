/**
 * @file be.js: JavaScript runtime injected at document start in the main frame of every page.
 *
 * Exposes the global `be` object, which forms the page's interface to SwiftDuet:
 *
 * ```js
 * be.ready                                                 // resolves once initial state arrives
 * be.state.count                                           // read-only synced state
 * const stop = be.listen("count", v => …)                  // called immediately (if set) and on every change
 * await be.invoke("click", { direction: "up" })            // resolves with return value; rejects with BeError
 * const unanswer = be.answer("canClose", async args => …)  // answers a question from Swift
 * ```
 *
 * Also enables window dragging on elements marked with `data-be-drag`, and, in a window that accepts file drops, the
 * drop zones marked with `data-be-drop`: the zone under a drag carrying files has the attribute `data-be-drop-active`,
 * and files dropped on it reach Swift with the zone's name.
 *
 * Compiled into `Sources/SwiftDuet/Bridge/BeScript.swift` by `Sources/BeScript/Sync.py` (which strips comments and wraps
 * the script after the platform channel snippet declaring `postMessage` ({@link PostMessage}), `connect`
 * ({@link Connect}) and `postFiles` ({@link PostFiles})). Re-run `Sync.py` after editing this file.
 *
 * Message formats follow appendix A.8 of `Documentation/ArchitectureDesign.md`.
 */

/**
 * Sends a JSON-encoded message to Swift. Declared by the platform channel snippet prepended at runtime.
 *
 * @callback PostMessage
 * @param {string} text - Serialised JSON message.
 * @returns {void}
 */

/**
 * Registers the receiver called with parsed messages from Swift. Declared by the platform channel snippet prepended at
 * runtime.
 *
 * @callback Connect
 * @param {(message: IncomingMessage) => void} receive - Handler invoked for each incoming message from Swift.
 * @returns {void}
 */

/**
 * Sends a JSON-encoded `drop` message to Swift with the dropped `File` objects, whose paths the platform adds, or is
 * `null`. Declared by the platform channel snippet prepended at runtime: a function on Windows, where the page receives
 * the drag's events and WebView2's `postMessageWithAdditionalObjects` gives the files' paths, in a window that accepts
 * file drops; `null` on macOS and Linux, where Swift takes the drag before the page and sends `fileDrag` and
 * `fileDrop` messages instead, and in a window that doesn't accept file drops.
 *
 * @callback PostFiles
 * @param {string} text - Serialised JSON `drop` message.
 * @param {File[]} files - The dropped files.
 * @returns {void}
 */

/**
 * Error payload transmitted across the bridge.
 *
 * @typedef {object} ErrorFields
 * @property {string} type - Error class/type name (Swift or JavaScript).
 * @property {string} message - Human-readable error description.
 */

/**
 * State update snapshot from Swift (`{"t":"tell","values":{"count":3}}`). The initial reply to `hello` includes all
 * exposed state.
 *
 * @typedef {object} TellMessage
 * @property {"tell"} t
 * @property {Record<string, unknown>} values - Updated property values keyed by name.
 */

/**
 * Question sent from Swift to a handler registered with `be.answer`: `{"t":"ask","id":3,"name":"canClose","args":{}}`.
 *
 * @typedef {object} AskMessage
 * @property {"ask"} t
 * @property {number} id - Question sequence ID assigned by Swift and echoed in the response.
 * @property {string} name - Question name.
 * @property {Record<string, unknown>} args - Question arguments keyed by name.
 */

/**
 * Reply to an invocation, matching its request `id` (without a `t` field): `{"id":7,"ok":null}` or
 * `{"id":7,"error":{"type":"FileNotFound","message":"…"}}`.
 *
 * @typedef {object} ReplyMessage
 * @property {undefined} [t]
 * @property {number} id - Invocation ID assigned by this runtime.
 * @property {unknown} [ok] - Return value on success.
 * @property {ErrorFields} [error] - Error details on failure.
 */

/**
 * A drag carrying files, which Swift took before the page, moved over the page (`{"t":"fileDrag","x":12,"y":40}`) or
 * left it (`{"t":"fileDrag"}`). Sent on macOS and Linux.
 *
 * @typedef {object} FileDragMessage
 * @property {"fileDrag"} t
 * @property {number} [x] - Horizontal position in the viewport, in CSS pixels; absent when the drag left.
 * @property {number} [y] - Vertical position in the viewport, in CSS pixels; absent when the drag left.
 */

/**
 * Files dropped at a point, which Swift keeps until the page replies with the drop zone there:
 * `{"t":"fileDrop","id":4,"x":12,"y":40}`. Sent on macOS and Linux.
 *
 * @typedef {object} FileDropMessage
 * @property {"fileDrop"} t
 * @property {number} id - Drop ID assigned by Swift and echoed in the `drop` reply.
 * @property {number} x - Horizontal position in the viewport, in CSS pixels.
 * @property {number} y - Vertical position in the viewport, in CSS pixels.
 */

/**
 * A request for the bytes of a file that the page posted with a `drop` message, on Windows, whose path didn't come with
 * it, such as an image dragged from a browser: `{"t":"fileData","batch":2,"index":0}`.
 *
 * @typedef {object} FileDataMessage
 * @property {"fileData"} t
 * @property {number} batch - The `batch` of the `drop` message that posted the file.
 * @property {number} index - The file's place among the files posted.
 */

/**
 * @typedef {TellMessage | AskMessage | ReplyMessage | FileDragMessage | FileDropMessage | FileDataMessage}
 *   IncomingMessage
 */

/**
 * In-flight `be.invoke` call awaiting its reply.
 *
 * @typedef {object} PendingCall
 * @property {(value: unknown) => void} resolve - Resolves the promise returned by `be.invoke`.
 * @property {(error: BeError) => void} reject - Rejects it.
 */

/**
 * Registration record for a `be.answer` handler. Compared by object identity so removing the same registration twice,
 * or after it has been replaced, is a no-op.
 *
 * @typedef {object} AnswerEntry
 * @property {(args: Record<string, unknown>) => unknown} handler - Produces a value or promise answering the question.
 */

/**
 * Serialises and sends a message to Swift.
 *
 * @param {object} message - JSON-serialisable message object.
 * @returns {void}
 */
const send = message => postMessage(JSON.stringify(message));

/**
 * Backing store of frozen property values from received `tell` messages. Uses a null prototype so `Object.prototype`
 * names never collide with exposed state properties.
 *
 * @type {Record<string, unknown>}
 */
const state = Object.create(null);

/**
 * Listeners registered via `be.listen`, keyed by property name.
 *
 * @type {Map<string, Set<(value: unknown) => void>>}
 */
const listeners = new Map();

/**
 * In-flight `be.invoke` calls awaiting a reply, keyed by request ID.
 *
 * @type {Map<number, PendingCall>}
 */
const pending = new Map();

/**
 * Question handlers registered via `be.answer`, keyed by question name.
 *
 * @type {Map<string, AnswerEntry>}
 */
const answers = new Map();

/**
 * Sequence ID for the next invocation.
 *
 * @type {number}
 */
let nextID = 1;

/**
 * Whether the initial `tell` message has arrived and resolved {@link ready}.
 *
 * @type {boolean}
 */
let isReady = false;

/**
 * Resolves {@link ready}.
 *
 * @type {() => void}
 */
let markReady;

/**
 * `be.ready`: resolves when initial state arrives with the first `tell` message.
 *
 * @type {Promise<void>}
 */
const ready = new Promise(resolve => { markReady = resolve; });

/**
 * `be.BeError`: rejection error produced when an invoked Swift method throws or the invocation violates the protocol.
 *
 * @example
 * try {
 *   await be.invoke("open", { path });
 * } catch (error) {
 *   if (error instanceof be.BeError && error.type === "FileNotFound") showMissing(path);
 * }
 */
class BeError extends Error {
  /**
   * Creates an error with the given type and message.
   *
   * @param {string} type - Error type name (typically the Swift error type).
   * @param {string} message - Error description.
   */
  constructor(type, message) {
    super(message);
    this.name = "BeError";
    /**
     * Error type name (typically the Swift error type).
     *
     * @type {string}
     */
    this.type = type;
  }
}

/**
 * Recursively freezes a JSON value so callers cannot mutate synced state.
 *
 * @template T
 * @param {T} value - Value parsed from JSON.
 * @returns {T} The frozen value.
 */
const freeze = value => {
  if (value !== null && typeof value === "object" && !Object.isFrozen(value)) {
    Object.freeze(value);
    for (const item of Object.values(value)) freeze(item);
  }
  return value;
};

/**
 * Rejects direct mutations of `be.state`.
 *
 * @param {string | symbol} key - Property key the caller attempted to mutate.
 * @returns {never}
 * @throws {TypeError} Always.
 */
const readOnly = key => {
  throw new TypeError(`be.state.${String(key)} is read-only; change the state with be.invoke()`);
};

/**
 * `be.state`: read-only Proxy over {@link state} that throws on any mutation attempt.
 *
 * @type {Readonly<Record<string, unknown>>}
 */
const stateView = new Proxy(state, {
  set: (_, key) => readOnly(key),
  defineProperty: (_, key) => readOnly(key),
  deleteProperty: (_, key) => readOnly(key),
  setPrototypeOf: () => readOnly("[[Prototype]]"),
  preventExtensions: () => readOnly("[[Extensible]]"),
});

/**
 * Notifies listeners registered for `name`. Errors thrown by a listener are surfaced via `reportError` without
 * interrupting remaining listeners. Listener additions or removals take effect on the next state update.
 *
 * @param {string} name - Updated property name.
 * @returns {void}
 */
const notify = name => {
  const set = listeners.get(name);
  if (set === undefined) return;
  for (const listener of [...set]) {
    try {
      listener(state[name]);
    } catch (error) {
      reportError(error);
    }
  }
};

/**
 * Converts a value to text, as `String` does, without throwing: a value that can't be converted, such as an object
 * without a prototype, is described instead.
 *
 * @param {unknown} value - The value.
 * @returns {string} The value as text.
 */
const textOf = value => {
  try {
    return String(value);
  } catch {
    return "a value that can't be converted to text";
  }
};

/**
 * Describes a thrown value for an `answer` message, without throwing.
 *
 * @param {unknown} error - What a handler threw, or the reason with which its promise was rejected.
 * @returns {ErrorFields} The error's name and message, or, for a value that isn't an `Error`, the type `Error` and
 *   the value as text. A name that isn't a string is `Error`, and a message that isn't one is converted to text, or
 *   empty when it's `undefined`.
 */
const errorFields = error => {
  try {
    if (error instanceof Error) {
      const { name, message } = error;
      return {
        type: typeof name === "string" ? name : "Error",
        message: typeof message === "string" ? message : message === undefined ? "" : textOf(message),
      };
    }
  } catch {
    // A proxy, or a getter of name or message, threw: the value is described as text instead.
  }
  return { type: "Error", message: textOf(error) };
};

/**
 * Answers a question from Swift with the handler registered for it, and sends the `answer` message: the value that
 * the handler returned or fulfilled its promise with (`null` for `undefined`), or the error. A question that no
 * handler answers gets the error `NoAnswer`. A value that can't be serialised to JSON, such as a function, a symbol,
 * a circular structure or a `BigInt`, makes an error too, so every question gets a well-formed answer.
 *
 * @param {AskMessage} message - Incoming question from Swift.
 * @returns {Promise<void>} Resolves once the reply has been sent.
 */
const answerQuestion = async ({ id, name, args }) => {
  const entry = answers.get(name);
  if (entry === undefined) {
    send({ t: "answer", id, error: { type: "NoAnswer", message: `no handler answers "${name}"` } });
    return;
  }
  let text;
  try {
    const value = await entry.handler(args);
    const ok = JSON.stringify(value === undefined ? null : value);
    if (ok === undefined) throw new TypeError(`the answer to "${name}" can't be serialised to JSON`);
    text = `{"t":"answer","id":${JSON.stringify(id)},"ok":${ok}}`;
  } catch (error) {
    text = JSON.stringify({ t: "answer", id, error: errorFields(error) });
  }
  postMessage(text);
};

/**
 * Processes an incoming message from Swift (`ask`, `tell` storing all updated values before notifying listeners,
 * `fileDrag`, `fileDrop`, `fileData`, or `invoke` reply). Replies to unknown invocation IDs are ignored.
 *
 * @param {IncomingMessage} message - Parsed message from the platform channel.
 * @returns {void}
 */
const receive = message => {
  if (message.t === "ask") {
    answerQuestion(message);
    return;
  }
  if (message.t === "tell") {
    const names = Object.keys(message.values);
    for (const name of names) state[name] = freeze(message.values[name]);
    for (const name of names) notify(name);
    if (!isReady) {
      isReady = true;
      markReady();
    }
    return;
  }
  if (message.t === "fileDrag") {
    highlight("x" in message ? dropZoneAt(message.x, message.y) : null);
    return;
  }
  if (message.t === "fileDrop") {
    const zone = dropZoneAt(message.x, message.y);
    highlight(null);
    send({ t: "drop", id: message.id, zone: zone === null ? null : zone.getAttribute("data-be-drop") });
    return;
  }
  if (message.t === "fileData") {
    sendFileData(message.batch, message.index);
    return;
  }
  const call = pending.get(message.id);
  if (call === undefined) return;
  pending.delete(message.id);
  if ("error" in message) {
    call.reject(new BeError(message.error.type, message.error.message));
  } else {
    call.resolve(message.ok);
  }
};

/**
 * Global `be` bridge API exposed to the page as a frozen property on `window`.
 */
const be = Object.freeze({
  /**
   * Resolves when initial state arrives; until then, `be.state` is empty.
   *
   * @type {Promise<void>}
   * @example
   * await be.ready;
   * render(be.state.count);
   */
  ready,

  /**
   * Read-only view of exposed window properties. Mutating properties throws `TypeError`; update state via `be.invoke`.
   *
   * @type {Readonly<Record<string, unknown>>}
   * @example
   * const count = be.state.count;
   */
  state: stateView,

  /**
   * Registers a listener called with the property's current value (if present) and on every subsequent change.
   *
   * Registering the same callback multiple times creates independent subscriptions.
   *
   * @param {string} name - The property's name.
   * @param {(value: unknown) => void} callback - Called with the property's value. If it throws, the error is
   *   reported, as an uncaught one would be, and the other listeners are still called; a throw in the first call,
   *   with the current value, is reported too, and `callback` stays registered.
   * @returns {() => void} A function that stops calling `callback`. Calling it again does nothing.
   * @throws {TypeError} If `name` isn't a string or `callback` isn't a function.
   * @example
   * const stop = be.listen("count", value => { label.textContent = value; });
   * // later
   * stop();
   */
  listen(name, callback) {
    if (typeof name !== "string") throw new TypeError("be.listen: the name must be a string");
    if (typeof callback !== "function") throw new TypeError("be.listen: the listener must be a function");
    let set = listeners.get(name);
    if (set === undefined) {
      set = new Set();
      listeners.set(name, set);
    }
    const listener = value => callback(value);
    set.add(listener);
    if (name in state) {
      try {
        listener(state[name]);
      } catch (error) {
        reportError(error);
      }
    }
    return () => { set.delete(listener); };
  },

  /**
   * Calls an `@Invocable` method on the Swift window.
   *
   * @param {string} name - Method name.
   * @param {Record<string, unknown>} [args={}] - Arguments object keyed by parameter label (must be JSON-serialisable).
   * @returns {Promise<unknown>} Resolves with the Swift return value (`null` for `Void`). Rejects with {@link BeError}
   *   on Swift errors or invocation failures, `TypeError` for invalid arguments, or a `JSON.stringify` error if `args`
   *   cannot be serialised.
   * @example
   * const total = await be.invoke("add", { amount: 2 });
   */
  invoke(name, args = {}) {
    return new Promise((resolve, reject) => {
      if (typeof name !== "string") throw new TypeError("be.invoke: the name must be a string");
      if (args === null || typeof args !== "object" || Array.isArray(args)) {
        throw new TypeError("be.invoke: the arguments must be an object");
      }
      const id = nextID++;
      const text = JSON.stringify({ t: "invoke", id, name, args });
      pending.set(id, { resolve, reject });
      postMessage(text);
    });
  },

  /**
   * Registers a handler to answer `@Ask` questions from Swift (one handler per question name).
   *
   * @param {string} name - Question name.
   * @param {(args: Record<string, unknown>) => unknown} handler - Invoked with labelled arguments; returns a
   *   JSON-serialisable answer or promise (`undefined` becomes `null`). Errors reject the Swift question using the
   *   error name as type.
   * @returns {() => void} Idempotent unregister function. Questions without a handler fail with `NoAnswer`.
   * @throws {TypeError} If `name` is not a string, `handler` is not a function, or a handler is already registered.
   * @example
   * const unanswer = be.answer("canClose", async () => confirm("Discard the changes?"));
   */
  answer(name, handler) {
    if (typeof name !== "string") throw new TypeError("be.answer: the name must be a string");
    if (typeof handler !== "function") throw new TypeError("be.answer: the handler must be a function");
    if (answers.has(name)) {
      throw new TypeError(`be.answer: "${name}" already has a handler; remove it before registering another`);
    }
    const entry = { handler };
    answers.set(name, entry);
    return () => {
      if (answers.get(name) === entry) answers.delete(name);
    };
  },

  /** Error class used when `be.invoke` rejects due to a Swift or protocol error. */
  BeError,
});

/**
 * Interactive elements inside drag regions that retain normal click handling.
 *
 * @type {string}
 */
const controls = "a[href], button, input, select, textarea, label, summary, "
  + "[contenteditable]:not([contenteditable='false'])";

/**
 * Enables window dragging and title-bar double-click behaviour on elements marked with `data-be-drag` (unless inside an
 * interactive control or a descendant marked `data-be-drag="false"`). Uses a capture listener to intercept clicks
 * before page handlers.
 */
document.addEventListener("mousedown", event => {
  if (event.button !== 0 || !(event.target instanceof Element)) return;
  const region = event.target.closest("[data-be-drag]");
  if (region === null || region.getAttribute("data-be-drag") === "false") return;
  const control = event.target.closest(controls);
  if (control !== null && region.contains(control)) return;
  event.preventDefault();
  send({ t: "drag", clicks: event.detail });
}, true);

/**
 * The drop zone highlighted with `data-be-drop-active`, under a drag carrying files, or `null`.
 *
 * @type {Element | null}
 */
let activeZone = null;

/**
 * The files of the last `drop` message posted, on Windows, kept for Swift to ask for the bytes of those whose paths
 * didn't come with it.
 *
 * @type {{ batch: number, files: File[] }}
 */
let posted = { batch: 0, files: [] };

/**
 * Sends Swift the bytes of a posted file, in Base64, with its MIME type, or `null` for both if it's no longer kept or
 * can't be read.
 *
 * @param {number} batch - The `batch` of the `drop` message that posted the file.
 * @param {number} index - The file's place among the files posted.
 * @returns {Promise<void>}
 */
const sendFileData = async (batch, index) => {
  const file = posted.batch === batch ? posted.files[index] : undefined;
  let type = null;
  let data = null;
  if (file !== undefined) {
    try {
      const url = await new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve(/** @type {string} */ (reader.result));
        reader.onerror = () => reject(reader.error);
        reader.readAsDataURL(file);
      });
      data = url.slice(url.indexOf(",") + 1);
      type = file.type === "" ? null : file.type;
    } catch {
      data = null;
    }
  }
  send({ t: "fileData", batch, index, type, data });
};

/**
 * Returns the drop zone, the nearest element marked with `data-be-drop`, at a point of the viewport, or `null`.
 *
 * @param {number} x - Horizontal position in the viewport, in CSS pixels.
 * @param {number} y - Vertical position in the viewport, in CSS pixels.
 * @returns {Element | null} The drop zone there.
 */
const dropZoneAt = (x, y) => {
  const element = document.elementFromPoint(x, y);
  return element === null ? null : element.closest("[data-be-drop]");
};

/**
 * Moves `data-be-drop-active` to `zone`, or removes it when `zone` is `null`. An attribute rather than a class, which
 * frameworks that set `className` would remove.
 *
 * @param {Element | null} zone - The drop zone under the drag, or `null`.
 * @returns {void}
 */
const highlight = zone => {
  if (zone === activeZone) return;
  if (activeZone !== null) activeZone.removeAttribute("data-be-drop-active");
  activeZone = zone;
  if (zone !== null) zone.setAttribute("data-be-drop-active", "");
};

if (postFiles !== null) {
  /**
   * Whether a drag of the page's own, such as of one of its images, is under way, which is the page's to handle.
   *
   * @type {boolean}
   */
  let isPageDrag = false;
  document.addEventListener("dragstart", () => { isPageDrag = true; }, true);
  document.addEventListener("dragend", () => { isPageDrag = false; }, true);

  /**
   * Whether a drag event, from outside the page, carries files, which other drags, such as text, don't.
   *
   * @param {DragEvent} event - The drag event.
   * @returns {boolean} Whether its data has files.
   */
  const carriesFiles = event => !isPageDrag && event.dataTransfer !== null
    && event.dataTransfer.types.includes("Files");

  /**
   * Highlights the drop zone under a drag carrying files and shows whether it can be dropped there, keeping the web
   * engine from opening the files. Capture listeners, so a page's handlers can't hide the drag from them.
   *
   * @param {DragEvent} event - A `dragenter` or `dragover` event.
   * @returns {void}
   */
  const dragOver = event => {
    if (!carriesFiles(event)) return;
    event.preventDefault();
    const zone = dropZoneAt(event.clientX, event.clientY);
    highlight(zone);
    event.dataTransfer.dropEffect = zone === null ? "none" : "copy";
  };
  document.addEventListener("dragenter", dragOver, true);
  document.addEventListener("dragover", dragOver, true);

  /** Removes the highlight when a drag carrying files leaves the page, which leaves no element as its target. */
  document.addEventListener("dragleave", event => {
    if (carriesFiles(event) && event.relatedTarget === null) highlight(null);
  }, true);

  /**
   * Sends the files dropped on a drop zone to Swift, which receives their paths, and keeps them, so that Swift can ask
   * for the bytes of those without a path, such as an image dragged from a browser.
   */
  document.addEventListener("drop", event => {
    if (!carriesFiles(event)) return;
    event.preventDefault();
    const zone = dropZoneAt(event.clientX, event.clientY);
    highlight(null);
    const files = [...event.dataTransfer.files];
    if (zone === null || files.length === 0) return;
    posted = { batch: posted.batch + 1, files };
    const text = JSON.stringify({
      t: "drop", zone: zone.getAttribute("data-be-drop"), batch: posted.batch, files: files.length,
    });
    postFiles(text, files);
  }, true);
}

Object.defineProperty(window, "be", { value: be, enumerable: true });
connect(receive);
send({ t: "hello" });
