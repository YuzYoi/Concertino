'use strict'

const SESSION_MODELS = {
  Codex: ['GPT-6.3 Astra', 'GPT-6.2 Sol', 'GPT-6.2 Astra', 'GPT-6.1 Terra'],
  Antigravity: ['Gemini Neon', 'Gemini Carbon', 'Gemini Hydrogen', 'Gemini Helium', 'Claude Opus 5.5', 'Claude Sonnet 5.5']
}

function sessionModelMenu(ui, agent, state) {
  const automatic = tr('Automatic', '自动', '自動')
  const effort = [tr('Low', '低', '低'), tr('Medium', '中', '中'), tr('High', '高', '高')]
  const models = [automatic, ...(SESSION_MODELS[agent] || ['GPT-6.3 Astra'])]
  const options = models.flatMap((model, i) => effort.map((label, j) => [i + '-' + j, model + ' · ' + label]))
  const current = state.model && options.some(([k]) => k === state.model) ? state.model : '0-2'
  state.model = current
  const menu = valueMenu(ui, agent + ' · ' + tr('Models & effort', '模型与推理强度', 'モデルと推論の強度'),
    options, current, v => { state.model = v; update() })
  menu.dataset.agent = agent
  const update = () => {
    const [i, j] = (state.model || '0-2').split('-').map(Number)
    menu.querySelector('span').replaceChildren((models[i] || automatic) + ' ', node('span', effort[j] || effort[2], 'pj-effort'))
  }
  update()
  return menu
}

// All edits in the tour stay in this page's sample library.
function renderProject(ui, chat) {
  const { box, button, icon, tool, named, names, main, session } = ui
  const standalone = chat.project === ui.standalone
  const paired = c => session.pairs.get(c) || new Set()
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)')
  const page = box('pj-reader')
  page.dataset.agent = chat.agent

  let activePopover = null
  let activeOwner = null
  let timers = []
  let activeRun = 0

  function closePopover(returnFocus = false) {
    if (!activePopover) return
    const owner = activeOwner
    activePopover.remove()
    owner?.setAttribute('aria-expanded', 'false')
    activePopover = null
    activeOwner = null
    if (returnFocus && owner?.isConnected) owner.focus({ preventScroll: true })
  }

  function openPopover(owner, content, width = 340) {
    if (activePopover && activeOwner === owner) {
      closePopover()
      return
    }
    closePopover()
    const pop = box('pj-popover', content)
    pop.style.width = width + 'px'
    pop.setAttribute('role', 'dialog')
    activePopover = pop
    activeOwner = owner
    owner.setAttribute('aria-expanded', 'true')
    page.append(pop)

    const scale = ui.scale || 1
    const frame = page.getBoundingClientRect()
    const rect = owner.getBoundingClientRect()
    const popW = pop.offsetWidth || width
    const left = Math.max(8, Math.min((rect.right - frame.left) / scale - popW, page.clientWidth - popW - 8))
    const top = Math.max(8, Math.min((rect.bottom - frame.top) / scale + 6, page.clientHeight - pop.offsetHeight - 8))
    pop.style.left = left + 'px'
    pop.style.top = top + 'px'
    if (ui.enter) ui.enter(pop, 0, -3)
    pop.querySelector('button')?.focus({ preventScroll: true })
  }

  const onPointerDown = e => {
    if (activePopover && !activePopover.contains(e.target) && !activeOwner?.contains(e.target)) closePopover()
  }
  const onKeyDown = e => {
    if (e.key === 'Escape' && activePopover) {
      e.stopPropagation()
      closePopover(true)
    }
  }
  document.addEventListener('pointerdown', onPointerDown)
  page.addEventListener('keydown', onKeyDown)

  // ---- Safe DOM-only Markdown renderer (matches MessageBody.swift subset) ----
  function renderMath(raw, display) {
    const cleaned = raw.trim()
      .replace(/\\text\{([^}]*)\}/g, '$1')
      .replace(/\\approx/g, '≈')
      .replace(/\\cdot/g, '·')
      .replace(/\\times/g, '×')
      .replace(/\\Delta/g, 'Δ')
      .replace(/\\le/g, '≤')
      .replace(/\\ge/g, '≥')
      .replace(/\\neq/g, '≠')
      .replace(/\\([a-zA-Z]+)/g, '$1')
      .replace(/\\\s/g, ' ')
    const el = node(display ? 'div' : 'span', '', display ? 'pj-math-block' : 'pj-math-inline')
    const re = /([_^])(?:\{([^}]*)\}|([a-zA-Z0-9]))/g
    let last = 0, m
    while ((m = re.exec(cleaned))) {
      if (m.index > last) el.append(document.createTextNode(cleaned.slice(last, m.index)))
      el.append(node(m[1] === '_' ? 'sub' : 'sup', m[2] ?? m[3]))
      last = re.lastIndex
    }
    if (last < cleaned.length) el.append(document.createTextNode(cleaned.slice(last)))
    return el
  }

  function appendInline(parent, text) {
    const re = /(\*\*[^*]+\*\*|`[^`\n]+`|\$(?!\s)[^$\n]+?(?<!\s)\$)/g
    let last = 0, m
    while ((m = re.exec(text))) {
      if (m.index > last) parent.append(document.createTextNode(text.slice(last, m.index)))
      const tok = m[0]
      if (tok.startsWith('**')) parent.append(node('strong', tok.slice(2, -2)))
      else if (tok.startsWith('`')) parent.append(node('code', tok.slice(1, -1), 'pj-inline-code'))
      else parent.append(renderMath(tok.slice(1, -1), false))
      last = re.lastIndex
    }
    if (last < text.length) parent.append(document.createTextNode(text.slice(last)))
  }

  function renderCode(lang, source) {
    const copyBtn = tool('copy-icon', tr('Copy code', '复制代码', 'コードをコピー'), () => ui.copy(source), 'pj-code-copy')
    const head = box('pj-line pj-code-head', node('span', lang || 'code', 'pj-code-lang'), box('desk-spacer'), copyBtn)
    const pre = node('pre', source, 'pj-code-body')
    return box('pj-code-card', head, pre)
  }

  function renderTable(rows) {
    const table = node('table', '', 'pj-table')
    const thead = node('thead')
    const tbody = node('tbody')
    rows.forEach((cells, r) => {
      const row = node('tr')
      cells.forEach(text => {
        const cell = node(r === 0 ? 'th' : 'td')
        appendInline(cell, text.trim())
        row.append(cell)
      })
      ;(r === 0 ? thead : tbody).append(row)
    })
    table.append(thead, tbody)
    return box('pj-table-wrap', table)
  }

  function renderRich(container, text) {
    container.replaceChildren()
    const lines = text.split('\n')
    let i = 0
    while (i < lines.length) {
      const line = lines[i]
      if (!line.trim()) { i++; continue }
      if (line.trim().startsWith('```')) {
        const lang = line.trim().slice(3).trim()
        const code = []
        i++
        while (i < lines.length && !lines[i].trim().startsWith('```')) { code.push(lines[i]); i++ }
        if (i < lines.length) i++
        container.append(renderCode(lang, code.join('\n')))
        continue
      }
      if (line.trim().startsWith('$$') && line.trim().endsWith('$$') && line.trim().length > 4) {
        container.append(box('pj-math-wrap', renderMath(line.trim().slice(2, -2), true)))
        i++
        continue
      }
      if (line.includes('|') && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$/.test(lines[i + 1])) {
        const split = r => r.trim().replace(/^\|/, '').replace(/\|$/, '').split('|')
        const rows = [split(line)]
        i += 2
        while (i < lines.length && lines[i].includes('|') && lines[i].trim()) { rows.push(split(lines[i])); i++ }
        container.append(renderTable(rows))
        continue
      }
      if (/^\s*[-*]\s+/.test(line)) {
        const ul = node('ul', '', 'pj-list-md')
        while (i < lines.length && /^\s*[-*]\s+/.test(lines[i])) {
          const li = node('li')
          appendInline(li, lines[i].replace(/^\s*[-*]\s+/, ''))
          ul.append(li)
          i++
        }
        container.append(ul)
        continue
      }
      const p = node('p', '', 'pj-md-p')
      appendInline(p, line)
      container.append(p)
      i++
    }
  }

  // ---- SessionToolbar (matches SessionToolbar.swift & assets/features/*/session.png) ----
  const linkLabel = tr('Link sessions', '关联会话', 'セッションをリンク')
  const linksLabel = tr('Linked sessions', '关联会话', '関連セッション')
  const moveLabel = tr('Move session…', '移动会话…', 'セッションを移動…')
  const unlinkLabel = tr('Unlink session', '解除会话关联', 'セッションの関連付けを解除')
  const name = node('strong', chat.title, 'pj-title')
  name.title = chat.title
  const messages = box('pj-messages')
  const header = box('pj-header',
    box('pj-line pj-caption', symbol(chat.agent), node('span', chat.client), box('desk-spacer'),
      node('span', ui.timestamp(chat, true), 'pj-time')),
    name)
  const location = node('span', standalone ? ui.standalone : '/Projects/' + chat.project, 'pj-path')
  location.title = location.textContent

  function setLink(left, right, adding) {
    const peers = paired(left)
    if (adding) peers.add(right)
    else peers.delete(right)
    session.pairs.set(left, peers)
    if (peers.size) ui.links.set(left, peers.values().next().value)
    else ui.links.delete(left)
  }

  function choosePeer() {
    closePopover()
    const rank = c => paired(chat).has(c) ? 0 : c.project === chat.project ? 1 : 2
    const choices = ui.chats()
      .filter(c => c.agent !== chat.agent && (c.project !== ui.standalone || paired(chat).has(c)))
      .sort((a, b) => rank(a) - rank(b) || a.days - b.days || b.time.localeCompare(a.time))
    const rows = box('pj-list')
    const draw = (text = '') => {
      rows.replaceChildren()
      for (const other of choices) {
        if (!(other.title + ' ' + other.project).toLowerCase().includes(text.trim().toLowerCase())) continue
        const current = paired(chat).has(other)
        const row = button('pj-line pj-choice', () => {
          setLink(chat, other, !current)
          setLink(other, chat, !current)
          syncLinkButton()
          ui.drawSidebar()
          draw(text)
          rows.querySelector('[data-key="' + other.id + '"]')?.focus({ preventScroll: true })
        }, symbol(other.agent), node('span', other.title), box('desk-spacer'), node('small', other.project))
        row.title = other.title + ' · ' + other.project
        row.setAttribute('aria-pressed', current)
        row.dataset.key = other.id
        if (current) row.append(icon('check'))
        rows.append(row)
      }
      if (!rows.childElementCount) rows.append(node('small', tr('No matching sessions', '没有匹配的会话', '一致するセッションはありません')))
    }
    const search = ui.searchField({ prompt: names.titles, history: false, change: draw, submit: () => rows.querySelector('button')?.focus() })
    draw()
    ui.dialog(linkLabel, box('pj-picker', search.element, rows), { width: 414, height: 346 })
    search.input.focus({ preventScroll: true })
  }

  function openLinkedPopover() {
    const list = [...paired(chat)]
    if (!list.length) return choosePeer()
    const head = box('pj-line pj-pop-head',
      node('strong', linksLabel),
      box('desk-spacer'),
      button('pj-mini-pill', choosePeer, tr('Link', '关联', 'リンク')))
    const rows = box('pj-pop-list')
    for (const other of list) {
      const jump = button('pj-pop-row', () => {
        closePopover()
        ui.openChat(other)
      }, symbol(other.agent),
        box('pj-pop-meta', node('strong', other.title), node('small', other.client + ' · ' + other.project)),
        node('small', ui.timestamp(other), 'pj-pop-time'))
      const unlink = tool('cross', unlinkLabel, () => {
        setLink(chat, other, false)
        setLink(other, chat, false)
        syncLinkButton()
        ui.drawSidebar()
        if (paired(chat).size) { closePopover(); openLinkedPopover() }
        else closePopover(true)
      }, 'pj-unlink')
      rows.append(box('pj-line pj-pop-row-wrap', jump, unlink))
    }
    openPopover(pairing, box('pj-pop-body', head, rows), 344)
  }

  function chooseFolder() {
    closePopover()
    const rows = box('pj-list')
    for (const project of [...ui.projects, ui.standalone]) {
      const row = button('pj-line pj-choice', () => {
        chat.project = project
        ui.closePopup()
        ui.openChat(chat)
      }, icon(project === ui.standalone ? 'bubbles' : 'folder'), project, box('desk-spacer'))
      row.disabled = chat.project === project
      if (chat.project === project) row.append(icon('check'))
      rows.append(row)
    }
    const detail = tr('Only the example project changes. Your files stay untouched.', '只移动演示会话，不会更改你的文件。', '移動するのはサンプルの会話だけです。実際のファイルは変更されません。')
    ui.dialog(moveLabel, box('pj-picker', node('small', detail), rows), { width: 410, height: 406 })
  }

  function changes() {
    const entries = {
      'Atlas': ['MapCache.swift', 'let tiles = try await download(region)', 'try verify(tiles)', 'try replaceMap(with: tiles)'],
      'Orbit': ['Departures.swift', 'let departures = try await timetable.load()', 'return departures.sorted(by: pinnedFirst)']
    }
    const [file, ...code] = entries[chat.project]
    const sample = node('small', tr('Example change', '示例改动', '変更例') + ' · ' + file)
    ui.dialog('Git · ' + chat.project, box('pj-picker', sample, node('pre', code.map(line => '+ ' + line).join('\n'), 'pj-diff')), { width: 500, height: 230 })
  }

  const tools = box('pj-line pj-tools', tool('move-chat', moveLabel, chooseFolder))
  if (['Atlas', 'Orbit'].includes(chat.project)) tools.append(tool('branch', tr('Git changes', 'Git 改动', 'Git の変更'), changes))
  const clientLabel = tr('Open in ' + chat.client, '在 ' + chat.client + ' 中打开', chat.client + ' で開く')
  tools.append(
    tool('open-window', clientLabel, () => ui.announce(tr('The Mac app opens this session in ', 'Mac 应用会在原客户端打开这条会话 · ', 'Mac 版でこの会話を開きます · ') + chat.client)),
    tool('copy-icon', tr('Copy session link', '复制会话链接', 'セッションリンクをコピー'), () => ui.copy(ui.chatURL(chat))))
  const pairing = tool('link', linkLabel, openLinkedPopover)
  pairing.setAttribute('aria-haspopup', 'dialog')
  pairing.setAttribute('aria-expanded', 'false')
  if (!chat.child && !chat.archived && !chat.cli) tools.append(pairing)

  function syncLinkButton() {
    const count = paired(chat).size
    pairing.classList.toggle('linked', count > 0)
    named(pairing, count ? linksLabel + ' · ' + count : linkLabel)
  }
  syncLinkButton()

  header.append(box('pj-line pj-location', icon(standalone ? 'bubbles' : 'folder'), location, box('desk-spacer'), tools))

  // ---- Messages ----
  let match
  function message(role, value, turn, rich = false) {
    const question = role === 'question'
    const line = box('pj-message ' + (question ? 'pj-question' : 'pj-reply'))
    if (!question) line.append(node('small', chat.agent, 'pj-caption'))
    const body = box('pj-text')
    if (turn === ui.hit?.turn && role === ui.hit.role) {
      match = body
      body.append(highlight(value, ui.hit.term || ''))
      body.classList.add('pj-match')
    } else if (!question && rich) {
      body.classList.add('pj-rich')
      renderRich(body, value)
    } else {
      body.textContent = value
    }
    line.append(body, tool('copy-icon', tr('Copy message', '复制消息', 'メッセージをコピー'), () => ui.copy(value), 'pj-copy'))
    messages.append(line)
  }

  for (const [index, turn] of chat.turns.entries()) {
    for (const role of ['question', 'reply']) if (turn[role]) message(role, turn[role], index)
  }
  page.append(header, messages)

  // ---- Real SessionComposer (zero invented pills/badges; auto-prefill on focus) ----
  function clearTimers() {
    activeRun++
    for (const id of timers) clearTimeout(id)
    timers = []
  }

  if (!chat.archived && !chat.child && !chat.cli) {
    const followUps = typeof sessionSampleFollowUps === 'function' ? sessionSampleFollowUps(chat) : []
    const state = session.drafts.get(chat) || { model: '', text: '', sent: [], cursor: 0 }
    state.cursor ??= 0
    session.drafts.set(chat, state)

    for (const entry of state.sent) {
      if (typeof entry === 'string') message('question', entry, -1)
      else {
        message('question', entry.prompt, -1)
        if (entry.reply) message('reply', entry.reply, -1, true)
      }
    }

    let sending = false
    const statusLabel = node('span')
    const statusRow = box('pj-line pj-delivery', node('i', '', 'pj-delivery-spinner'), statusLabel, box('desk-spacer'))
    statusRow.setAttribute('role', 'status')
    statusRow.hidden = true

    const input = node('textarea')
    input.rows = 1
    input.maxLength = 800
    input.placeholder = tr(
      'Reply in the original ' + chat.agent + ' conversation',
      '在 ' + chat.agent + ' 原会话中回复',
      chat.agent + ' の元の会話に返信'
    )
    input.setAttribute('aria-label', input.placeholder)
    input.value = state.text

    const cancelSend = () => {
      if (!sending) return
      clearTimers()
      sending = false
      statusRow.hidden = true
      sync()
    }
    statusRow.append(tool('cross', tr('Cancel', '取消', 'キャンセル'), cancelSend, 'pj-delivery-cancel'))

    const send = tool('flight', tr('Send to this session', '发送到当前会话', 'このセッションに送信'), () => submit(), 'pj-send')
    const sync = () => {
      state.text = input.value
      send.disabled = sending || !input.value.trim()
    }

    // Focusing/clicking the empty real composer gently prefills the next curated prompt.
    let prefilling = false
    const prefillNext = () => {
      if (sending || prefilling || input.value || !followUps.length) return
      const next = followUps[state.cursor % followUps.length].prompt
      if (reducedMotion.matches) {
        input.value = next
        sync()
        return
      }
      prefilling = true
      const run = activeRun
      let i = 0
      const step = () => {
        if (run !== activeRun || !page.isConnected || sending) { prefilling = false; return }
        i = Math.min(next.length, i + Math.max(2, Math.ceil(next.length / 22)))
        input.value = next.slice(0, i)
        sync()
        if (i < next.length) timers.push(setTimeout(step, 18))
        else prefilling = false
      }
      step()
    }
    input.addEventListener('pointerdown', prefillNext)
    input.addEventListener('focus', prefillNext)
    input.addEventListener('input', () => {
      if (prefilling) {
        clearTimers()
        prefilling = false
      }
      sync()
    })

    const submit = () => {
      const prompt = input.value.trim()
      if (sending || !prompt) return
      clearTimers()
      prefilling = false
      const run = activeRun
      const matched = followUps.find(item => item.prompt.trim() === prompt)
      if (matched) state.cursor = (followUps.indexOf(matched) + 1) % followUps.length
      const replyText = matched?.reply || tr(
        'Verified **“' + prompt + '”** in `' + chat.project + '`. Existing saved state stays intact.',
        '已在 `' + chat.project + '` 中核对「**' + prompt + '**」。现有已保存状态保持不变。',
        '`' + chat.project + '` で「**' + prompt + '**」を確認しました。保存済みの状態は維持されます。'
      )

      input.value = ''
      sending = true
      sync()
      message('question', prompt, -1)
      messages.scrollTop = messages.scrollHeight

      const finish = () => {
        if (run !== activeRun || !page.isConnected) return
        statusRow.hidden = true
        sending = false
        state.sent.push({ prompt, reply: replyText })
        message('reply', replyText, -1, true)
        sync()
        messages.scrollTop = messages.scrollHeight
      }

      if (reducedMotion.matches) {
        finish()
        return
      }
      statusRow.hidden = false
      statusLabel.textContent = chat.agent + ' · ' + tr('Waiting for a reply', '等待回复', '返信待ち')
      messages.scrollTop = messages.scrollHeight
      timers.push(setTimeout(() => {
        if (run !== activeRun || !page.isConnected) return
        statusLabel.textContent = chat.agent + ' · ' + tr('Syncing reply', '正在同步回复', '返信を同期中')
        timers.push(setTimeout(finish, 680))
      }, 860))
    }

    sync()
    input.addEventListener('keydown', event => {
      if (event.key === 'Enter' && !event.shiftKey && !event.isComposing) {
        event.preventDefault()
        submit()
      }
    })
    const models = sessionModelMenu(ui, chat.agent, state)
    page.append(box('pj-composer-wrap', statusRow, box('pj-composer', input, box('pj-line pj-controls', box('desk-spacer'), models, send))))
  }

  ui.cleanup = () => {
    clearTimers()
    closePopover()
    document.removeEventListener('pointerdown', onPointerDown)
  }
  ui.setHeader({ crumb: chat.project })
  main.append(page)
  requestAnimationFrame(() => {
    if (!page.isConnected) return
    if (match) messages.scrollTop = match.offsetTop - (messages.clientHeight - match.offsetHeight) / 2
    else messages.scrollTop = messages.scrollHeight
  })
}
