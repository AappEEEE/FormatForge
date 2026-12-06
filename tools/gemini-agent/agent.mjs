// gemini-agent.mjs — 在程序内部驱动 Gemini 网页，不占用桌面
//
//   node agent.mjs login                      首次登录（窗口可见，登录一次即可）
//   node agent.mjs ask --file p.txt --out r.md 发送 prompt 并把回复写入文件
//
// 用系统 Edge 的 Chromium 内核 + 独立 profile（tools/gemini-agent/profile），
// 不碰用户自己的 Edge 配置，也不抢前台焦点（窗口放到屏幕外）。

import { chromium } from 'playwright-core'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const here = path.dirname(fileURLToPath(import.meta.url))
const profileDir = path.join(here, 'profile')
const outDir = path.join(here, 'out')

const EDGE_CANDIDATES = [
  'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
  'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
  'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
  'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe'
]

function findBrowser() {
  for (const p of EDGE_CANDIDATES) if (fs.existsSync(p)) return p
  throw new Error('没找到 Edge / Chrome 可执行文件')
}

function args(extra = []) {
  return [
    '--window-position=-32000,-32000',
    '--window-size=1440,1000',
    '--disable-blink-features=AutomationControlled',
    '--no-first-run',
    '--no-default-browser-check',
    '--lang=zh-CN',
    ...extra
  ]
}

async function launch({ visible = false, headless = false } = {}) {
  fs.mkdirSync(profileDir, { recursive: true })
  const ctx = await chromium.launchPersistentContext(profileDir, {
    executablePath: findBrowser(),
    headless,
    viewport: { width: 1440, height: 1000 },
    locale: 'zh-CN',
    args: visible
      ? ['--window-size=1000,760', '--window-position=1420,120', '--no-first-run', '--lang=zh-CN']
      : args()
  })
  const page = ctx.pages()[0] ?? (await ctx.newPage())
  await page.goto('https://gemini.google.com/app', { waitUntil: 'domcontentloaded', timeout: 60000 })
  return { ctx, page }
}

const INPUT = 'div[contenteditable="true"], rich-textarea div[contenteditable="true"]'

async function isLoggedIn(page) {
  try {
    await page.waitForSelector(INPUT, { timeout: 20000 })
  } catch {
    return false
  }
  // 未登录时页面会挂「登录即可保存活动记录 / Sign in to save」，比按钮选择器稳。
  const signedOut = await page.evaluate(() => {
    const text = document.body.innerText || ''
    return text.includes('登录即可保存活动记录') || text.includes('Sign in to save')
  })
  return !signedOut
}

async function sleep(ms) { return new Promise(r => setTimeout(r, ms)) }

// 等回复跑完：停止按钮消失 + 文本长度连续几次不变
async function waitForAnswer(page, { timeout = 480000, silence = 6000 } = {}) {
  const started = Date.now()
  let last = ''
  let lastChange = Date.now()
  while (Date.now() - started < timeout) {
    await sleep(1500)
    const state = await page.evaluate(() => {
      const stop = document.querySelector('button[aria-label*="停止"], button[aria-label*="Stop"]')
      const nodes = document.querySelectorAll('model-response, .model-response-text, message-content')
      const last = nodes[nodes.length - 1]
      return { stopping: Boolean(stop), text: last ? last.innerText : '' }
    })
    if (state.text !== last) {
      last = state.text
      lastChange = Date.now()
    }
    if (!state.stopping && last && Date.now() - lastChange > silence) {
      return last
    }
  }
  return last
}

function extractCodeBlocks(text) {
  const blocks = []
  const re = /```[a-zA-Z0-9_+-]*\r?\n([\s\S]*?)```/g
  let m
  while ((m = re.exec(text)) !== null) blocks.push(m[1])
  return blocks
}

async function main() {
  const cmd = process.argv[2] ?? 'ask'
  const argv = process.argv.slice(3)
  const opt = (name, fallback = null) => {
    const i = argv.indexOf(`--${name}`)
    return i >= 0 ? argv[i + 1] : fallback
  }

  if (cmd === 'probe') {
    const { ctx, page } = await launch({ headless: argv.includes('--headless') })
    const title = await page.title()
    const logged = await isLoggedIn(page)
    fs.mkdirSync(outDir, { recursive: true })
    const shot = path.join(outDir, 'probe.png')
    await page.screenshot({ path: shot, fullPage: false })
    console.log(`title=${title}`)
    console.log(`loggedIn=${logged}`)
    console.log(`screenshot=${shot}`)
    await ctx.close()
    return
  }

  if (cmd === 'login') {
    console.log('打开可见窗口，请在里面登录 Google。登录完成后脚本会自动继续。')
    const { ctx, page } = await launch({ visible: true })
    const ok = await isLoggedIn(page)
    if (ok) {
      console.log('已登录（或已有可用会话）。')
      await sleep(3000)
      await ctx.close()
      return
    }
    // 给用户 5 分钟完成登录
    const deadline = Date.now() + 5 * 60 * 1000
    while (Date.now() < deadline) {
      await sleep(4000)
      if (await isLoggedIn(page)) {
        console.log('登录成功，会话已保存到 tools/gemini-agent/profile')
        await sleep(2000)
        await ctx.close()
        return
      }
    }
    console.log('等待登录超时。')
    await ctx.close()
    process.exitCode = 1
    return
  }

  const promptFile = opt('file')
  if (!promptFile) throw new Error('缺少 --file')
  const prompt = fs.readFileSync(promptFile, 'utf8')
  const outFile = opt('out', path.join(outDir, `answer-${Date.now()}.md`))
  const timeout = Number(opt('timeout', '480')) * 1000

  const { ctx, page } = await launch({ headless: argv.includes('--headless') })
  if (!(await isLoggedIn(page))) {
    console.log('没有可用登录态，请先运行：node agent.mjs login')
    await ctx.close()
    process.exitCode = 2
    return
  }

  const box = await page.waitForSelector(INPUT, { timeout: 30000 })
  await box.click()
  await page.evaluate(text => {
    const el = document.querySelector('div[contenteditable="true"]')
    if (!el) return
    el.focus()
  }, null)
  // 逐块粘贴，避免一次 insertText 被截断
  await page.evaluate(text => {
    const el = document.querySelector('div[contenteditable="true"]')
    el.focus()
    document.execCommand('insertText', false, text)
  }, prompt)
  await sleep(600)
  await page.keyboard.press('Enter')
  console.log('已发送，等回复……')

  const answer = await waitForAnswer(page, { timeout })
  fs.mkdirSync(path.dirname(outFile), { recursive: true })
  fs.writeFileSync(outFile, answer, 'utf8')
  const blocks = extractCodeBlocks(answer)
  console.log(`回复 ${answer.length} 字符，代码块 ${blocks.length} 个 → ${outFile}`)
  if (blocks.length) {
    const codeFile = outFile.replace(/\.md$/, '.swift')
    fs.writeFileSync(codeFile, blocks[blocks.length - 1], 'utf8')
    console.log(`代码块已写入 ${codeFile}（${blocks[blocks.length - 1].length} 字符）`)
  }
  await ctx.close()
}

main().catch(err => {
  console.error('失败：', err.message)
  process.exitCode = 1
})
