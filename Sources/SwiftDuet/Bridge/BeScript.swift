/// `be.js`: the JavaScript runtime injected at the start of every page, in the main frame only.
///
/// It creates the global `be` object (section 5.8 of the design):
///
/// ```js
/// be.ready                                       // resolved when the initial state arrives
/// be.state.count                                 // read-only
/// const stop = be.listen("count", v => …)        // called right away (if there is a value) and on every change
/// await be.invoke("click", { direction: "up" })  // resolves with the returned value; rejects with BeError
/// const unanswer = be.answer("canClose", async args => …)  // answers a question from Swift
/// ```
///
/// It also makes the elements marked with `data-be-drag` move the window when pressed, as a title bar does.
enum BeScript {
    /// The script, for a webview whose message channel is made by `channel`: JavaScript that declares `postMessage`,
    /// which sends JSON text to Swift, and `connect`, which is given the function that receives Swift's messages, as
    /// objects.
    static func source(channel: String) -> String {
        "(() => {\n\"use strict\";\n\n" + channel + "\n\n" + runtime + "\n})();\n"
    }

    /// Everything but the channel.
    private static let runtime = #"""
      const send = message => postMessage(JSON.stringify(message));
    
      const state = Object.create(null);
      const listeners = new Map();
      const pending = new Map();
      const answers = new Map();
      let nextID = 1;
      let isReady = false;
      let markReady;
      const ready = new Promise(resolve => { markReady = resolve; });
    
      class BeError extends Error {
        constructor(type, message) {
          super(message);
          this.name = "BeError";
          this.type = type;
        }
      }
    
      const freeze = value => {
        if (value !== null && typeof value === "object" && !Object.isFrozen(value)) {
          Object.freeze(value);
          for (const item of Object.values(value)) freeze(item);
        }
        return value;
      };
    
      const readOnly = key => {
        throw new TypeError(`be.state.${String(key)} is read-only; change the state with be.invoke()`);
      };
    
      const stateView = new Proxy(state, {
        set: (_, key) => readOnly(key),
        defineProperty: (_, key) => readOnly(key),
        deleteProperty: (_, key) => readOnly(key),
        setPrototypeOf: () => readOnly("[[Prototype]]"),
        preventExtensions: () => readOnly("[[Extensible]]"),
      });
    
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
    
      const errorFields = error => error instanceof Error
        ? { type: error.name, message: error.message }
        : { type: "Error", message: String(error) };
    
      const answerQuestion = async ({ id, name, args }) => {
        const entry = answers.get(name);
        if (entry === undefined) {
          send({ t: "answer", id, error: { type: "NoAnswer", message: `no handler answers "${name}"` } });
          return;
        }
        let text;
        try {
          const value = await entry.handler(args);
          text = JSON.stringify({ t: "answer", id, ok: value === undefined ? null : value });
        } catch (error) {
          text = JSON.stringify({ t: "answer", id, error: errorFields(error) });
        }
        postMessage(text);
      };
    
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
    
      const be = Object.freeze({
        ready,
        state: stateView,
    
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
          if (name in state) listener(state[name]);
          return () => { set.delete(listener); };
        },
    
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
    
        BeError,
      });
    
      // Drag regions: pressing an element marked with data-be-drag moves the window, as a title bar does. Controls
      // inside a region, and elements marked data-be-drag="false" with what they contain, keep their clicks.
      const controls = "a[href], button, input, select, textarea, label, summary, "
        + "[contenteditable]:not([contenteditable='false'])";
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
    """#
}
