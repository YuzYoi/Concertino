'use strict'

const $ = selector => document.querySelector(selector)
const all = selector => Array.from(document.querySelectorAll(selector))
const requested = new URLSearchParams(location.search).get('lang')
const zh = requested ? requested === 'zh' : navigator.language.toLowerCase().startsWith('zh')
const tr = (en, cn) => zh ? cn : en

if (zh) {
  document.documentElement.lang = 'zh-Hans'
  document.title = 'Concertino — 在 Mac 上串起 Codex 和 Antigravity'
  all('[data-zh]').forEach(el => { el.textContent = el.dataset.zh })
  all('[data-zh-label]').forEach(el => el.setAttribute('aria-label', el.dataset.zhLabel))
  const lang = $('.language')
  lang.textContent = 'EN'
  lang.lang = lang.hreflang = 'en'
  lang.href = '?lang=en'
}
$('.language').addEventListener('click', event => {
  event.currentTarget.hash = location.hash
})
$('.brand').href = '?lang=' + tr('en', 'zh')

function node(tag, text, cls) {
  const el = document.createElement(tag)
  if (text) el.textContent = text
  if (cls) el.className = cls
  return el
}

function symbol(agent) {
  const img = node('img')
  img.src = 'assets/' + agent + '.svg'
  img.alt = ''
  return img
}

function press(key, value) {
  all('[data-' + key + ']').forEach(el => {
    el.setAttribute('aria-pressed', String(el.dataset[key] === value))
  })
}

// Native screenshots. Keep the full-size view in sync with its selector.
const scenes = all('[data-scene]')
const captions = {
  overview: $('#caption').textContent,
  project: tr('A conversation in Atlas, linked to a second opinion.', '查看 Atlas 的原始对话和关联的独立复核。'),
  search: tr('Three matches for “offline” across both histories.', '在两位助手的对话记录中找到三条与「offline」相关的消息。'),
  insights: tr('Time in each app over the last 30 days.', '查看过去 30 天各款应用的使用时间。')
}
let current = 0
const viewer = $('#viewer')
const shot = $('#shot')
const viewport = $('#viewer .viewport')
function setZoom(on, x = .5, y = .5) {
  viewer.classList.toggle('zoomed', on)
  $('#zoom').setAttribute('aria-pressed', String(on))
  viewport.scrollLeft = on ? x * viewport.scrollWidth - viewport.clientWidth / 2 : 0
  viewport.scrollTop = on ? y * viewport.scrollHeight - viewport.clientHeight / 2 : 0
}
$('#zoom').addEventListener('click', () => setZoom(!viewer.classList.contains('zoomed')))
$('#viewer img').addEventListener('click', event => {
  const rect = event.currentTarget.getBoundingClientRect()
  setZoom(!viewer.classList.contains('zoomed'), (event.clientX - rect.left) / rect.width, (event.clientY - rect.top) / rect.height)
})
function showScene(index) {
  if (viewer.open) setZoom(false)
  current = (index + scenes.length) % scenes.length
  const button = scenes[current]
  const name = button.dataset.scene
  press('scene', name)
  const caption = captions[name]
  $('#caption').textContent = caption
  $('#viewer-title').textContent = button.textContent + '  ·  ' + (current + 1) + ' / ' + scenes.length
  const target = 'assets/' + name + '.webp'
  for (const image of [shot, $('#viewer img')]) {
    if (image.getAttribute('src') !== target) image.src = target
    image.alt = 'Concertino — ' + button.textContent + '. ' + caption
  }
}

scenes.forEach((button, index) => button.addEventListener('click', () => showScene(index)))
$('.scenes').hidden = false
showScene(0)
function enlarge() {
  if (!viewer.showModal) {
    window.location.assign(shot.src)
    return
  }
  viewer.showModal()
  setZoom(false)
}
shot.addEventListener('click', enlarge)
$('#expand-shot').hidden = false
$('#expand-shot').addEventListener('click', enlarge)
$('#close').addEventListener('click', () => viewer.close())
$('#next').addEventListener('click', () => showScene(current + 1))
$('#prev').addEventListener('click', () => showScene(current - 1))
viewer.addEventListener('keydown', event => {
  if (event.key !== 'ArrowRight' && event.key !== 'ArrowLeft') return
  if (viewer.classList.contains('zoomed') && event.target === viewport) return
  event.preventDefault()
  showScene(current + (event.key === 'ArrowRight' ? 1 : -1))
})
viewer.addEventListener('click', event => {
  if (event.target === viewer) viewer.close()
})

// The examples are self-contained. Typing never reads local files or calls an agent.
const chats = [
  {
    project: 'Atlas', agent: 'Codex', title: tr('Offline trail maps', '离线徒步地图'),
    question: tr('Keep my saved map until the new one is ready.', '请在新地图准备好之前保留旧地图。'),
    reply: tr('Your offline map stays available until Atlas has downloaded and checked every new tile.', 'Atlas 会保留离线地图，直到新版的所有图块下载并校验完成。'),
    task: tr('Check what happens if the download stops halfway.', '检查地图下载中断时能否继续使用旧地图。')
  },
  {
    project: 'Atlas', agent: 'Antigravity', title: tr('Review map downloads', '复核地图下载'),
    question: tr('Try interrupting a map update on the Ridge Trail.', '试试在山脊步道地图更新时中断下载。'),
    reply: tr('The old offline map still opened after I interrupted the update and relaunched Atlas in airplane mode.', '我中断了更新，在飞行模式下重新启动 Atlas，旧的离线地图依然可以打开。'),
    task: tr('Check whether the tests cover interrupted downloads.', '检查现有测试是否覆盖下载中断。')
  },
  {
    project: 'Field Notes', agent: 'Codex', title: tr('Sync field observations', '同步野外观察记录'),
    question: tr('Can I write notes offline? Save each observation on this device and sync it when I reconnect.', '我可以离线写笔记吗？先把每条观察记录保存在设备里，联网后再同步。'),
    reply: tr('New observations now queue locally until the connection returns.', '新记录会加入本机队列，恢复网络后自动同步。'),
    task: tr('Check that reconnecting never creates duplicate notes.', '确认重新联网不会产生重复笔记。')
  },
  {
    project: 'Orbit', agent: 'Antigravity', title: tr('A quieter launch screen', '简化启动画面'),
    question: tr('What could we simplify in LaunchView.swift?', 'LaunchView.swift 里的哪些内容可以简化？'),
    reply: tr('I removed the second animation so the next train is visible right away.', '我移除了第二段动画，现在一打开就能看到下一班列车。'),
    task: tr('Check the launch screen with Reduce Motion on.', '开启「减少动态效果」后检查启动画面。')
  },
  {
    project: 'Atlas', agent: 'Codex', title: tr('Elevation profile', '海拔曲线'),
    question: tr('Mark the steepest section of the climb.', '标出爬坡最陡的路段。'),
    reply: tr('The steepest mile now stands out on the elevation chart in Atlas/Views/Trail.swift.', 'Atlas/Views/Trail.swift 中的海拔图已经标出了最陡的路段。'),
    task: tr('Verify the steepest mile on a short trail.', '用一条短路线检查最陡路段的标记。')
  }
]
let agent = 'all'
let selected = chats[0]
let mode = 'review'
const query = $('#query')
const task = $('#task')
const results = $('#results')
const preview = $('#draft')
const feedback = $('#feedback')
const initialFeedback = feedback.textContent

function showExample(which) {
  const panel = $('#' + which + '-panel')
  for (const section of all('.sheet')) section.hidden = section !== panel
  press('example', which === 'message' ? 'search' : which)
  $('.stage').dataset.view = which
}
all('[data-example]').forEach(button => {
  button.addEventListener('click', () => showExample(button.dataset.example))
})

// Construct text nodes rather than treating the visitor's query as HTML or a regular expression.
function highlight(text, term) {
  const output = document.createDocumentFragment()
  const index = term ? text.toLowerCase().indexOf(term) : -1
  if (index < 0) output.append(text)
  else output.append(text.slice(0, index), node('mark', text.slice(index, index + term.length)), text.slice(index + term.length))
  return output
}

function showMessage(chat, term) {
  selected = chat
  $('#message-title').textContent = chat.title
  const question = node('p', '', 'question')
  question.append(highlight(chat.question, term))
  const byline = node('p', '', 'byline')
  byline.append(symbol(chat.agent), chat.agent + ' · ' + chat.project)
  const excerpt = $('#excerpt')
  excerpt.replaceChildren(question, byline, highlight(chat.reply, term))
  excerpt.scrollTop = 0
  task.value = chat.task
  updateDraft()
  showExample('message')
  $('#return').focus({ preventScroll: true })
}

let lastResult
function search() {
  const term = query.value.trim().toLowerCase()
  const matches = chats.filter(chat =>
    (agent === 'all' || agent === chat.agent) &&
    [chat.question, chat.reply].some(t => t.toLowerCase().includes(term))
  )
  $('#count').textContent = tr(matches.length === 1 ? '1 match' : matches.length + ' matches', matches.length + ' 条匹配')
  results.replaceChildren()
  results.scrollTop = 0
  if (!matches.length) {
    results.append(node('p', tr('Try “offline”, “train” or “.swift”.', '试试「离线」「列车」或「.swift」。'), 'empty'))
  }
  for (const chat of matches) {
    const button = node('button')
    const title = node('strong', chat.title)
    title.append(node('small', chat.agent + ' · ' + chat.project))
    const snippet = node('span', '', 'snippet')
    const text = chat.question.toLowerCase().includes(term) ? chat.question : chat.reply
    const position = text.toLowerCase().indexOf(term)
    const start = Math.max(0, position - (zh ? 10 : 26))
    snippet.append(highlight(start ? '…' + text.slice(start) : text, term))
    button.append(symbol(chat.agent), title, snippet)
    button.addEventListener('click', () => {
      lastResult = button
      showMessage(chat, term)
    })
    results.append(button)
  }
}
query.addEventListener('input', search)
query.addEventListener('keydown', event => {
  if (!event.isComposing && event.key === 'Enter') results.querySelector('button')?.click()
})
all('[data-agent]').forEach(button => button.addEventListener('click', () => {
  agent = button.dataset.agent
  press('agent', agent)
  search()
}))
$('#return').addEventListener('click', () => {
  showExample('search')
  lastResult?.focus({ preventScroll: true })
})
$('#pass').addEventListener('click', () => {
  showExample('handoff')
  $('[data-task][aria-pressed="true"]').focus({ preventScroll: true })
})

function updateDraft() {
  const other = selected.agent === 'Codex' ? 'Antigravity' : 'Codex'
  const intent = {
    continue: tr('Continue this conversation in ' + selected.agent + '.', '在 ' + selected.agent + ' 的当前对话中继续。'),
    review: tr('Ask ' + other + ' for an independent, read-only review in a new chat.', '请 ' + other + ' 开启新对话，独立进行只读复核。'),
    investigate: tr('Ask ' + other + ' to investigate in a new chat and report what it finds.', '请 ' + other + ' 开启新对话，调查原因并报告发现。')
  }
  $('#source').textContent = selected.agent + ' · ' + selected.project + ' / ' + selected.title
  preview.textContent = intent[mode] + '\n' + selected.project + ' — ' + selected.reply + ' ' + task.value.trim()
  preview.scrollTop = 0
  feedback.textContent = initialFeedback
  $('#copy').disabled = !task.value.trim()
}
task.addEventListener('input', updateDraft)
all('[data-task]').forEach(button => button.addEventListener('click', () => {
  mode = button.dataset.task
  press('task', mode)
  updateDraft()
}))
$('#copy').addEventListener('click', async () => {
  const draft = preview.textContent
  try {
    await navigator.clipboard.writeText(draft)
    if (draft === preview.textContent) feedback.textContent = tr('Copied to clipboard.', '已复制到剪贴板。')
  } catch {
    const range = document.createRange()
    range.selectNodeContents(preview)
    const selection = window.getSelection()
    selection.removeAllRanges()
    selection.addRange(range)
    feedback.textContent = tr('Selected. Copy with ⌘C or Ctrl+C.', '已选中。按 ⌘C 或 Ctrl+C 复制。')
  }
})

const quotas = [
  { agent: 'Codex', remaining: [82, 64], reset: ['1h 32m', '4d 8h'], bars: [89, 58, 80, 79, 76, 65, 47], amount: '815K' },
  { agent: 'Antigravity', remaining: [73, 57], reset: ['4h 36m', '2d 7h'], bars: [22, 27, 61, 78, 49, 32, 41], amount: '536K' }
]
function showUsage(data) {
  press('usage', data.agent)
  const label = node('div')
  label.append(node('p', data.agent + tr(' · Tokens today', ' · 今日 token')), node('b', data.amount))
  const spark = node('div', '', 'spark' + (data.agent === 'Codex' ? '' : ' green'))
  spark.setAttribute('aria-hidden', 'true')
  for (const percent of data.bars) {
    const bar = node('i')
    bar.style.height = percent + '%'
    spark.append(bar)
  }
  const chart = node('div')
  chart.append(spark, node('p', tr('Last 7 days', '过去 7 天')))
  $('#usage').replaceChildren(label, chart)
}
for (const data of quotas) {
  const button = node('button')
  button.dataset.usage = data.agent
  const name = node('span', '', 'agent-name')
  name.append(symbol(data.agent), data.agent)
  button.append(name)
  data.remaining.forEach((amount, i) => {
    const line = node('span', '', 'meter-line')
    const track = node('i', '', 'track')
    const fill = node('i')
    fill.style.width = amount + '%'
    track.append(fill)
    const duration = i === 0 ? tr('5h', '5时') : tr('7d', '7天')
    const resetTime = tr(data.reset[i], data.reset[i].replace('d', '天').replace('h', '时').replace('m', '分').replace(' ', ''))
    line.append(node('span', duration), track, node('strong', amount + '%'), node('span', resetTime))
    button.append(line)
  })
  button.addEventListener('click', () => showUsage(data))
  $('#agents').append(button)
}

function reset() {
  selected = chats[0]
  query.value = tr('offline', '离线')
  agent = 'all'
  mode = 'review'
  task.value = selected.task
  press('agent', agent)
  press('task', mode)
  showUsage(quotas[0])
  search()
  updateDraft()
  showExample('search')
}
$('#reset').addEventListener('click', reset)
reset()
$('#demo').hidden = false
$('a[href="#demo"]').hidden = false
if (location.hash === '#demo') $('#demo').scrollIntoView({ behavior: 'instant' })
