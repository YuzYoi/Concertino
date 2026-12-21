'use strict'

// The browser demo uses the same split threshold and stable reading width as
// LibraryColumns. A session chosen within the list does not create a history entry.
function renderProject(ui, initialChat) {
  const { box, button, icon, main, page, session } = ui
  const standalone = page === ui.standalone
  const projectPath = '/Projects/' + page
  const agents = ['Codex', 'Antigravity'].filter(agent => ui.visible(agent, 'source'))
  const library = ui.inProject(page).slice().sort((a, b) =>
    a.days - b.days || b.time.localeCompare(a.time))
  const clients = agents.filter(name => standalone || library.some(chat => chat.agent === name))
  const desktop = main.closest('#desktop')
  const memoryLabel = tr('Project memory', '项目记忆', 'プロジェクトメモ')
  const saveLabel = tr('Save to project memory', '保存到项目记忆', 'プロジェクトメモに保存')
  const copyLabel = tr('Copy session link', '复制会话链接', 'セッションリンクをコピー')
  const searchLabel = tr('Search chat history', '聚焦搜索', 'チャット履歴を検索')
  const cancel = tr('Cancel', '取消', 'キャンセル')
  const done = tr('Done', '完成', '完了')
  const empty = tr('No matching sessions', '没有匹配的会话', '一致するセッションはありません')
  const category = standalone ? ui.standalone : tr('Projects', '项目', 'プロジェクト')
  const sessionLabel = tr('Sessions', '会话', 'セッション')
  const filterLabel = tr('Filter', '筛选', '絞り込み')
  const archived = tr('Archived', '已归档', 'アーカイブ済み')
  const settings = () => ({ agent: '', status: 'active', child: false, cli: false })
  const byTitle = (chat, query) => [chat.title, chat.id].some(s => s.toLowerCase().includes(query.trim().toLowerCase()))
  const linkable = chat => !standalone && !chat.archived && !chat.child && !chat.cli
  const sourceURL = ui.chatURL
  const enabled = chat => ui.visible(chat.agent, 'source')
  const focus = el => el?.focus({ preventScroll: true })
  const title = (el, label) => {
    el.title = label
    el.setAttribute('aria-label', label)
    return el
  }

  // The app uses SF Symbols. These small outlines fill the gaps in the shared sprite.
  const paths = {
    bookmark: 'M6 21V4a1 1 0 0 1 1-1h10a1 1 0 0 1 1 1v17l-6-5Z',
    filter: 'M3 6h18M6 12h12M9 18h6',
    contents: 'M18 10a7.5 7.5 0 1 1-15 0 7.5 7.5 0 0 1 15 0ZM16 16l5 5M7.5 8.7h6m-6 3h4.5',
    external: 'M5 3.5h14A1.5 1.5 0 0 1 20.5 5v14a1.5 1.5 0 0 1-1.5 1.5H5A1.5 1.5 0 0 1 3.5 19V5A1.5 1.5 0 0 1 5 3.5ZM8.5 15.5l7-7m-5 0h5v5',
    exchange: 'M4 7h16M4 7l4-4M4 7l4 4M20 17H4m16 0-4-4m4 4-4 4',
    more: 'M4 12h.1m7.9 0h.1m7.9 0h.1',
    next: 'm9 5 7 7-7 7'
  }
  function glyph(name) {
    if (!paths[name]) return icon(name)
    const ns = 'http://www.w3.org/2000/svg'
    const svg = document.createElementNS(ns, 'svg')
    const path = document.createElementNS(ns, 'path')
    svg.setAttribute('aria-hidden', 'true')
    svg.setAttribute('viewBox', '0 0 24 24')
    path.setAttribute('d', paths[name])
    path.setAttribute('stroke-width', name === 'more' ? 4 : 1.85)
    svg.append(path)
    return svg
  }
  const tool = (name, label, action) => title(button('pj-tool', action, glyph(name)), label)
  const pill = (label, action) => button('pj-pill', action, label)
  const primary = (label, action) => button('pj-pill pj-primary', action, label)
  const span = (text, cls = '') => node('span', text, cls)
  const mark = agent => {
    const image = symbol(agent)
    image.className = 'pj-agent'
    return image
  }

  session.routes ??= new Map()
  if (!session.routes.has(page)) {
    session.routes.set(page, { query: '', filter: settings(), positions: new Map(), listY: 0 })
  }
  const state = session.routes.get(page)
  const root = box('pj-workspace')
  const list = box('pj-list')
  const reader = box('pj-reader')
  const rows = box('pj-rows')
  const details = box('pj-text')
  const resuming = !ui.hit && initialChat && initialChat === state.selected && library.includes(initialChat)
  const history = resuming ? state.trail.filter(chat => library.includes(chat)) : []
  state.trail = history
  let narrowDetail = false
  let picking = false
  let viewed
  let menu
  let binding
  let target
  let layout
  if (initialChat && library.includes(initialChat)) {
    state.selected = initialChat
    narrowDetail = true
    // A linked detail can live outside the caller's filter. Restoring that
    // detail must not discard the caller's query or selected row.
    if (!history.length) {
      if (!resuming) state.preferred = initialChat
      if (!byTitle(initialChat, state.query)) state.query = ''
      if (!matches(initialChat)) {
        state.filter = { ...settings(), status: initialChat.archived ? 'all' : 'active',
          cli: !!initialChat.cli, child: !!initialChat.child }
      }
    }
    if (ui.hit) target = { ...ui.hit, chat: initialChat }
  }

  function removeMenu(returnFocus = false) {
    if (!menu) return
    binding.abort()
    const owner = menu.owner
    owner?.setAttribute('aria-expanded', 'false')
    menu.remove()
    menu = null
    if (returnFocus) focus(owner)
  }

  function popover(owner, label, content, event) {
    const same = menu?.owner === owner
    removeMenu()
    if (same && !event) return
    const panel = box('pj-menu', ...content)
    panel.owner = owner
    menu = panel
    panel.setAttribute('role', 'group')
    panel.setAttribute('aria-label', label)
    owner.setAttribute('aria-expanded', 'true')
    root.append(panel)
    const frame = root.getBoundingClientRect()
    const pos = owner.getBoundingClientRect()
    const scale = frame.width / root.clientWidth || 1
    const left = ((event?.clientX ?? pos.left) - frame.left) / scale
    const top = ((event?.clientY ?? pos.bottom) - frame.top) / scale + 4
    panel.style.left = Math.max(5, Math.min(left, root.clientWidth - panel.offsetWidth - 5)) + 'px'
    panel.style.top = Math.max(5, Math.min(top, root.clientHeight - panel.offsetHeight - 5)) + 'px'
    binding = new AbortController()
    const options = { capture: true, signal: binding.signal }
    document.addEventListener('pointerdown', e => {
      if (!owner.contains(e.target) && !panel.contains(e.target)) removeMenu()
    }, options)
    document.addEventListener('focusin', e => {
      if (!owner.contains(e.target) && !panel.contains(e.target)) removeMenu()
    }, options)
    document.addEventListener('keydown', e => {
      if (e.key === 'Escape') {
        e.preventDefault()
        e.stopPropagation()
        removeMenu(true)
      } else if (['ArrowUp', 'ArrowDown'].includes(e.key)) {
        e.preventDefault()
        const buttons = [...panel.querySelectorAll('button')]
        const step = e.key === 'ArrowDown' ? 1 : -1
        focus(buttons[(buttons.indexOf(document.activeElement) + step + buttons.length) % buttons.length])
      }
    }, options)
    focus(panel.querySelector('button'))
  }

  function field(prompt, value, change, submit, label = prompt) {
    const input = node('input')
    input.type = 'search'
    input.autocomplete = 'off'
    input.spellcheck = false
    input.setAttribute('aria-label', label)
    input.placeholder = prompt
    input.value = value
    const clear = tool('cross', tr('Clear search', '清除搜索', '検索をクリア'), () => {
      input.value = ''
      update()
      focus(input)
    })
    clear.hidden = !value
    function update() {
      clear.hidden = !input.value
      change(input.value)
    }
    input.addEventListener('input', update)
    input.addEventListener('keydown', event => {
      if (event.isComposing) return
      if (event.key === 'Enter') {
        event.preventDefault()
        submit()
      } else if (event.key === 'Escape' && input.value) {
        event.preventDefault()
        event.stopPropagation()
        clear.click()
      }
    })
    return { element: box('pj-search', glyph('magnifier'), input, clear), input, clear }
  }

  function matches(chat) {
    const f = state.filter
    return (!f.agent || chat.agent === f.agent) && (!chat.child || f.child) && (!chat.cli || f.cli) &&
      (f.status === 'all' || (f.status === 'archived') === !!chat.archived)
  }
  if (!clients.includes(state.filter.agent)) state.filter.agent = ''
  if (!clients.includes('Antigravity')) state.filter.cli = false

  function filters() {
    const f = state.filter
    function option(label, key, value) {
      const toggle = typeof f[key] === 'boolean'
      const checked = toggle ? f[key] : f[key] === value
      const item = button('pj-choice', () => {
        removeMenu(true)
        f[key] = toggle ? !checked : value
        resetList()
      }, span('', 'pj-tick'), label)
      item.setAttribute('aria-pressed', checked)
      if (checked) item.firstChild.append(glyph('check'))
      return item
    }
    const group = label => span(label, 'pj-menu-title')
    const divider = () => box('pj-menu-rule')
    const options = [
      group(tr('Agent', '智能体', 'エージェント')),
      option(tr('All agents', '全部智能体', 'すべてのエージェント'), 'agent', ''),
      ...clients.map(agent => option(agent, 'agent', agent)),
      divider(), group(tr('Status', '状态', '状態')),
      option(tr('Active', '未归档', 'アクティブ'), 'status', 'active'),
      option(archived, 'status', 'archived'),
      option(tr('All sessions', '全部会话', 'すべてのセッション'), 'status', 'all'),
      divider(), option(tr('Include subagents', '显示子智能体', 'サブエージェントを含める'), 'child')
    ]
    if (clients.includes('Antigravity')) options.push(option(tr('Include Antigravity CLI', '显示 Antigravity CLI', 'Antigravity CLI を含める'), 'cli'))
    if (filterButton.classList.contains('pj-active')) {
      options.push(divider(), button('pj-choice', () => {
        removeMenu(true)
        state.filter = settings()
        resetList()
      }, tr('Reset filters', '恢复默认筛选', 'フィルタをリセット')))
    }
    popover(filterButton, filterLabel, options)
  }

  function connection(control) {
    const connected = ui.connected.has(page)
    const detail = connected
      ? tr('Concertino tools are allowed in this project.', '此项目已授权 Concertino 工具。', 'このプロジェクトでは Concertino のツールが許可されています。')
      : tr('Preview how Codex and Antigravity share this project.', '预览 Codex 和 Antigravity 如何在此项目中协作。', 'このプロジェクトでの Codex と Antigravity の連携をプレビューします。')
    const action = connected ? tr('Disconnect', '断开连接', '接続を解除') : tr('Connect', '连接', '接続')
    popover(control, action, [
      span(detail, 'pj-popover-text'),
      span(tr('Demo only. No client settings change.', '仅在演示中生效，不会改动客户端设置。', 'デモ内の操作です。実際の設定は変わりません。'), 'pj-popover-text pj-dim'),
      button('pj-choice', () => {
        removeMenu()
        if (connected) {
          ui.connected.delete(page)
          ui.auto.delete(page)
        }
        else ui.connected.add(page)
        ui.navigate(page)
      }, action)
    ])
  }

  const count = span('', 'pj-path')
  const heading = box('pj-heading', glyph(standalone ? 'bubbles' : 'folder'), title(node('h3', page), page))
  function memoryButton() {
    return button('pj-memory-open', () => openMemory(), glyph('bookmark'), memoryLabel)
  }
  if (!standalone) heading.append(memoryButton())
  const badges = box('pj-badges', ...clients.map(agent => box('pj-badge', mark(agent), agent)))
  const presence = box('pj-presence', badges)
  if (!standalone && agents.length === 2) {
    const online = ui.connected.has(page)
    const control = button('pj-pill pj-connection', () => connection(control))
    if (online) control.append(span('', 'pj-green'), tr('Connected', '已连接', '接続済み'))
    else control.append(tr('Connect', '连接', '接続'))
    control.setAttribute('aria-expanded', 'false')
    presence.append(control)
  }
  const searchText = () => ui.showPopup('search', state.query.trim(), page)
  const query = field(tr('Search this list', '搜索当前列表', 'このリストを検索'), state.query, value => {
    state.query = value
    resetList()
  }, searchText, standalone
    ? tr('Search standalone sessions by title or ID', '按标题或 ID 搜索独立会话', '独立セッションをタイトルまたは ID で検索')
    : tr('Search this project by session title or ID', '按标题或 ID 搜索此项目的会话', 'タイトルまたは ID でこのプロジェクトのセッションを検索'))
  const searchTool = tool('contents', tr('Search chat text, filenames or paths', '搜索聊天正文、文件名或路径', 'チャットの本文、ファイル名、パスを検索'), searchText)
  const filterButton = tool('filter', filterLabel, filters)
  filterButton.classList.add('pj-filter')
  filterButton.setAttribute('aria-expanded', 'false')
  list.append(box('pj-name', heading, count), presence, box('pj-search-tools', query.element, searchTool, filterButton), rows)
  reader.append(details)
  root.append(list, reader)
  main.append(root)

  function desktopLabel(chat) {
    return chat.agent === 'Codex' ? tr('Open in Codex', '在 Codex 中打开', 'Codex で開く')
      : tr('Open project in Antigravity', '在 Antigravity 中打开项目', 'Antigravity でプロジェクトを開く')
  }

  function desktopInfo(chat) {
    const copy = pill(copyLabel, () => ui.copy(sourceURL(chat), copy))
    const body = box('pj-panel', span(chat.title, 'pj-heading-text'),
      span(tr('In Concertino this opens the original conversation or project in the desktop app. The demo stays in your browser.',
        '在 Concertino 中，此操作会打开客户端里的原会话或项目。本演示只在网页内运行。',
        'Concertino ではデスクトップアプリの元の会話またはプロジェクトを開きます。このデモはブラウザ内で完結します。')),
      span(sourceURL(chat), 'pj-link-text'), box('pj-actions', copy, primary(done, ui.closePopup)))
    ui.dialog(desktopLabel(chat), body, { width: 430, height: 276 })
  }

  function row(chat, selected, action, linked = false) {
    const subtitle = [chat.client, chat.child && tr('Subagent', '子智能体', 'サブエージェント'), chat.archived && archived].filter(Boolean).join(' · ')
    const stamp = title(span(ui.timestamp(chat, layout !== 'split'), 'pj-timestamp'), ui.timestamp(chat, true))
    const info = box('pj-row-sub', span(subtitle, 'pj-ellipsis'))
    const item = button('pj-row', action, mark(chat.agent), box('pj-row-label', span(chat.title, 'pj-ellipsis'), info))
    item.title = chat.title
    if (layout === 'split') info.append(stamp)
    else item.append(stamp, glyph('next'))
    if (selected) item.setAttribute('aria-current', 'true')
    if (linked) return item
    const menuForRow = event => {
      event.preventDefault()
      const copy = button('pj-choice', () => { removeMenu(true); ui.copy(sourceURL(chat), item) }, copyLabel)
      const options = [copy]
      if (!chat.cli) options.push(button('pj-choice', () => { removeMenu(true); desktopInfo(chat) }, desktopLabel(chat)))
      popover(item, chat.title, options, event)
    }
    item.addEventListener('contextmenu', menuForRow)
    item.addEventListener('keydown', e => {
      if (e.key !== 'ArrowUp' && e.key !== 'ArrowDown') return
      e.preventDefault()
      const next = e.key === 'ArrowDown' ? item.nextElementSibling : item.previousElementSibling
      if (!next) return
      if (layout === 'split') next.click()
      focus(next)
      reveal(rows, next)
    })
    return item
  }

  function emptyList(terms) {
    const message = box('pj-empty')
    if (!library.length) message.append(tr('No sessions yet', '暂无会话', 'セッションはまだありません'))
    else if (terms.length) {
      message.append(tr('Sessions hidden by filters', '会话已被当前筛选条件隐藏', 'フィルタでセッションが非表示になっています'),
        pill(tr('Show all sessions', '显示全部会话', 'すべてのセッションを表示'), () => {
          state.filter = { ...settings(), status: 'all', child: true, cli: clients.includes('Antigravity') }
          resetList()
        }))
    } else {
      message.append(empty, pill(searchLabel, searchText), pill(query.clear.title, () => query.clear.click()))
    }
    return message
  }

  function reveal(view, item, center = false) {
    const start = item.offsetTop
    const end = start + item.offsetHeight
    if (center) view.scrollTop = start - (view.clientHeight - item.offsetHeight) / 2
    else if (start < view.scrollTop) view.scrollTop = start
    else if (end > view.scrollTop + view.clientHeight) view.scrollTop = end - view.clientHeight
  }

  function resetList() {
    state.listY = 0
    rows.scrollTop = 0
    target = null
    drawList()
  }

  function drawList() {
    const terms = library.filter(chat => byTitle(chat, state.query))
    const visible = terms.filter(matches)
    const total = visible.length
    count.textContent = standalone ? tr(total + (total === 1 ? ' session' : ' sessions'), total + ' 个会话', total + '件のセッション') : projectPath
    const active = Object.keys(settings()).some(key => state.filter[key] !== settings()[key])
    filterButton.classList.toggle('pj-active', active)
    filterButton.title = filterLabel + ' · ' + total + ' / ' + library.length
    rows.replaceChildren()
    if (!total) {
      state.selected = null
      viewed = null
      const placeholder = emptyList(terms)
      if (layout === 'split') details.replaceChildren(placeholder)
      else rows.append(placeholder)
      return
    }
    const selected = visible.includes(state.preferred) ? state.preferred : visible[0]
    state.selected = layout === 'split' ? selected : null
    let current
    for (const chat of visible) {
      const item = row(chat, selected === chat && layout === 'split', () => {
        state.preferred = state.selected = chat
        target = null
        if (layout !== 'split') {
          narrowDetail = true
          changeLayout()
        } else {
          rows.querySelector('[aria-current]')?.removeAttribute('aria-current')
          item.setAttribute('aria-current', 'true')
          if (chat !== viewed) read(chat)
        }
      })
      if (chat === selected) current = item
      rows.append(item)
    }
    rows.scrollTop = state.listY
    if (layout === 'split') {
      if (!state.listY || target || (initialChat && !resuming)) reveal(rows, current)
      if (viewed !== selected || target) read(selected)
    }
  }
  rows.addEventListener('scroll', () => { if (!list.hidden) state.listY = rows.scrollTop })

  // The picker can keep more than one link. Keep the most recent counterpart
  // in the shared map as the initial destination for a handoff.
  if (!session.pairs) {
    session.pairs = new Map()
    for (const [a, b] of ui.links) {
      pairSet(a).add(b)
      pairSet(b).add(a)
    }
  }
  function pairSet(chat) {
    if (!session.pairs.has(chat)) session.pairs.set(chat, new Set())
    return session.pairs.get(chat)
  }
  function toggleLink(chat, other) {
    const detach = pairSet(chat).has(other)
    for (const [a, b] of [[chat, other], [other, chat]]) {
      const links = pairSet(a)
      if (detach) links.delete(b)
      else links.add(b)
      if (links.size) ui.links.set(a, [...links].at(-1))
      else ui.links.delete(a)
    }
    if (detach) ui.auto.delete(page)
    ui.drawSidebar()
    read(chat)
  }

  function linkPicker(chat, candidates) {
    const options = box('pj-link-options')
    const search = field(tr('Search the other agent’s sessions', '搜索另一个智能体的会话', '別のエージェントのセッションを検索'),
      '', showChoices, ui.closePopup)
    function showChoices(text) {
      options.replaceChildren()
      for (const other of candidates.filter(item => byTitle(item, text))) {
        const circle = span('', 'pj-check-circle')
        const choice = button('pj-candidate', () => {
          toggleLink(chat, other)
          check()
        }, mark(other.agent), span(other.title), circle)
        choice.dataset.agent = other.agent
        function check() {
          const linked = pairSet(chat).has(other)
          circle.replaceChildren()
          if (linked) circle.append(glyph('check'))
          choice.setAttribute('aria-pressed', linked)
        }
        check()
        options.append(choice)
      }
      if (!options.childElementCount) options.append(box('pj-empty', glyph('link'), empty))
    }
    showChoices('')
    const body = box('pj-panel pj-pair-picker', search.element, options, box('pj-actions', primary(done, ui.closePopup)))
    ui.dialog(tr('Link sessions in this project', '关联此项目中的会话', 'このプロジェクト内のセッションを関連付ける'),
      body, { width: 460, height: 356 })
    focus(search.input)
  }

  function openLinked(other) {
    narrowDetail = true
    const previous = history.indexOf(other)
    if (previous >= 0) history.splice(previous)
    else history.push(viewed)
    changeLayout(other)
  }
  function linkedCard(chat) {
    const label = box('pj-section-label', glyph('link'), tr('Linked sessions', '关联会话', '関連セッション'))
    const handoff = pill(tr('Plan a handoff', '安排接力', '引き継ぎの準備'), () => ui.showPopup('handoff', chat))
    const actions = box('pj-buttons', handoff)
    const candidates = library.filter(other => other.agent !== chat.agent && linkable(other))
    if (candidates.length) {
      actions.append(pill(tr('Link', '关联', 'リンク'), () => linkPicker(chat, candidates)))
    }
    const card = box('pj-link-card', box('pj-section', label, actions))
    const linked = [...pairSet(chat)].filter(enabled)
    if (!linked.length) {
      const hint = candidates.length
        ? tr('Share the title and link with the other agent.', '向另一位 Agent 分享会话标题和链接。', '相手のエージェントとタイトルとリンクを共有します。')
        : tr('No active sessions to link in this project.', '项目中没有可关联的活跃会话。', 'このプロジェクトに連携できるセッションがありません。')
      card.append(span(hint, 'pj-caption'))
    }
    linked.forEach((other, index) => {
      if (index) card.append(box('pj-rule'))
      const item = row(other, false, () => openLinked(other), true)
      const unlink = tr('Unlink session', '解除会话关联', 'セッションの関連付けを解除')
      const detach = () => toggleLink(chat, other)
      item.addEventListener('contextmenu', event => {
        event.preventDefault()
        popover(item, other.title, [button('pj-choice', () => { removeMenu(); detach() }, unlink)], event)
      })
      const line = box('pj-linked-row', item, tool('cross', unlink, detach))
      const connected = ui.connected.has(page)
      const status = connected
        ? box('pj-continuation', glyph('exchange'), tr('Two-way handoff configured', '已配置双向续聊', '双方向の連携を設定済み'))
        : button('pj-continuation', () => connection(status), glyph('exchange'),
          tr('Connect this project', '连接此项目', 'このプロジェクトに接続'), glyph('next'))
      card.append(line, status)
    })
    return card
  }

  function message(chat, turn, role, match) {
    const text = chat.turns[turn][role]
    const body = box('pj-message-body')
    if (match) {
      body.classList.add('pj-match')
      body.append(highlight(text, (match.term || '').toLowerCase()))
    } else body.textContent = text
    const question = role === 'question'
    const el = box('pj-message ' + (question ? 'pj-question' : 'pj-reply'))
    el.dataset.turn = turn
    if (!question) el.append(span(chat.agent, 'pj-caption'))
    el.append(body)
    const save = () => {
      if (picking) setPicking(false)
      openMemory({ chat, turn, role, text })
    }
    if (picking) {
      el.tabIndex = 0
      el.setAttribute('role', 'button')
      el.addEventListener('click', save)
      el.addEventListener('keydown', event => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault()
          save()
        }
      })
    } else {
      const copy = tr('Copy message', '复制消息', 'メッセージをコピー')
      const more = tool('more', tr('Message actions', '消息操作', 'メッセージの操作'), () => showMenu())
      function showMenu(event) {
        const items = []
        if (!standalone) items.push(button('pj-choice', () => { removeMenu(true); save() }, saveLabel))
        items.push(button('pj-choice', () => { removeMenu(true); ui.copy(text, more) }, copy))
        popover(more, more.title, items, event)
      }
      el.addEventListener('contextmenu', event => {
        // Preserve the browser's own copy action for a selected phrase.
        const selection = window.getSelection()
        if (!selection?.isCollapsed && el.contains(selection?.anchorNode)) return
        event.preventDefault()
        showMenu(event)
      })
      more.classList.add('pj-message-menu')
      el.append(more)
    }
    return el
  }

  function setPicking(value) {
    picking = value
    read(viewed)
    focus(value ? details.querySelector('.pj-message') : details.querySelector('.pj-conversation button:last-child'))
  }

  function remember() {
    if (!reader.hidden && viewed) state.positions.set(viewed, reader.scrollTop)
  }
  reader.addEventListener('scroll', remember)
  root.addEventListener('keydown', event => {
    if (event.key === 'Escape' && picking) {
      event.preventDefault()
      event.stopPropagation()
      setPicking(false)
    }
  })
  function read(chat) {
    if (!chat) return
    remember()
    if (viewed !== chat) {
      picking = false
      if (target?.chat !== chat) target = null
    }
    state.selected = viewed = chat
    const status = [chat.client, chat.child && tr('Subagent', '子智能体', 'サブエージェント'), chat.archived && archived]
    const metadata = box('pj-meta', mark(chat.agent), span(status.filter(Boolean).join(' · ')), span(ui.timestamp(chat, true), 'pj-timestamp'))
    const buttons = box('pj-folder-line')
    if (!standalone) {
      const path = button('pj-dir', () => ui.navigate(page), glyph('folder'), span(projectPath, 'pj-ellipsis'))
      buttons.append(title(path, projectPath))
    }
    const actions = box('pj-buttons')
    if (!chat.cli && (!standalone || chat.agent === 'Codex')) {
      actions.append(tool('external', desktopLabel(chat), () => desktopInfo(chat)))
    }
    const copy = button('pj-pill pj-copy', () => ui.copy(sourceURL(chat), copy), glyph('link'), copyLabel)
    actions.append(copy)
    buttons.append(actions)
    details.classList.toggle('pj-picking', picking)
    details.replaceChildren(metadata, node('h3', chat.title, 'pj-title'), buttons)
    if (linkable(chat) && agents.length > 1) details.append(linkedCard(chat))
    else if (chat.archived || chat.child || chat.cli) {
      details.append(span(tr('No linked continuation for this session.', '这条会话暂不支持跨端续聊。', 'このセッションはエージェント間で引き継げません。'), 'pj-dim'))
    }
    const label = picking ? tr('Select a message', '选择要保存的消息', '保存するメッセージを選択') : tr('Conversation', '对话内容', '会話')
    const header = box('pj-section pj-conversation', span(label, 'pj-section-label'))
    if (picking) header.append(pill(cancel, () => setPicking(false)))
    else if (!standalone) {
      const buttons = box('pj-buttons')
      if (layout !== 'split') buttons.append(memoryButton())
      buttons.append(pill(saveLabel, () => setPicking(true)))
      header.append(buttons)
    }
    details.append(box('pj-rule'), header)
    let source
    chat.turns.forEach((pair, turn) => {
      for (const role of ['question', 'reply']) {
        const match = target?.role === role && (target.turn != null ? target.turn === turn : pair[role] === chat[role])
        const el = message(chat, turn, role, match && target)
        if (match) source = el
        details.append(el)
      }
    })
    if (source && !target.revealed) {
      reveal(reader, source, true)
      target.revealed = true
    } else reader.scrollTop = state.positions.get(chat) || 0
  }

  function openMemory(seed) {
    const kinds = {
      decision: tr('Decision', '决定', '決定事項'),
      resolved: tr('Resolved', '已解决', '解決済み'),
      next: tr('To do', '待办', '未完了')
    }
    const records = session.records ??= []
    const body = box('pj-panel pj-memory')
    const caption = span(page, 'pj-dim')
    let showHistory = false
    const remove = tr('Delete', '删除', '削除')
    const source = tr('Source', '原文', '元の会話')
    const here = item => item.chat.project === page && enabled(item.chat)
    const review = chat => ({
      chat, text: chat.reply, role: 'reply', kind: 'resolved',
      turn: Math.max(0, chat.turns.findIndex(pair => pair.reply === chat.reply))
    })
    for (const chat of ui.notes) {
      if (chat.project === page && !records.some(item => item.chat === chat)) {
        records.push({ ...review(chat), ...ui.memory.get(chat) })
      }
    }

    function sync() {
      for (const chat of library) {
        const latest = records.find(item => item.chat === chat && !item.superseded)
        if (latest) {
          ui.notes.add(chat)
          ui.memory.set(chat, latest)
        } else {
          ui.notes.delete(chat)
          ui.memory.delete(chat)
        }
      }
    }
    function check(label, active, change) {
      const field = node('input')
      field.type = 'checkbox'
      field.checked = active
      field.addEventListener('change', () => change(field.checked))
      const control = node('label', '', 'pj-checkbox')
      control.append(field, label)
      return control
    }
    function openSource(item) {
      const { chat, role, turn } = item
      const term = chat.turns[turn]?.[role] || ''
      ui.closePopup()
      ui.openChat(chat, { term, role, turn })
    }
    function noteRow(item) {
      const label = item.superseded ? tr('Superseded', '已被取代', '更新前の決定') : kinds[item.kind]
      const more = tool('more', tr('Note actions', '记忆操作', 'メモの操作'), () => {
        controls.hidden = !controls.hidden
        more.setAttribute('aria-expanded', !controls.hidden)
      })
      more.setAttribute('aria-expanded', 'false')
      const line = box('pj-note-heading', span(label, 'pj-note-type'), span(ui.timestamp(item.updated || item.chat, true), 'pj-caption'))
      for (const agent of item.recipients || []) {
        if (agents.includes(agent)) line.append(title(mark(agent), agent))
      }
      line.append(button('pj-source', () => openSource(item), source), more)
      const controls = box('pj-actions')
      controls.hidden = true
      if (!item.superseded) controls.append(pill(tr('Edit', '编辑', '編集'), () => edit(item)))
      controls.append(button('pj-pill pj-danger', () => {
        controls.replaceChildren(span(tr('Delete this note?', '删除这条记录？', 'このメモを削除しますか？')),
          pill(cancel, notebook), button('pj-pill pj-danger', () => {
            records.splice(records.indexOf(item), 1)
            sync()
            notebook()
          }, remove))
      }, remove))
      return box('pj-note' + (item.superseded ? ' pj-superseded' : ''), line, controls, span(item.text, 'pj-note-text'))
    }
    function notebook() {
      const heading = box('pj-section', span(tr('Saved in this demo', '已保存在演示中', 'デモに保存済み'), 'pj-section-label'))
      const project = records.filter(here)
      if (project.some(item => item.superseded)) {
        heading.append(check(tr('Show superseded', '显示已取代的决定', '過去の決定を表示'), showHistory, value => {
          showHistory = value
          notebook()
        }))
      }
      const current = project.filter(item => showHistory || !item.superseded)
      const entries = box('pj-notes', ...current.map(noteRow))
      if (!current.length) entries.append(span(tr('Decisions, fixes and next steps saved from conversations will appear here.',
        '从对话保存的决定、解决办法和下一步计划会显示在这里。',
        '会話から保存した決定事項、解決策、次の作業がここに表示されます。'), 'pj-dim'))
      const suggestions = library.filter(chat => linkable(chat) && !ui.notes.has(chat)).slice(0, 3)
      if (suggestions.length) {
        entries.append(span(tr('Suggested from assistant summaries', '来自助手摘要的建议', 'アシスタントの要約からの候補'), 'pj-section-label'))
        for (const chat of suggestions) {
          entries.append(box('pj-suggestion', span(chat.reply), pill(tr('Review', '查看', '確認'), () => edit(review(chat)))))
        }
      }
      body.replaceChildren(caption, heading, box('pj-rule'), entries)
    }
    function edit(item) {
      const finish = seed ? ui.closePopup : notebook
      const choices = box('pj-types')
      const field = node('textarea', '', 'pj-note-editor')
      field.setAttribute('aria-label', tr('Note', '记录', 'メモ'))
      field.value = [...item.text].slice(0, 800).join('')
      const count = span('', 'pj-caption')
      let kind = item.kind || 'decision'
      const replaces = node('select', '', 'pj-replaces')
      replaces.setAttribute('aria-label', tr('Replaces', '取代', '置き換え'))
      const decisions = records.filter(note => here(note) && !note.superseded && note !== item && note.kind === 'decision')
      replaces.append(node('option', tr('Keep other decisions', '保留其他决定', 'ほかの決定を残す')))
      for (const other of decisions) replaces.append(node('option', other.text.slice(0, 70)))
      function choose(key) {
        kind = key
        replaces.hidden = kind !== 'decision' || !decisions.length
        for (const item of choices.children) item.setAttribute('aria-pressed', item.dataset.kind === key)
      }
      for (const [key, label] of Object.entries(kinds)) {
        const option = button('pj-type', () => choose(key), label)
        option.dataset.kind = key
        choices.append(option)
      }
      choose(kind)
      const selected = new Set((item.recipients || []).filter(agent => agents.includes(agent)))
      const recipients = box('pj-recipients', span(tr('Offer in drafts for', '可用于接力草稿', '下書きへの使用を許可'), 'pj-dim'))
      for (const agent of agents) recipients.append(check(agent, selected.has(agent), yes => {
        if (yes) selected.add(agent)
        else selected.delete(agent)
      }))
      const save = primary(tr('Save', '保存', '保存'), () => {
        if (save.disabled) return
        const replaced = kind === 'decision' && decisions[replaces.selectedIndex - 1]
        const index = records.indexOf(item)
        if (index !== -1) records.splice(index, 1)
        const updated = { days: 0, time: '11:40' }
        Object.assign(item, { kind, text: field.value.trim(), recipients: [...selected], updated })
        // A removed successor does not make an old decision current again.
        if (replaced) Object.assign(replaced, { superseded: true, recipients: [] })
        records.unshift(item)
        sync()
        finish()
      })
      function validate() {
        const length = [...field.value].length
        count.textContent = length + ' / 800'
        count.classList.toggle('pj-danger', length > 800)
        save.disabled = !field.value.trim() || length > 800
      }
      validate()
      field.addEventListener('input', validate)
      const hint = span(tr('Nothing is sent automatically.', '不会自动发送。', '自動送信は行いません。'), 'pj-caption')
      body.replaceChildren(caption, choices, field, box('pj-counter', replaces, count), recipients, box('pj-actions', hint, pill(cancel, finish), save))
      focus(field)
    }
    ui.dialog(memoryLabel, body, { width: 552, height: 460 })
    if (seed) edit(seed)
    else notebook()
  }

  // Keep the chat width anchored to the expanded rail, including throughout a
  // rail animation. Below the native breakpoint, rows lead to a separate page.
  function back() {
    if (history.length) changeLayout(history.pop())
    else {
      narrowDetail = false
      changeLayout()
    }
  }
  function changeLayout(chat) {
    const rail = parseFloat(getComputedStyle(desktop).getPropertyValue('--full-rail')) || 220
    const width = desktop.clientWidth - rail - 1
    const wide = width >= 680
    // The first row is an implicit selection. Keep reading it on a resize;
    // only opening a new page in an already narrow window starts at the list.
    if (!wide && layout === 'split') narrowDetail = !!viewed
    const next = history.length ? 'detail' : wide ? 'split' : narrowDetail ? 'detail' : 'list'
    const previous = layout
    root.style.setProperty('--pj-reading', desktop.clientWidth < 760 ? '100%' : width + 'px')
    if (wide) root.style.setProperty('--pj-chat', width - Math.min(340, Math.max(290, Math.round(width * .27))) - 1 + 'px')
    if (next === layout && !chat) return
    removeMenu()
    remember()
    if (previous && !list.hidden) state.listY = rows.scrollTop
    layout = next
    root.dataset.layout = layout
    reader.hidden = layout === 'list'
    list.hidden = layout === 'detail'
    if (previous !== layout) viewed = null
    if (layout === 'detail') {
      ui.setHeader({ back, crumb: sessionLabel })
      read(chat || state.selected)
    } else {
      if (previous === 'detail') ui.setHeader({ crumb: category })
      drawList()
    }
  }
  changeLayout()
  const sizing = new ResizeObserver(() => changeLayout())
  sizing.observe(desktop)
  const removed = new MutationObserver(() => {
    if (!main.contains(root)) {
      removeMenu()
      sizing.disconnect()
      removed.disconnect()
    }
  })
  removed.observe(main, { childList: true })
}
