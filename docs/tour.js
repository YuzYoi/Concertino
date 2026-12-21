'use strict'

const $ = selector => document.querySelector(selector)
const all = selector => Array.from(document.querySelectorAll(selector))
const requested = new URLSearchParams(location.search).get('lang')
const preferred = navigator.language.toLowerCase().split('-')[0]
const locale = ['zh', 'ja', 'en'].includes(requested) ? requested : (['zh', 'ja'].includes(preferred) ? preferred : 'en')
const tr = (en, cn, ja) => ({ en, zh: cn, ja })[locale]

document.documentElement.lang = tr('en', 'zh-Hans', 'ja')
document.title = tr('Concertino — A native Mac workspace for AI agents', 'Concertino — 让智能体围绕项目协作', 'Concertino — AI エージェントと進める開発')
if (locale !== 'en') {
  all('[data-' + locale + ']').forEach(el => { el.textContent = el.dataset[locale] })
  all('[data-' + locale + '-label]').forEach(el => el.setAttribute('aria-label', el.dataset[locale + 'Label']))
  $('meta[name=description]').content = $('.intro p').textContent
  $('.guide').href = 'https://github.com/YuzYoi/Concertino/blob/main/README.' + tr('en', 'zh-CN', 'ja') + '.md'
}
$('.brand').href = '?lang=' + locale
const language = $('.language')
for (const link of all('.languages a')) {
  if (link.lang.split('-')[0] === locale) link.setAttribute('aria-current', 'true')
  link.addEventListener('click', () => { link.hash = location.hash })
}
document.addEventListener('click', e => { if (!language.contains(e.target)) language.open = false })
language.addEventListener('focusout', e => {
  if (e.relatedTarget && !language.contains(e.relatedTarget)) language.open = false
})
language.addEventListener('keydown', e => {
  if (e.key === 'Escape') {
    language.open = false
    language.querySelector('summary').focus()
  }
})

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

function press(key, value, root = document) {
  root.querySelectorAll('[data-' + key + ']').forEach(el => {
    el.setAttribute('aria-pressed', String(el.dataset[key] === value))
  })
}

// Native captures are available separately from the interactive window.
const scenes = all('[data-scene]')
let current = 0
const viewer = $('#viewer')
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
  setZoom(false)
  current = (index + scenes.length) % scenes.length
  const button = scenes[current]
  $('#viewer-title').textContent = button.textContent + '  ·  ' + (current + 1) + ' / ' + scenes.length
  $('#viewer img').src = 'assets/' + button.dataset.scene + '.webp'
  $('#viewer img').alt = 'Concertino — ' + button.textContent
}
$('#expand-shot').hidden = false
$('#expand-shot').addEventListener('click', () => {
  showScene(Math.max(0, scenes.findIndex(s => s.getAttribute('aria-pressed') === 'true')))
  if (viewer.showModal) viewer.showModal()
  else window.location.assign($('#viewer img').src)
})
$('#close').addEventListener('click', () => viewer.close())
$('#next').addEventListener('click', () => showScene(current + 1))
$('#prev').addEventListener('click', () => showScene(current - 1))
viewer.addEventListener('keydown', event => {
  if (event.key !== 'ArrowRight' && event.key !== 'ArrowLeft') return
  if (viewer.classList.contains('zoomed') && event.target === viewport) return
  event.preventDefault()
  showScene(current + (event.key === 'ArrowRight' ? 1 : -1))
})
viewer.addEventListener('click', event => { if (event.target === viewer) viewer.close() })

const chats = [
  {
    project: 'Atlas', agent: 'Codex', title: tr('Offline trail maps', '离线徒步地图', '登山地図のオフライン保存'),
    question: tr('Keep my saved map until the new one is ready.', '请在新地图准备好之前保留旧地图。', '新しい地図の準備ができるまで、今の地図を残しておいて。'),
    reply: tr('Your offline map stays available until Atlas has downloaded and checked every new tile.', 'Atlas 会保留离线地图，直到新版的所有图块下载并校验完成。', '全タイルのダウンロードと検証が終わるまで、今の地図をオフラインで使えるようにしました。'),
    task: tr('Check what happens if the download stops halfway.', '检查地图下载中断时能否继续使用旧地图。', 'ダウンロードが中断しても以前の地図を開けるか確認してください。')
  },
  {
    project: 'Atlas', agent: 'Antigravity', title: tr('Review map downloads', '复核地图下载', '地図のダウンロードを検証'),
    question: tr('Try interrupting a map update on the Ridge Trail.', '试试在山脊步道地图更新时中断下载。', '尾根コースの地図を更新している途中で、通信を切ってみて。'),
    reply: tr('The old offline map still opened after I interrupted the update and relaunched Atlas in airplane mode.', '我中断了更新，在飞行模式下重新启动 Atlas，旧的离线地图依然可以打开。', '更新を中断し、機内モードで Atlas を再起動しても、元のオフライン地図を開けました。'),
    task: tr('Check whether the tests cover interrupted downloads.', '检查现有测试是否覆盖下载中断。', 'ダウンロードの中断がテスト項目に含まれるか確認してください。')
  },
  {
    project: 'Field Notes', agent: 'Codex', title: tr('Sync field observations', '同步野外观察记录', '観察記録の同期'),
    question: tr('Can I write notes offline? Save each observation on this device and sync it when I reconnect.', '我可以离线写笔记吗？先把每条观察记录保存在设备里，联网后再同步。', 'オフラインでメモを取りたい。観察記録を端末に保存して、再接続したら同期できる？'),
    reply: tr('New observations now queue locally until the connection returns.', '新记录会加入本机队列，恢复网络后自动同步。', '新しい記録を端末に保存し、接続が戻ったら自動で同期するようにしました。'),
    task: tr('Check that reconnecting never creates duplicate notes.', '确认重新联网不会产生重复笔记。', '再接続でメモが重複しないか確認してください。')
  },
  {
    project: 'Orbit', agent: 'Antigravity', title: tr('A quieter launch screen', '简化启动画面', '起動画面をシンプルに'),
    question: tr('What could we simplify in LaunchView.swift?', 'LaunchView.swift 里的哪些内容可以简化？', 'LaunchView.swift でもっと簡素にできるところは？'),
    reply: tr('I removed the second animation so the next train is visible right away.', '我移除了第二段动画，现在一打开就能看到下一班列车。', '2つ目のアニメーションを削除して、すぐに次の電車が見えるようにしました。'),
    task: tr('Check the launch screen with Reduce Motion on.', '开启「减少动态效果」后检查启动画面。', '「視差効果を減らす」をオンにして起動画面を確認してください。')
  },
  {
    project: 'Atlas', agent: 'Codex', title: tr('Elevation profile', '海拔曲线', '標高グラフ'),
    question: tr('Mark the steepest section of the climb.', '标出爬坡最陡的路段。', '一番勾配のきつい区間を示して。'),
    reply: tr('The steepest mile now stands out on the elevation chart in Atlas/Views/Trail.swift.', 'Atlas/Views/Trail.swift 中的海拔图已经标出了最陡的路段。', 'Atlas/Views/Trail.swift の標高グラフで一番急な区間を強調しました。'),
    task: tr('Verify the steepest mile on a short trail.', '用一条短路线检查最陡路段的标记。', '短いコースでも正しく強調されるか確認してください。')
  },
  {
    project: 'Prism', agent: 'Antigravity', title: tr('Night palette', '夜间配色', '夜間の配色'),
    question: tr('Are labels readable at night?', '晚上能看清标签吗？', '夜でもラベルが読める？'),
    reply: tr('I raised the contrast of secondary labels in Colors.swift.', '我在 Colors.swift 里提高了次要标签的对比度。', 'Colors.swift で補助ラベルのコントラストを上げました。'),
    task: tr('Review contrast in dark mode.', '检查深色模式下的对比度。', 'ダークモードでのコントラストを確認してください。')
  },
  {
    project: 'Studio', agent: 'Codex', title: tr('Track volume', '音轨音量', 'トラックの音量'),
    question: tr('Keep a level for each track.', '给每条音轨保留独立音量。', '音量をトラックごとに保存して。'),
    reply: tr('The mixer restores each fader when you reopen a song.', '重新打开歌曲，混音器会恢复各个推子的音量。', '曲を開き直すと、ミキサーが各フェーダーの位置を復元します。'),
    task: tr('Test reopening a mix.', '测试重新打开混音。', 'ミックスを開き直して試してください。')
  },
  {
    project: 'Lighthouse', agent: 'Antigravity', title: tr('Tide alerts', '潮汐提醒', '潮位の通知'),
    question: tr('When should we warn people to leave the beach?', '应该什么时候提示游客离开海滩？', '浜辺から戻るように知らせるのはいつ？'),
    reply: tr('The alert fires 30 minutes before high tide.', '涨到最高潮位前 30 分钟发出提醒。', '満潮の30分前に通知します。'),
    task: tr('Test alerts across time zones.', '测试跨时区提醒。', '異なるタイムゾーンで確認してください。')
  },
  {
    project: 'Orbit', agent: 'Codex', title: tr('Saved departures', '收藏车次', 'お気に入りの電車'),
    question: tr('Let me pin the last train home.', '我想置顶回家的末班车。', '帰りの終電を一番上に固定したい。'),
    reply: tr('The station card keeps your pinned departure at the top.', '站点卡片会把你收藏的车次放在顶部。', '駅のカードの先頭に選んだ電車を固定しました。'),
    task: tr('Check overnight schedules.', '核对跨午夜的时刻表。', '日付をまたぐ時刻を確認してください。')
  },
  {
    project: tr('Standalone', '独立会话', '独立セッション'), agent: 'Codex', title: tr('Piano practice', '钢琴练习', 'ピアノの練習'),
    question: tr('How do I practise a tricky passage?', '一段难弹的旋律怎么练习？', '苦手なフレーズの練習方法は？'),
    reply: tr('Start with two bars at half speed. Play them three times before increasing the tempo.', '从两个小节开始，用一半的速度连弹三遍，再慢慢提速。', 'まず2小節を半分の速さで3回弾いてから、少しずつテンポを上げましょう。'),
    task: tr('Plan the next practice session.', '安排下次练习。', '次の練習メニューを作ってください。')
  }
]
const quotas = [
  { agent: 'Codex', remaining: [82, 64], reset: ['1h 32m', '4d 8h'], bars: [34, 49, 70, 98, 43, 76, 40], amount: '815K', week: '8.2M' },
  { agent: 'Antigravity', remaining: [73, 57], reset: ['4h 36m', '2d 7h'], bars: [51, 30, 98, 52, 69, 32, 45], amount: '536K', week: '4.7M' }
]

function sparkline(data) {
  const spark = node('div', '', 'spark' + (data.agent === 'Codex' ? '' : ' green'))
  spark.setAttribute('aria-hidden', 'true')
  for (const percent of data.bars) {
    const bar = node('i')
    bar.style.height = percent + '%'
    spark.append(bar)
  }
  return spark
}

// Construct text nodes rather than treating the visitor's query as HTML or a regular expression.
function highlight(text, term) {
  const output = document.createDocumentFragment()
  const index = term ? text.toLowerCase().indexOf(term) : -1
  if (index < 0) output.append(text)
  else output.append(text.slice(0, index), node('mark', text.slice(index, index + term.length)), text.slice(index + term.length))
  return output
}

// A shared set of panels. The desktop and workflow keep independent inputs and selections.
function createTour(root, prefix, onChange, projectNotes = []) {
  const part = name => root.querySelector('[data-part="' + name + '"]')
  const pressHere = (key, value) => press(key, value, root)
  for (const section of root.querySelectorAll('.sheet')) {
    const title = section.querySelector('h3')
    title.id = prefix + title.dataset.part
    section.setAttribute('aria-labelledby', title.id)
  }
  part('task').id = prefix + 'task'
  root.querySelector('label').htmlFor = part('task').id
  let agent = 'all'
  let selected = chats[0]
  let mode = 'review'
  const query = part('query')
  const task = part('task')
  const results = part('results')
  const preview = part('draft')
  const feedback = part('feedback')
  const choices = part('notes')

  function showExample(which) {
    const panel = part(which + '-panel')
    for (const section of root.querySelectorAll('.sheet')) section.hidden = section !== panel
    root.dataset.view = which
    onChange(which === 'message' ? 'search' : which)
  }

  function setTask(chat) {
    selected = chat
    task.value = chat.task
    choices.replaceChildren()
    for (const note of projectNotes) {
      // The source reply is already part of the draft.
      if (note === chat || note.project !== chat.project) continue
      const line = node('label')
      const check = node('input')
      check.type = 'checkbox'
      check.value = note.reply
      check.addEventListener('change', updateDraft)
      line.append(check, node('span', tr('Include note · ', '附上笔记 · ', 'メモを添付 · ') + note.title))
      choices.append(line)
    }
    choices.hidden = !choices.childElementCount
    updateDraft()
  }

  function showMessage(chat, term) {
    part('message-title').textContent = chat.title
    const question = node('p', '', 'question')
    question.append(highlight(chat.question, term))
    const byline = node('p', '', 'byline')
    byline.append(symbol(chat.agent), chat.agent + ' · ' + chat.project)
    const excerpt = part('excerpt')
    excerpt.replaceChildren(question, byline, highlight(chat.reply, term))
    excerpt.scrollTop = 0
    setTask(chat)
    showExample('message')
    part('return').focus({ preventScroll: true })
  }

  let lastResult
  function search() {
    const term = query.value.trim().toLowerCase()
    lastResult = null
    const matches = chats.filter(chat =>
      (agent === 'all' || agent === chat.agent) &&
      [chat.question, chat.reply].some(t => t.toLowerCase().includes(term))
    )
    part('count').textContent = tr(matches.length === 1 ? '1 match' : matches.length + ' matches', matches.length + ' 条匹配', matches.length + '件の一致')
    results.replaceChildren()
    results.scrollTop = 0
    if (!matches.length) {
      results.append(node('p', tr('Try “offline”, “train” or “.swift”.', '试试「离线」「列车」或「.swift」。', '「オフライン」「電車」「.swift」を試してください。'), 'empty'))
    }
    for (const chat of matches) {
      const button = node('button')
      const title = node('strong', chat.title)
      title.append(node('small', chat.agent + ' · ' + chat.project))
      const snippet = node('span', '', 'snippet')
      const text = chat.question.toLowerCase().includes(term) ? chat.question : chat.reply
      const position = text.toLowerCase().indexOf(term)
      const start = Math.max(0, position - (locale === 'en' ? 26 : 10))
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
    if (event.isComposing || event.key !== 'Enter') return
    // Opening the result focuses its Back button. Don't activate it with the same Return.
    event.preventDefault()
    results.querySelector('button')?.click()
  })
  root.querySelectorAll('[data-agent]').forEach(button => button.addEventListener('click', () => {
    agent = button.dataset.agent
    pressHere('agent', agent)
    search()
  }))
  part('return').addEventListener('click', () => {
    showExample('search')
    lastResult?.focus({ preventScroll: true })
  })
  part('pass').addEventListener('click', () => {
    showExample('handoff')
    root.querySelector('[data-task][aria-pressed="true"]').focus({ preventScroll: true })
  })

  function updateDraft() {
    const other = selected.agent === 'Codex' ? 'Antigravity' : 'Codex'
    const intent = {
      continue: tr('Continue this conversation in ' + selected.agent + '.', '在 ' + selected.agent + ' 的当前对话中继续。', selected.agent + ' の現在の会話で作業を続けてください。'),
      review: tr('Ask ' + other + ' for an independent, read-only review in a new chat.', '请 ' + other + ' 开启新对话，独立进行只读复核。', other + ' の新しいチャットで、変更を加えずに独立レビューを依頼してください。'),
      investigate: tr('Ask ' + other + ' to investigate in a new chat and report what it finds.', '请 ' + other + ' 开启新对话，调查原因并报告发现。', other + ' の新しいチャットで、原因の調査と結果の報告を依頼してください。')
    }
    part('source').textContent = selected.agent + ' · ' + selected.project + ' / ' + selected.title
    const extra = Array.from(choices.querySelectorAll(':checked'), check => check.value)
    preview.textContent = [intent[mode], selected.project + ' — ' + selected.reply, ...extra, task.value.trim()].join('\n')
    preview.scrollTop = 0
    feedback.textContent = ''
    part('copy').disabled = !task.value.trim()
  }
  task.addEventListener('input', updateDraft)
  root.querySelectorAll('[data-task]').forEach(button => button.addEventListener('click', () => {
    mode = button.dataset.task
    pressHere('task', mode)
    updateDraft()
  }))
  part('copy').addEventListener('click', async () => {
    const draft = preview.textContent
    try {
      await navigator.clipboard.writeText(draft)
      if (draft === preview.textContent) feedback.textContent = tr('Copied to clipboard.', '已复制到剪贴板。', 'コピーしました。')
    } catch {
      const range = document.createRange()
      range.selectNodeContents(preview)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
      feedback.textContent = tr('Selected. Copy with ⌘C or Ctrl+C.', '已选中。按 ⌘C 或 Ctrl+C 复制。', '選択しました。⌘C または Ctrl+C でコピーしてください。')
    }
  })

  function showUsage(data) {
    pressHere('usage', data.agent)
    const label = node('div')
    label.append(node('p', data.agent + tr(' · Tokens today', ' · 今日 token', ' · 今日のトークン数')), node('b', data.amount))
    const spark = sparkline(data)
    const chart = node('div')
    chart.append(spark, node('p', tr('Last 7 days', '最近 7 天', '過去7日間') + ' · ' + data.week))
    part('usage').replaceChildren(label, chart)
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
      const duration = i === 0 ? tr('5h', '5时', '5時間') : tr('7d', '7天', '7日')
      const resetTime = data.reset[i].replace('d', tr('d', '天', '日')).replace('h', tr('h', '时', '時間')).replace('m', tr('m', '分', '分')).replace(' ', tr(' ', '', ''))
      line.append(node('span', duration), track, node('strong', amount + '%'), node('span', resetTime))
      button.append(line)
    })
    button.addEventListener('click', () => showUsage(data))
    part('agents').append(button)
  }

  function reset() {
    selected = chats[0]
    query.value = tr('offline', '离线', 'オフライン')
    agent = 'all'
    mode = 'review'
    pressHere('agent', agent)
    pressHere('task', mode)
    showUsage(quotas[0])
    search()
    setTask(selected)
    showExample('search')
  }

  reset()
  root.querySelector('.demo-reset')?.addEventListener('click', reset)
  return {
    reset,
    open(which, item) {
      if (which === 'quota') showUsage(item || quotas[0])
      if (which === 'handoff' && item) setTask(item)
      if (which === 'search' && item !== undefined) {
        query.value = item
        agent = 'all'
        pressHere('agent', agent)
        search()
      }
      showExample(which)
      if (which === 'search') {
        query.focus({ preventScroll: true })
        query.select()
      }
    }
  }
}

const desktopPanels = $('.stage').cloneNode(true)
desktopPanels.querySelector('.demo-reset').remove()
const workflow = createTour($('#demo .stage'), 'workflow-', view => press('example', view))
all('[data-example]').forEach(button => button.addEventListener('click', () => workflow.open(button.dataset.example)))
$('#demo').hidden = false
$('a[href="#demo"]').hidden = false
if (location.hash === '#demo') $('#demo').scrollIntoView({ behavior: 'instant' })
