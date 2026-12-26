// Drives a Chromium over its debugging port, without any package. For tests/dashboard.mjs.
import {spawn} from 'node:child_process'
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

export const nap = ms => new Promise(go => setTimeout(go, ms))

export async function open(program) {
  const home = mkdtempSync(join(tmpdir(), 'capillary-browser.'))
  // As root, Chromium has no sandbox. It only opens the dashboard here.
  const kid = spawn(program, ['--headless', '--no-sandbox', '--disable-gpu', '--disable-dev-shm-usage', '--hide-scrollbars', '--no-proxy-server', '--remote-debugging-port=0', '--user-data-dir=' + home, 'about:blank'], {stdio: ['ignore', 'ignore', 'pipe']})
  // Also when a check throws or the test is stopped, no browser may stay behind.
  process.on('exit', () => { kid.kill('SIGKILL'); try { rmSync(home, {recursive: true, force: true, maxRetries: 5}) } catch {} })
  for (const s of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(s, () => process.exit(1))
  let said = '', closing = false
  const port = await new Promise((go, no) => {
    kid.stderr.on('data', d => { const m = /ws:\/\/[^:]+:(\d+)\//.exec(said += d); if (m) go(m[1]) })
    kid.on('exit', () => no(Error('the browser ended: ' + said.slice(-500))))
    kid.on('error', no)
  })
  const page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type == 'page')
  const ws = new WebSocket(page.webSocketDebuggerUrl)
  await new Promise(go => ws.onopen = go)
  const waits = new Map, errors = []
  let n = 0
  ws.onmessage = m => {
    const d = JSON.parse(m.data)
    if (d.id) { const [go, no] = waits.get(d.id); waits.delete(d.id); d.error ? no(Error(d.error.message)) : go(d.result) }
    if (d.method == 'Runtime.exceptionThrown') errors.push(d.params.exceptionDetails.exception?.description || d.params.exceptionDetails.text)
    if (d.method == 'Log.entryAdded' && d.params.entry.level == 'error') errors.push(d.params.entry.text + ' ' + (d.params.entry.url || ''))
    if (d.method == 'Runtime.consoleAPICalled' && d.params.type == 'error') errors.push(d.params.args.map(a => a.value).join(' '))
  }
  // Without this, the checks would wait forever for a browser that crashed.
  kid.on('exit', (code, signal) => { if (!closing) { console.log(`FAIL  the browser ended: ${code ?? signal} ${said.slice(-1000)}`); process.exit(1) } })
  const send = (method, params = {}) => new Promise((go, no) => { waits.set(++n, [go, no]); ws.send(JSON.stringify({id: n, method, params})) })
  await Promise.all(['Page.enable', 'Runtime.enable', 'Log.enable'].map(m => send(m)))
  const run = async code => {
    const r = await send('Runtime.evaluate', {expression: code, awaitPromise: true, returnByValue: true, userGesture: true})
    if (r.exceptionDetails) throw Error(r.exceptionDetails.exception?.description || r.exceptionDetails.text)
    return r.result.value
  }
  const key = async (k, more = {}) => {
    const text = k == 'Enter' ? '\r' : k.length == 1 ? k : undefined, code = {Enter: 13, Escape: 27, Tab: 9, ' ': 32}[k] || 0
    await send('Input.dispatchKeyEvent', {type: 'keyDown', key: k, text, windowsVirtualKeyCode: code, ...more})
    await send('Input.dispatchKeyEvent', {type: 'keyUp', key: k, windowsVirtualKeyCode: code, ...more})
  }
  return {
    errors, send, run, key,
    // Waits until some code gives something true, and returns that.
    async until(code, ms = 15000) {
      for (const end = Date.now() + ms * (process.env.SLOW || 1); Date.now() < end; await nap(50)) { const v = await run(code); if (v) return v }
      throw Error('waited in vain for ' + code)
    },
    size: (width, height, scale = 1, mobile = false) => send('Emulation.setDeviceMetricsOverride', {width, height, deviceScaleFactor: scale, mobile}),
    type: text => send('Input.insertText', {text}),
    async shot(file) { writeFileSync(file, Buffer.from((await send('Page.captureScreenshot')).data, 'base64')) },
    async close() { closing = true; ws.close(); const over = new Promise(go => kid.on('exit', go)); kid.kill(); await over; rmSync(home, {recursive: true, force: true, maxRetries: 5}) },
  }
}
