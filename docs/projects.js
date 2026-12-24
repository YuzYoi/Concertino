'use strict'

// All edits in the tour stay in this page's sample library.
function renderProject(ui, chat) {
  const { box, button, icon, tool, names, main, session } = ui
  const standalone = chat.project === ui.standalone
  const paired = c => session.pairs.get(c) || new Set()
  const page = box('pj-reader')
  page.dataset.agent = chat.agent
  const name = node('strong', chat.title, 'pj-title')
  const messages = box('pj-messages')
  const header = box('pj-header', box('pj-line pj-caption', symbol(chat.agent), chat.client, box('desk-spacer'),
    node('span', ui.timestamp(chat, true))), name)
  const linkLabel = tr('Link sessions', '关联会话', 'セッションを関連付ける')
  const location = node('span', standalone ? ui.standalone : '/Projects/' + chat.project, 'pj-path')
  location.title = location.textContent

  function link(left, right, adding) {
    const peers = paired(left)
    if (adding) peers.add(right)
    else peers.delete(right)
    session.pairs.set(left, peers)
    if (peers.size) ui.links.set(left, peers.values().next().value)
    else ui.links.delete(left)
  }
  function choosePeer() {
    // Use the Mac reader's order, including links that predate a move.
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
          link(chat, other, !current)
          link(other, chat, !current)
          showPeers()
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
    const search = ui.searchField({prompt: names.titles, history: false, change: draw, submit: () => rows.querySelector('button')?.focus()})
    draw()
    ui.dialog(linkLabel, box('pj-picker', search.element, rows), {width: 414, height: 346})
    search.input.focus({ preventScroll: true })
  }
  function chooseFolder() {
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
    ui.dialog(moveLabel, box('pj-picker', node('small', detail), rows), {width: 410, height: 406})
  }
  function changes() {
    const entries = {
      'Atlas': ['MapCache.swift', 'let tiles = try await download(region)', 'try verify(tiles)', 'try replaceMap(with: tiles)'],
      'Orbit': ['Departures.swift', 'let departures = try await timetable.load()', 'return departures.sorted(by: pinnedFirst)']
    }
    const [file, ...code] = entries[chat.project]
    const sample = node('small', tr('Example change', '示例改动', '変更例') + ' · ' + file)
    const body = node('pre', code.map(line => '+ ' + line).join('\n'), 'pj-diff')
    ui.dialog('Git · ' + chat.project, box('pj-picker', sample, body), {width: 500, height: 230})
  }
  const moveLabel = tr('Move to project', '移到项目', 'プロジェクトに移動')
  const tools = box('pj-line pj-tools', tool('move-chat', moveLabel, chooseFolder))
  if (['Atlas', 'Orbit'].includes(chat.project)) tools.append(tool('branch', tr('Git changes', 'Git 改动', 'Git の変更'), changes))
  const clientLabel = tr('Open in ', '在原客户端打开 · ', '元のアプリで開く · ') + chat.client
  tools.append(tool('open-window', clientLabel, () => ui.announce(tr('The Mac app opens this session in ', 'Mac 应用会在原客户端打开这条会话 · ', 'Mac 版でこの会話を開きます · ') + chat.client)),
    tool('copy-icon', tr('Copy session link', '复制会话链接', 'セッションリンクをコピー'), () => ui.copy(ui.chatURL(chat))))
  const pairing = tool('link', linkLabel, choosePeer)
  if (!chat.child && !chat.archived && !chat.cli) tools.append(pairing)
  const peers = box('pj-line pj-peers')
  function showPeers() {
    peers.replaceChildren()
    pairing.classList.toggle('linked', paired(chat).size > 0)
    for (const other of paired(chat)) {
      peers.append(button('pj-peer', () => ui.openChat(other), icon('link'), symbol(other.agent), node('span', other.title)))
    }
    peers.hidden = !peers.childElementCount
  }
  showPeers()
  header.append(box('pj-line pj-location', icon(standalone ? 'bubbles' : 'folder'), location, box('desk-spacer'), tools), peers)
  let match
  function message(role, value, turn) {
    const question = role === 'question'
    const line = box('pj-message ' + (question ? 'pj-question' : 'pj-reply'))
    if (!question) line.append(node('small', chat.agent, 'pj-caption'))
    const body = box('pj-text')
    if (turn === ui.hit?.turn && role === ui.hit.role) {
      match = body
      body.append(highlight(value, ui.hit.term || ''))
      body.classList.add('pj-match')
    } else body.textContent = value
    const copy = tool('copy-icon', tr('Copy message', '复制消息', 'メッセージをコピー'), () => ui.copy(value), 'pj-copy')
    line.append(body, copy)
    messages.append(line)
  }
  for (const [index, turn] of chat.turns.entries()) {
    for (const role of ['question','reply']) if (turn[role]) message(role, turn[role], index)
  }
  page.append(header, messages)
  if (!chat.archived && !chat.child && !chat.cli) {
    const suggestion = chat.task || chat.question
    const state = session.drafts.get(chat) || { model: '', text: '', sent: [] }
    session.drafts.set(chat, state)
    for (const text of state.sent) message('question', text, -1)
    const input = node('textarea')
    input.rows = 1
    input.maxLength = 800
    input.placeholder = tr('Reply in the original ', '在原会话中回复 · ', '元の会話に返信 · ') + chat.agent
    input.setAttribute('aria-label', input.placeholder)
    input.value = state.text
    const submit = () => {
      if (!input.value.trim()) return
      state.sent.push(input.value.trim())
      message('question', input.value.trim(), -1)
      input.value = ''
      sync()
      messages.scrollTop = messages.scrollHeight
      ui.announce(tr('Demo only. Nothing was sent.', '仅演示，没有实际发送。', 'デモのため実際には送信されません。'))
    }
    const send = tool('flight', tr('Try replying', '体验回复', '返信を試す'), submit, 'pj-send')
    const hint = button('pj-hint', () => {
      if (!input.value) {
        input.value = suggestion
        sync()
      }
      input.focus({ preventScroll: true })
    }, tr('Try a sample reply', '填入示例回复', '返信例を入力'))
    const sync = () => {
      state.text = input.value
      send.disabled = !input.value.trim()
      hint.hidden = !!input.value
    }
    input.oninput = sync
    sync()
    input.addEventListener('keydown', event => {
      if (event.key === 'Enter' && !event.shiftKey && !event.isComposing) {
        event.preventDefault()
        submit()
      }
    })
    const models = ensembleModelMenu(ui, chat.agent, state)
    page.append(box('pj-composer', input, box('pj-line pj-controls', hint, box('desk-spacer'), models, send)))
  }
  ui.setHeader({crumb: chat.project})
  main.append(page)
  requestAnimationFrame(() => {
    if (!page.isConnected) return
    if (match) messages.scrollTop = match.offsetTop - (messages.clientHeight - match.offsetHeight) / 2
    else messages.scrollTop = messages.scrollHeight
  })
}
