/**
 * @file be.js: the JavaScript runtime that SwiftDuet injects at the start of every page, in the main frame only.
 *
 * It creates the global `be` object, which is everything the page sees of SwiftDuet:
 *
 * ```js
 * be.ready                                                 // resolved when the initial state arrives
 * be.state.count                                           // read-only
 * const stop = be.listen("count", v => …)                  // called right away (if there is a value) and on every change
 * await be.invoke("click", { direction: "up" })            // resolves with the returned value; rejects with BeError
 * const unanswer = be.answer("canClose", async args => …)  // answers a question from Swift
 * ```
 *
 * It also makes the elements marked with `data-be-drag` move the window when pressed, as a title bar does.
 *
 * It isn't a script on its own: `Sources/BeScript/Sync.py` makes `Sources/SwiftDuet/Bridge/BeScript.swift` of it,
 * without its comments, and that puts it in a function, after the platform's channel, which declares `postMessage`
 * ({@link PostMessage}) and `connect` ({@link Connect}). Run `Sync.py` after changing this file.
 *
 * The messages are those of the protocol in appendix A.8 of `Documentation/ArchitectureDesign.md`.
 */

/**
 * Sends JSON text to Swift. Declared by the platform's channel, before this script.
 *
 * @callback PostMessage
 * @param {string} text - A message, as JSON text.
 * @returns {void}
 */

/**
 * Gives the channel the function that receives Swift's messages, already parsed. Declared by the platform's channel,
 * before this script.
 *
 * @callback Connect
 * @param {(message: IncomingMessage) => void} receive - Called with each message from Swift.
 * @returns {void}
 */

/**
 * The description of an error that crosses the bridge.
 *
 * @typedef {object} ErrorFields
 * @property {string} type - The error's type: the name of a Swift error, or of a JavaScript one.
 * @property {string} message - What went wrong.
 */

/**
 * New values of the window's state: `{"t":"tell","values":{"count":3}}`. The first one, the reply to `hello`,
 * carries all of it.
 *
 * @typedef {object} TellMessage
 * @property {"tell"} t
 * @property {Record<string, unknown>} values - The properties that changed, by name, with their new values.
 */

/**
 * A question from Swift, which a handler registered with `be.answer` answers: `{"t":"ask","id":3,"name":"canClose",
 * "args":{}}`.
 *
 * @typedef {object} AskMessage
 * @property {"ask"} t
 * @property {number} id - The question's identifier, in a sequence kept by Swift, which the answer carries back.
 * @property {string} name - The question's name.
 * @property {Record<string, unknown>} args - The question's arguments, by name.
 */

/**
 * The outcome of an invocation, which carries the invocation's identifier and no `t`: `{"id":7,"ok":null}` or
 * `{"id":7,"error":{"type":"FileNotFound","message":"…"}}`.
 *
 * @typedef {object} ReplyMessage
 * @property {undefined} [t]
 * @property {number} id - The identifier of the invocation, chosen by this script.
 * @property {unknown} [ok] - The value that the method returned, when it succeeded.
 * @property {ErrorFields} [error] - The error that the method threw, when it failed.
 */

/** @typedef {TellMessage | AskMessage | ReplyMessage} IncomingMessage */

/**
 * A call of `be.invoke` that waits for its reply.
 *
 * @typedef {object} PendingCall
 * @property {(value: unknown) => void} resolve - Fulfils the promise that `be.invoke` returned.
 * @property {(error: BeError) => void} reject - Rejects it.
 */

/**
 * A handler registered with `be.answer`. The entry, and not the handler, identifies the registration, so that removing
 * it twice, or after another handler took its place, does nothing.
 *
 * @typedef {object} AnswerEntry
 * @property {(args: Record<string, unknown>) => unknown} handler - Answers the question, with a value or a promise.
 */

/**
 * Sends a message to Swift, as JSON text.
 *
 * @param {object} message - The message, which must be serialisable to JSON.
 * @returns {void}
 */
const send = message => postMessage(JSON.stringify(message));

/**
 * The window's state, by property name: the values of the last `tell` messages, frozen. It has no prototype, so that
 * no name of `Object.prototype` looks like a property of the state.
 *
 * @type {Record<string, unknown>}
 */
const state = Object.create(null);

/**
 * The listeners registered with `be.listen`, by property name.
 *
 * @type {Map<string, Set<(value: unknown) => void>>}
 */
const listeners = new Map();

/**
 * The calls of `be.invoke` that wait for a reply, by identifier.
 *
 * @type {Map<number, PendingCall>}
 */
const pending = new Map();

/**
 * The handlers registered with `be.answer`, by question name.
 *
 * @type {Map<string, AnswerEntry>}
 */
const answers = new Map();

/**
 * The identifier of the next invocation.
 *
 * @type {number}
 */
let nextID = 1;

/**
 * Whether the first `tell` has arrived, and resolved {@link ready}.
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
 * `be.ready`: resolved when the initial state arrives, with the first `tell` message.
 *
 * @type {Promise<void>}
 */
const ready = new Promise(resolve => { markReady = resolve; });

/**
 * `be.BeError`: the error with which `be.invoke` rejects when the Swift method throws, or the call can't be made.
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
   * Makes an error of the given type.
   *
   * @param {string} type - The error's type, such as the name of the Swift error.
   * @param {string} message - What went wrong.
   */
  constructor(type, message) {
    super(message);
    this.name = "BeError";
    /**
     * The error's type, such as the name of the Swift error.
     *
     * @type {string}
     */
    this.type = type;
  }
}

/**
 * Freezes a value and everything it contains, so that the page can't change the state it reads.
 *
 * @template T
 * @param {T} value - A value parsed from JSON.
 * @returns {T} The same value, frozen.
 */
const freeze = value => {
  if (value !== null && typeof value === "object" && !Object.isFrozen(value)) {
    Object.freeze(value);
    for (const item of Object.values(value)) freeze(item);
  }
  return value;
};

/**
 * Refuses a change of `be.state`.
 *
 * @param {string | symbol} key - The property that the page tried to change.
 * @returns {never}
 * @throws {TypeError} Always.
 */
const readOnly = key => {
  throw new TypeError(`be.state.${String(key)} is read-only; change the state with be.invoke()`);
};

/**
 * `be.state`: a view of {@link state} that reads it and throws on every change.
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
 * Calls the listeners of a property with its value. A listener that throws is reported, as an uncaught error would be,
 * and the others are still called. Listeners added or removed by a listener take effect at the next change.
 *
 * @param {string} name - The property that changed.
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
 * @param {AskMessage} message - The question.
 * @returns {Promise<void>} Fulfilled once the answer is sent.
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
 * Handles a message from Swift: a question, new values of the state, which are stored before any listener is called,
 * or the reply to an invocation. A reply to no pending invocation is ignored.
 *
 * @param {IncomingMessage} message - The message, already parsed by the channel.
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
 * The global `be` object: the page's side of the bridge to its window in Swift. It is frozen, and so is `window.be`.
 */
const be = Object.freeze({
  /**
   * Resolved when the initial state arrives; until then, `be.state` is empty.
   *
   * @type {Promise<void>}
   * @example
   * await be.ready;
   * render(be.state.count);
   */
  ready,

  /**
   * The window's exposed properties, by name, with their values. The view and the values are read-only: assigning,
   * defining or deleting a property throws a `TypeError`. The state changes only from Swift, so change it with
   * `be.invoke`.
   *
   * @type {Readonly<Record<string, unknown>>}
   * @example
   * const count = be.state.count;
   */
  state: stateView,

  /**
   * Calls a function with a property's value, now, if it has one, and on every change.
   *
   * The same function can be registered more than once, and each registration is called and removed on its own.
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
   * Calls one of the window's invocable methods in Swift.
   *
   * @param {string} name - The method's name.
   * @param {Record<string, unknown>} [args={}] - The arguments, by label. They must be serialisable to JSON.
   * @returns {Promise<unknown>} Fulfilled with the value that the method returned (`null` for none). Rejected with a
   *   {@link BeError} if the method threw, or Swift couldn't call it; with a `TypeError` if `name` isn't a string or
   *   `args` isn't a plain object; or with the error of `JSON.stringify` if `args` can't be serialised.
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
   * Registers the handler that answers a question from Swift. A question has one handler at a time.
   *
   * @param {string} name - The question's name.
   * @param {(args: Record<string, unknown>) => unknown} handler - Called with the question's arguments, by label. It
   *   returns the answer, or a promise of it, which must be serialisable to JSON; `undefined` becomes `null`. If it
   *   throws, or its promise is rejected, Swift gets the error, with its name as the type.
   * @returns {() => void} A function that removes the handler. Calling it again, or after another handler took its
   *   place, does nothing. Without a handler, a question gets the error `NoAnswer`.
   * @throws {TypeError} If `name` isn't a string, `handler` isn't a function, or the question already has a handler.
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

  /** The class of the errors with which `be.invoke` rejects, for `instanceof`. */
  BeError,
});

/**
 * The controls that keep their clicks inside a drag region: links, buttons, fields, labels and editable content.
 *
 * @type {string}
 */
const controls = "a[href], button, input, select, textarea, label, summary, "
  + "[contenteditable]:not([contenteditable='false'])";

/**
 * Drag regions: pressing an element marked with `data-be-drag` with the primary button sends a `drag` message with the
 * number of clicks, and the platform moves the window, or, for a double click, does what double-clicking a title bar
 * does. Controls inside a region, and elements marked `data-be-drag="false"` with what they contain, keep their clicks.
 * The listener captures, so that it sees the press before the page's own listeners.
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

Object.defineProperty(window, "be", { value: be, enumerable: true });
connect(receive);
send({ t: "hello" });
