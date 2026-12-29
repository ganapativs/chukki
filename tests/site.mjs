// The website: no words on a window, nothing cut off, keys and clicks go where they should. Headless, under half a minute.
// npm i --no-save playwright-core && npx playwright-core install chromium && node tests/site.mjs
import {createRequire} from 'node:module'
import {pathToFileURL} from 'node:url'
import {resolve} from 'node:path'
const {chromium} = createRequire(import.meta.url)('playwright-core')
const page = pathToFileURL(resolve(process.env.SITE || 'site', 'index.html')).href
const SIZES = [[1920, 1080], [1728, 1000], [1488, 1002], [1440, 900], [1280, 640], [1024, 768], [390, 844], [375, 667], [360, 640]]
const b = await chromium.launch({headless: true, executablePath: process.env.CHROME, args: ['--use-angle=metal', '--enable-gpu']}), bad = []

// Runs in the page: every caption you can read against every window you can see, and the text of the page you are on.
const touching = gap => {
  const seen = e => +getComputedStyle(e).opacity > .3, out = [], W = innerWidth, H = innerHeight
  const words = e => [...e.querySelectorAll('h2,h3,p,small,a,.copy,figcaption,li')].map(x => x.getBoundingClientRect()).filter(r => r.width)
  const tiles = [...document.querySelectorAll('.tile')].filter(seen).map(e => [e.id, e.getBoundingClientRect()])
  const meet = (a, b) => Math.min(a.right, b.right) - Math.max(a.left, b.left) > -gap && Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) > -gap
  for (const c of [...document.querySelectorAll('.over:not(#icon)')].filter(seen)) for (const r of words(c)) {
    for (const [id, t] of tiles) if (meet(r, t)) out.push(`${c.id} on ${id}`)
    if (gap && (r.left < 8 || r.top < 8 || r.right > W - 8 || r.bottom > H - 8)) out.push(`${c.id} off the screen`)
  }
  if (gap) for (const p of document.querySelectorAll('.page.here')) for (const r of words(p))
    if (r.left < 8 || r.top < 8 || r.right > W - 8 || r.bottom > H - 8) out.push(`${p.id} cut off`)
  if (gap && Math.round(__cam().t) == 1) tiles.forEach(([i, a], n) => tiles.slice(n + 1).forEach(([j, c]) => i != j && Math.min(a.right, c.right) - Math.max(a.left, c.left) > 0 && Math.min(a.bottom, c.bottom) - Math.max(a.top, c.top) > 0 && out.push(`${i} on ${j}`)))
  return [...new Set(out)]
}
const still = p => p.waitForFunction(() => !document.querySelector('.moving'), null, {timeout: 9000})

await Promise.all(SIZES.map(async ([width, height]) => {
  const p = await b.newPage({viewport: {width, height}, hasTouch: width < 700, isMobile: width < 700}), say = (at, l) => l.length && bad.push(`${width}x${height} ${at}: ${l.join(', ')}`)
  p.on('pageerror', e => bad.push(e.message))
  p.setDefaultTimeout(9000)
  await p.goto(page); await p.waitForTimeout(900); await still(p)
  for (let i = 1, end = 1; i <= end; i++) {
    await p.keyboard.press('ArrowDown')
    end = await p.evaluate(() => Math.round((document.querySelector('#track').offsetHeight - innerHeight) / (scrollY / Math.round(__cam().t))))
    // In flight too: the words have to be gone before the windows come.
    const air = await p.evaluate(f => new Promise(done => {
      const at = eval(f), all = new Set
      const lost = () => ![...document.querySelectorAll('.tile')].some(e => { const r = e.getBoundingClientRect(); return +getComputedStyle(e).opacity > .3 && r.right > 40 && r.bottom > 40 && r.left < innerWidth - 40 && r.top < innerHeight - 40 })
      ;(function look() { at(0).forEach(x => all.add(x)); if (lost()) all.add('no window in sight'); document.querySelector('.moving') ? requestAnimationFrame(look) : done([...all]) })()
    }), touching.toString())
    say(`on the way to ${i}`, air)
    await p.waitForTimeout(450); say(`stop ${i}`, await p.evaluate(touching, 8))
  }
  if (width == 1440) {
    const at = () => p.evaluate(() => __cam()), want = async (what, ok) => { await still(p); if (!ok(await at())) bad.push(what) }
    await p.keyboard.press('Home'); await want('Home', c => c.t == 0)
    await p.mouse.wheel(0, 700); await p.waitForTimeout(300); await want('one swipe is one stop', c => c.t == 1)
    await p.click('#ultra'); await want('a click goes into a window', c => c.free == 'ultra')
    await p.keyboard.press('Escape'); await want('Escape goes back out', c => c.t == 1 && !c.free)
    await p.keyboard.press('1'); await want('a number goes into a window', c => c.free == 'sarmaya')
    await p.keyboard.press('Escape'); await want('and out again', c => c.t == 1 && !c.free)
    await p.click('#more'); await want('a click goes into the features', c => c.t == 5)
    await p.click('#stage', {position: {x: 4, y: 4}}); await p.keyboard.press('Home'); for (let i = 0; i < 3; i++) await p.keyboard.press('ArrowDown'); await still(p)
    if (!(await p.getAttribute('#stage', 'aria-owns')).includes('sarmaya')) bad.push('a screen reader gets the windows before the headline')
    await p.click('#pause'); if (!await p.evaluate(() => document.querySelector('#reel').paused)) bad.push('the film does not pause')
    await p.keyboard.press('End'); await want('End', c => c.t == 6)
    const sc = await p.evaluate(() => document.documentElement.scrollHeight / innerHeight); if (sc > 5) bad.push(`${sc.toFixed(1)} screens of scroll`)
  }
}).map(x => x.catch(e => bad.push(e.message.split('\n').slice(0, 3).join(' ')))))
await b.close()
console.log(bad.length ? bad.join('\n') : 'site: all good'); process.exit(bad.length ? 1 : 0)
