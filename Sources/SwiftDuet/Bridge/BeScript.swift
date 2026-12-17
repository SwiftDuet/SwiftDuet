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
///
/// This file is made from `Sources/BeScript/be.js` by `Sources/BeScript/Sync.py`: change `be.js`, and run `Sync.py`.
enum BeScript {
    /// The script, for a webview whose message channel is made by `channel`: JavaScript that declares `postMessage`,
    /// which sends JSON text to Swift, and `connect`, which is given the function that receives Swift's messages, as
    /// objects.
    static func source(channel: String) -> String {
        "(() => {\n\"use strict\";\n\n" + channel + "\n\n" + runtime + "\n})();\n"
    }

    /// Everything but the channel: `Sources/BeScript/be.js`, minified.
    private static let runtime = "const send=e=>postMessage(JSON.stringify(e)),state=Object.create(null),listeners=new Map,pending=new Map,answers=new Map;let nextID=1,isReady=!1,markReady;const ready=new Promise(e=>{markReady=e});class BeError extends Error{constructor(t,r){super(r),this.name=\"BeError\",this.type=t}}const freeze=e=>{if(e!==null&&typeof e==\"object\"&&!Object.isFrozen(e)){Object.freeze(e);for(const t of Object.values(e))freeze(t)}return e},readOnly=e=>{throw new TypeError(`be.state.${String(e)} is read-only; change the state with be.invoke()`)},stateView=new Proxy(state,{set:(e,t)=>readOnly(t),defineProperty:(e,t)=>readOnly(t),deleteProperty:(e,t)=>readOnly(t),setPrototypeOf:()=>readOnly(\"[[Prototype]]\"),preventExtensions:()=>readOnly(\"[[Extensible]]\")}),notify=e=>{const t=listeners.get(e);if(t!==void 0)for(const r of[...t])try{r(state[e])}catch(n){reportError(n)}},textOf=e=>{try{return String(e)}catch{return\"a value that can\'t be converted to text\"}},errorFields=e=>{try{if(e instanceof Error){const{name:t,message:r}=e;return{type:typeof t==\"string\"?t:\"Error\",message:typeof r==\"string\"?r:r===void 0?\"\":textOf(r)}}}catch{}return{type:\"Error\",message:textOf(e)}},answerQuestion=async({id:e,name:t,args:r})=>{const n=answers.get(t);if(n===void 0){send({t:\"answer\",id:e,error:{type:\"NoAnswer\",message:`no handler answers \"${t}\"`}});return}let o;try{const s=await n.handler(r),i=JSON.stringify(s===void 0?null:s);if(i===void 0)throw new TypeError(`the answer to \"${t}\" can\'t be serialised to JSON`);o=`{\"t\":\"answer\",\"id\":${JSON.stringify(e)},\"ok\":${i}}`}catch(s){o=JSON.stringify({t:\"answer\",id:e,error:errorFields(s)})}postMessage(o)},receive=e=>{if(e.t===\"ask\"){answerQuestion(e);return}if(e.t===\"tell\"){const r=Object.keys(e.values);for(const n of r)state[n]=freeze(e.values[n]);for(const n of r)notify(n);isReady||(isReady=!0,markReady());return}const t=pending.get(e.id);t!==void 0&&(pending.delete(e.id),\"error\"in e?t.reject(new BeError(e.error.type,e.error.message)):t.resolve(e.ok))},be=Object.freeze({ready,state:stateView,listen(e,t){if(typeof e!=\"string\")throw new TypeError(\"be.listen: the name must be a string\");if(typeof t!=\"function\")throw new TypeError(\"be.listen: the listener must be a function\");let r=listeners.get(e);r===void 0&&(r=new Set,listeners.set(e,r));const n=o=>t(o);if(r.add(n),e in state)try{n(state[e])}catch(o){reportError(o)}return()=>{r.delete(n)}},invoke(e,t={}){return new Promise((r,n)=>{if(typeof e!=\"string\")throw new TypeError(\"be.invoke: the name must be a string\");if(t===null||typeof t!=\"object\"||Array.isArray(t))throw new TypeError(\"be.invoke: the arguments must be an object\");const o=nextID++,s=JSON.stringify({t:\"invoke\",id:o,name:e,args:t});pending.set(o,{resolve:r,reject:n}),postMessage(s)})},answer(e,t){if(typeof e!=\"string\")throw new TypeError(\"be.answer: the name must be a string\");if(typeof t!=\"function\")throw new TypeError(\"be.answer: the handler must be a function\");if(answers.has(e))throw new TypeError(`be.answer: \"${e}\" already has a handler; remove it before registering another`);const r={handler:t};return answers.set(e,r),()=>{answers.get(e)===r&&answers.delete(e)}},BeError}),controls=\"a[href], button, input, select, textarea, label, summary, [contenteditable]:not([contenteditable=\'false\'])\";document.addEventListener(\"mousedown\",e=>{if(e.button!==0||!(e.target instanceof Element))return;const t=e.target.closest(\"[data-be-drag]\");if(t===null||t.getAttribute(\"data-be-drag\")===\"false\")return;const r=e.target.closest(controls);r!==null&&t.contains(r)||(e.preventDefault(),send({t:\"drag\",clicks:e.detail}))},!0),Object.defineProperty(window,\"be\",{value:be,enumerable:!0}),connect(receive),send({t:\"hello\"});"
}
