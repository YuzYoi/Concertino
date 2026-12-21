'use strict'

// This is one window. Its routes, search results and sheets refer to the same
// session objects. Moving between views does not recreate the project library.
;(() => {
  const standalone = chats.at(-1).project
  const projects = ['Atlas', 'Orbit', 'Field Notes', 'Prism', 'Studio', 'Lighthouse']
  const agents = quotas.map(q => q.agent)
  installProjectSamples(chats, standalone)
  installMoreSamples(chats)
  assignSessionUsage(chats)

  const desktop = $('#desktop')
  const main = $('#desk-view')
  const rail = $('#desk-rail')
  const bar = $('#desk-bar')
  const shade = $('#desk-shade')
  const overlay = $('#desk-overlay')
  const rest = $('#desk-rest')
  const status = $('#desk-status')
  const names = {
    overview: tr('Overview', '总览', '概要'), insights: tr('Insights', '洞察', 'インサイト'),
    network: tr('Network', '网络', 'ネットワーク'), usage: tr('Usage', '用量', '使用量'),
    projects: tr('Projects', '项目', 'プロジェクト'), chats: standalone, Codex: 'Codex', Antigravity: 'Antigravity',
    settings: tr('Settings', '设置', '設定'), search: tr('Search chat history', '聚焦搜索', 'チャット履歴を検索'),
    titles: tr('Search titles', '搜索标题', 'タイトルを検索'), close: tr('Close', '关闭', '閉じる'),
    back: tr('Back', '返回', '戻る'), refresh: tr('Refresh', '刷新', '更新'),
    quit: tr('Quit Concertino', '退出 Concertino', 'Concertino を終了'),
    update: tr('Check for Updates', '检查更新', 'アップデートを確認'),
    handoffs: tr('Handoffs', '跨 Agent 协作', 'エージェント連携'),
    links: tr('Linked sessions', '已关联的会话', '関連付けたセッション'),
    tokens: tr('Token activity', 'Token 活动', 'トークンの推移')
  }
  const icons = { overview: 'grid', insights: 'history', network: 'globe', projects: 'folder',
    chats: 'bubbles', tokens: 'gauge', handoffs: 'switch', links: 'link' }

  function box(cls, ...children) {
    const el = node('div', '', cls)
    el.append(...children)
    return el
  }
  function button(cls, action, ...children) {
    const el = node('button', '', cls)
    el.type = 'button'
    el.append(...children)
    el.addEventListener('click', action)
    return el
  }
  function icon(name) {
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    const use = document.createElementNS(svg.namespaceURI, 'use')
    use.setAttribute('href', '#' + name)
    svg.setAttribute('aria-hidden', 'true')
    svg.append(use)
    return svg
  }
  function named(el, name) {
    el.title = name
    el.setAttribute('aria-label', name)
    return el
  }
  function tool(key, name, action, extra = '') {
    return named(button('desk-tool ' + extra, action, icon(key)), name)
  }
  function toggle(label, value, onChange) {
    const el = button('desk-toggle', () => {
      const checked = el.getAttribute('aria-checked') !== 'true'
      el.setAttribute('aria-checked', String(checked))
      onChange(checked)
    }, node('i'))
    el.setAttribute('role', 'switch')
    el.setAttribute('aria-label', label)
    el.setAttribute('aria-checked', String(Boolean(value)))
    return el
  }
  function timestamp(chat, long = false) {
    const date = new Date(activitySnapshot.end + 'T' + chat.time + ':00')
    date.setDate(date.getDate() - chat.days)
    return date.toLocaleString(tr('en-US', 'zh-CN', 'ja-JP'), {
      ...(long || chat.days ? { month: 'short', day: 'numeric' } : {}),
      ...(long || !chat.days ? { hour: 'numeric', minute: '2-digit' } : {})
    })
  }
  function chatURL(chat) {
    const url = new URL(location.href)
    url.search = '?lang=' + locale
    url.hash = 'session-' + chat.id
    return url.href
  }
  let feedback
  function announce(text) {
    clearTimeout(feedback)
    status.textContent = text
    feedback = setTimeout(() => { status.textContent = '' }, 1800)
  }
  async function copy(text) {
    try {
      await navigator.clipboard.writeText(text)
      announce(tr('Copied', '已复制', 'コピーしました'))
    } catch {
      const field = node('textarea', '', 'desk-copy')
      field.value = text
      field.readOnly = true
      field.setAttribute('aria-label', tr('Selected text', '选中的文本', '選択したテキスト'))
      dialog(tr('Copy text', '复制文本', 'テキストをコピー'), field, {width: 460, height: 240})
      field.select()
    }
  }

  const media = matchMedia('(prefers-color-scheme: dark)')
  function appearance() {
    const dark = ui.prefs.theme === 'dark' || (ui.prefs.theme === 'system' && media.matches)
    desktop.dataset.theme = dark ? 'dark' : 'light'
    ;['--combined', '--codex', '--antigravity'].forEach((key, i) => desktop.style.setProperty(key, ui.colors[i]))
    const rgb = ui.colors[0].slice(1).match(/../g).map(value => parseInt(value, 16) / 255)
    const [r, g, b] = rgb.map(n => n <= .04045 ? n / 12.92 : Math.pow((n + .055) / 1.055, 2.4))
    const y = r * .2126 + g * .7152 + b * .0722
    const lift = dark && y < .3 ? (.3 - y) / (1 - y) : 0
    desktop.style.setProperty('--badge-fill', lift ? 'color-mix(in srgb-linear, white ' + lift * 100 + '%, var(--combined))' : 'var(--combined)')
    desktop.style.setProperty('--badge-ink', lift || y > .25 ? 'black' : 'white')
  }
  media.addEventListener('change', appearance)
  function visible(key, place) {
    const reveal = (k, p) => ui.prefs[p]?.[k] !== false
    if (place === 'source' || place === 'time') return reveal(key, place)
    if (place === 'layout') return ['sidebar', 'overview', 'menu'].some(p => reveal(key, p))
    const providers = agents.filter(agent => reveal(agent, 'source'))
    if (agents.includes(key) && !providers.includes(key)) return false
    if (['projects', 'chats', 'tokens'].includes(key) && !providers.length) return false
    if (['links', 'handoffs'].includes(key) && providers.length < 2) return false
    if (key === 'insights') {
      const recording = reveal('time', 'source') && Object.values(ui.prefs.time).some(Boolean)
      if (!recording && (place === 'overview' || !providers.length)) return false
    }
    return reveal(key, place)
  }
  function enabled(chat) { return visible(chat.agent, 'source') }
  function normal(chat) { return enabled(chat) && !chat.archived && !chat.child && !chat.cli }
  const ui = {
    box, button, icon, named, tool, toggle, timestamp, copy, announce, chatURL, main, standalone, projects, names, icons,
    visible, appearance, navigate, openChat, setHeader, drawSidebar, showPopup, dialog, closePopup, redraw,
    inProject: name => chats.filter(chat => chat.project === name && enabled(chat)),
    chats: () => chats.filter(normal),
    page: 'overview', hit: null,
    connected: new Set(['Atlas', 'Orbit']), auto: new Set(),
    notes: new Set(), memory: new Map(), links: new Map(),
    session: { pairs: new Map(), records: [] }, insights: {}, network: {}, stats: {},
    colors: ['#6266ce', '#3566f0', '#11b89e'],
    prefs: {
      theme: 'system', updates: true, updateAvailable: false, source: { Codex: true, Antigravity: true, time: true },
      time: { ChatGPT: true, Antigravity: true, Gemini: true }, sidebar: {}, overview: {}, menu: {}
    }
  }
  for (const [a, b] of [[chats[0],chats[1]], [chats[3],chats[8]]]) {
    ui.links.set(a, b).set(b, a)
    ui.session.pairs.set(a, new Set([b])).set(b, new Set([a]))
  }
  // Give each project a starting note with a real source in the demo library.
  for (const i of [0, 2, 3, 5, 6, 7]) {
    const chat = chats[i]
    const turn = chat.turns.findIndex(pair => pair.reply === chat.reply)
    const item = { chat, text: chat.reply, kind: 'decision', role: 'reply', turn: Math.max(turn, 0), recipients: agents }
    ui.notes.add(chat)
    ui.memory.set(chat, item)
    ui.session.records.push(item)
  }

  let onDismiss, previousFocus
  function closePopup() {
    if (overlay.hidden) return
    const callback = onDismiss
    onDismiss = null
    overlay.hidden = true
    overlay.replaceChildren()
    bar.inert = $('#desk-body').inert = false
    if (previousFocus?.isConnected) previousFocus.focus({ preventScroll: true })
    previousFocus = null
    callback?.()
  }
  function dialog(title, content, { width = 476, height = 520, onClose } = {}) {
    closeMenu()
    drawer(false)
    if (overlay.hidden) previousFocus = document.activeElement
    onDismiss = onClose
    const heading = node('h3', title)
    heading.id = 'desk-dialog-title'
    const close = tool('cross', names.close, closePopup)
    const body = box('dialog-content', content)
    const panel = box('desk-dialog', box('dialog-heading', heading, close), body)
    panel.style.width = width + 'px'
    panel.style.height = height + 'px'
    panel.setAttribute('role', 'dialog')
    panel.setAttribute('aria-modal', 'true')
    panel.setAttribute('aria-labelledby', heading.id)
    panel.tabIndex = -1
    bar.inert = $('#desk-body').inert = true
    overlay.replaceChildren(panel)
    overlay.hidden = false
    panel.focus({ preventScroll: true })
    return panel
  }
  function showPopup(kind, item, project) {
    closeMenu()
    drawer(false)
    if (kind === 'search') showMessageSearch(ui, item, project)
    else if (kind === 'settings') showPreferences(ui, item)
    else if (kind === 'handoff') showHandoff(ui, item)
    else if (kind === 'update') showRelease(ui)
    else if (kind === 'quit') showQuit(ui, hideWindow)
  }
  overlay.addEventListener('click', e => { if (e.target === overlay) closePopup() })
  overlay.addEventListener('keydown', e => {
    if (e.defaultPrevented || e.isComposing) return
    if (e.key === 'Escape') {
      e.preventDefault()
      closePopup()
    } else if (e.key === 'Tab') {
      const targets = [...overlay.querySelectorAll('button, input, textarea, select, a[href], [tabindex="0"]')]
        .filter(el => !el.disabled && el.tabIndex >= 0 && el.getClientRects().length)
      if (!targets.length) return
      const first = targets[0], last = targets.at(-1)
      if (!targets.includes(e.target) || e.target === (e.shiftKey ? first : last)) {
        e.preventDefault()
        ;(e.shiftKey ? last : first).focus()
      }
    }
  })

  // Match the Mac's three traffic lights without controlling a browser window.
  function hideWindow() {
    closePopup()
    closeMenu()
    drawer(false)
    zoom(false)
    const logo = node('img')
    logo.src = 'assets/concertino.png'
    logo.alt = ''
    const reopen = button('desk-reopen', () => {
      rest.hidden = true
      bar.inert = $('#desk-body').inert = false
      rest.replaceChildren()
      rail.querySelector('[aria-current]')?.focus({ preventScroll: true })
    }, logo, tr('Open Concertino', '打开 Concertino', 'Concertino を開く'))
    bar.inert = $('#desk-body').inert = true
    rest.replaceChildren(reopen)
    rest.hidden = false
    reopen.focus({ preventScroll: true })
  }
  function zoom(value) {
    desktop.classList.toggle('is-zoomed', value)
    document.body.classList.toggle('desk-zoomed', value)
    for (const sibling of all('.masthead, .intro, .features, .faq, .coda, footer, .skip')) sibling.inert = value
    controls()
  }
  const lights = box('desk-lights')
  const headLeft = box('desk-left')
  const title = node('span', '', 'desk-title')
  const headRight = box('desk-right')
  const fold = tool('sidebar', '', () => {
    if (small) drawer(shade.hidden)
    else {
      folded = !folded
      layout()
    }
  }, 'desk-fold')
  fold.setAttribute('aria-controls', rail.id)
  bar.append(lights, headLeft, title, headRight)
  function controls() {
    const full = desktop.classList.contains('is-zoomed')
    const light = (cls, name, fn, key) => named(button('desk-light ' + cls, fn, key), name)
    lights.replaceChildren(
      light('desk-red', names.close, hideWindow, '×'),
      light('desk-yellow', tr('Minimize', '最小化', 'しまう'), hideWindow, '−'),
      light('desk-green', full ? tr('Restore', '还原', '元に戻す') : tr('Zoom', '缩放', '拡大'),
        () => { zoom(!full); lights.lastElementChild.focus({ preventScroll: true }) }, full ? '−' : '+'))
  }
  let folded = false, small = false
  let header = {}
  const stack = []
  function drawer(open) {
    const shown = small && open
    shade.hidden = !shown
    desktop.classList.toggle('has-drawer', shown)
    rail.inert = small && !shown
    main.inert = shown
    fold.setAttribute('aria-expanded', String(small ? shown : !folded))
  }
  function layout() {
    closeMenu()
    desktop.classList.toggle('is-folded', folded && !small)
    desktop.classList.toggle('is-small', small)
    drawer(false)
    named(fold, tr('Toggle sidebar', '切换侧边栏', 'サイドバーを切り替える'))
    drawSidebar()
  }
  shade.onclick = () => drawer(false)
  let lastWidth = 0
  const resize = new ResizeObserver(([entry]) => {
    const width = entry.contentRect.width
    if (!width || width === lastWidth) return
    lastWidth = width
    if ((width < 760) !== small) {
      small = width < 760
      layout()
    }
  })
  const previous = () => {
    const entry = stack.pop()
    if (entry) load(entry.page, entry.chat, undefined, null, entry.y)
  }
  function setHeader(options) {
    // Return to the previous page when leaving a session's nested detail view.
    if (options.crumb && !('back' in options)) header.back = null
    if ('refresh' in options && !('accessory' in options)) header.accessory = null
    Object.assign(header, options)
    title.textContent = header.crumb
    const back = header.back || (stack.length && previous)
    headLeft.replaceChildren(fold)
    if (back) headLeft.append(tool('prev', names.back, back))
    headRight.replaceChildren()
    if (header.accessory) headRight.append(header.accessory)
    if (header.refresh) {
      const refresh = tool('refresh', names.refresh, () => {
        if (refresh.disabled) return
        refresh.disabled = true
        header.refresh()
        const el = headRight.querySelector('.desk-refresh')
        if (!el) return
        el.classList.add('spinning')
        setTimeout(() => { el.classList.remove('spinning'); el.disabled = false }, 500)
      }, 'desk-refresh')
      headRight.append(refresh)
    }
  }
  const section = page => projects.includes(page) ? names.projects : agents.includes(page) ? names.usage : names[page] || page
  function load(page, chat, tab, hit = null, y = 0) {
    closePopup()
    closeMenu()
    drawer(false)
    ui.page = page
    ui.hit = hit
    header = {}
    setHeader({ crumb: section(page), refresh: redraw })
    drawSidebar()
    main.setAttribute('aria-label', names[page] || page)
    main.replaceChildren()
    if (page === 'insights') renderInsights(ui, tab)
    else if (page === 'network') renderNetwork(ui, tab)
    else if (agents.includes(page)) renderUsage(ui, quotas.find(q => q.agent === page))
    else if (page === 'overview') renderOverview(ui)
    else renderProject(ui, chat)
    main.scrollTop = y
  }
  function reachable(page) {
    const key = projects.includes(page) ? 'projects' : page === standalone ? 'chats' : page
    if (key === 'overview') return true
    return visible(key, 'sidebar') || (key !== 'chats' && visible(key, 'overview'))
  }
  function redraw() {
    const current = ui.page
    const narrow = main.querySelector('.pj-workspace[data-layout="detail"]')
    const chat = narrow && ui.session.routes?.get(current)?.selected
    if (!reachable(current)) {
      stack.length = 0
      load('overview')
    } else {
      for (let i = stack.length - 1; i >= 0; i--) if (!reachable(stack[i].page)) stack.splice(i, 1)
      load(current, chat, undefined, null, main.scrollTop)
    }
  }
  function navigate(page, chat, tab, hit) {
    if (page !== ui.page) {
      const selected = ui.session.routes?.get(ui.page)?.selected
      stack.push({ page: ui.page, chat: selected, y: main.scrollTop })
      if (stack.length > 30) stack.shift()
    }
    load(page, chat, tab, hit)
  }
  function go(page) {
    stack.length = 0
    searchQuery = ''
    load(page)
  }
  function openChat(chat, hit = null) {
    searchQuery = ''
    navigate(chat.project, chat, undefined, hit)
  }

  let menu = null, menuOwner
  function closeMenu() {
    if (!menu) return
    menu.remove()
    menuOwner.setAttribute('aria-expanded', 'false')
    menu = null
  }
  function popover(owner, entries) {
    const repeat = menu && menuOwner === owner
    closeMenu()
    if (repeat) return
    menu = box('desk-popover', ...entries)
    menuOwner = owner
    owner.setAttribute('aria-expanded', 'true')
    menu.setAttribute('role', 'group')
    desktop.append(menu)
    const frame = desktop.getBoundingClientRect()
    const rect = owner.getBoundingClientRect()
    const right = folded && !small
    const x = (right ? rect.right + 5 : rect.left) - frame.left
    const y = (right ? rect.top : rect.bottom + 5) - frame.top
    menu.style.left = Math.max(6, Math.min(x, desktop.clientWidth - menu.offsetWidth - 8)) + 'px'
    menu.style.top = Math.max(6, Math.min(y, desktop.clientHeight - menu.offsetHeight - 8)) + 'px'
    menu.addEventListener('keydown', e => {
      const buttons = [...e.currentTarget.children]
      const direction = e.key === 'ArrowUp' ? -1 : e.key === 'ArrowDown' ? 1 : 0
      if (direction) {
        e.preventDefault()
        buttons[(buttons.indexOf(e.target) + direction + buttons.length) % buttons.length].focus()
      }
    })
    entries[0].focus({ preventScroll: true })
  }
  document.addEventListener('pointerdown', e => {
    if (menu && !menu.contains(e.target) && !menuOwner.contains(e.target)) closeMenu()
  })
  document.addEventListener('focusin', e => {
    if (menu && !menu.contains(e.target) && !menuOwner.contains(e.target)) closeMenu()
  })
  const arrow = node('span', '', 'desk-spacer')
  let searchQuery = ''
  function searchBar(list) {
    const field = node('input')
    field.type = 'text'
    field.autocomplete = 'off'
    field.spellcheck = false
    field.placeholder = names.titles
    field.setAttribute('aria-label', names.titles)
    field.value = searchQuery
    const scope = named(button('desk-scope', () => {
      popover(scope, [button('desk-menu-item', () => showPopup('search', field.value), names.search)])
    }, icon('magnifier'), icon('down')), names.search)
    scope.setAttribute('aria-expanded', 'false')
    const clear = tool('cross', tr('Clear', '清除', '消去'), () => {
      field.value = ''
      filter()
      field.focus({ preventScroll: true })
    }, 'desk-clear')
    clear.hidden = !searchQuery
    function filter() {
      searchQuery = field.value
      clear.hidden = !field.value
      drawList(list)
    }
    field.addEventListener('input', filter)
    field.addEventListener('keydown', event => {
      if (event.isComposing) return
      if (event.key === 'Enter') showPopup('search', field.value.trim())
      if (event.key === 'Escape' && field.value) {
        event.preventDefault()
        clear.click()
      }
    })
    return box('desk-search', scope, field, clear)
  }

  function projectIcon(project, monogram = false) {
    const tile = box('desk-project-icon', monogram ? project.slice(0, 1) : icon('folder'))
    if (monogram) tile.classList.add('monogram')
    if (ui.connected.has(project)) {
      const dot = node('i')
      dot.title = tr('Connected', '已连接', '接続済み')
      tile.append(dot)
    }
    return tile
  }
  function drawList(list) {
    const compact = folded && !small
    const term = searchQuery.trim().toLowerCase()
    list.replaceChildren()
    const group = label => list.append(node('div', label, 'desk-group'))
    const entry = (page, glyph) => {
      const label = names[page] || page
      const item = named(button('desk-row', () => go(page), glyph), label)
      if (!compact) item.append(node('span', label))
      if (ui.page === page) item.setAttribute('aria-current', 'page')
      list.append(item)
    }
    if (term && !compact) {
      list.append(button('desk-row desk-wide-search', () => showPopup('search', searchQuery.trim()),
        icon('lens'), node('span', names.search), arrow, icon('return')))
      const matches = text => text.toLowerCase().includes(term)
      const folders = visible('projects', 'sidebar') ? projects.filter(p => matches('/Projects/' + p)) : []
      if (folders.length) group(names.projects)
      for (const folder of folders) entry(folder, projectIcon(folder))
      const results = ui.chats().filter(c =>
        visible(c.project === standalone ? 'chats' : 'projects', 'sidebar') && (matches(c.title) || matches(c.id)))
        .sort((a, b) => a.days - b.days || b.time.localeCompare(a.time))
      if (results.length) group(tr('Sessions', '会话', 'セッション'))
      for (const chat of results) {
        const column = box('desk-small-result', node('span', chat.title), node('small', chat.project + ' · ' + chat.client))
        list.append(named(button('desk-row', () => openChat(chat), symbol(chat.agent), column), chat.title))
      }
      if (!folders.length && !results.length) list.append(node('div',
        tr('No matching titles', '没有匹配的标题', '一致するタイトルがありません'), 'desk-missing'))
      return
    }
    entry('overview', icon('grid'))
    for (const key of ['insights', 'network']) if (visible(key, 'sidebar')) entry(key, icon(icons[key]))
    const sources = agents.filter(agent => visible(agent, 'sidebar'))
    if (!compact && sources.length) group(names.usage)
    for (const agent of sources) entry(agent, symbol(agent))
    const showProjects = visible('projects', 'sidebar')
    const showChats = visible('chats', 'sidebar')
    if (!compact && (showProjects || showChats)) group(names.projects)
    if (compact && showProjects) {
      list.append(box('desk-mini-rule'))
      const pick = named(button('desk-row', () => popover(pick, projects.map(name => {
        const mark = name === ui.page ? icon('check') : node('i')
        return button('desk-menu-item', () => go(name), projectIcon(name), name, box('desk-spacer'), mark)
      })), icon('folder')), names.projects)
      pick.setAttribute('aria-expanded', 'false')
      list.append(pick)
    }
    if (showProjects) {
      for (const name of projects) {
        if (!compact || ui.connected.has(name) || ui.page === name) entry(name, projectIcon(name, compact))
      }
    }
    if (showChats) entry(standalone, icon('bubbles'))
  }
  function drawSidebar() {
    closeMenu()
    const compact = folded && !small
    const position = rail.querySelector('.desk-list')?.scrollTop || 0
    const logo = node('img')
    logo.src = 'assets/score.png'
    logo.alt = ''
    const brand = box('desk-brand', logo, node('span', 'Concertino'))
    const list = box('desk-list')
    const head = box('desk-head', brand)
    if (visible('projects', 'sidebar') || visible('chats', 'sidebar')) {
      if (compact) {
        const find = tool('magnifier', names.titles, () => {
          folded = false
          layout()
          rail.querySelector('input')?.focus({ preventScroll: true })
        }, 'desk-mini-find')
        head.append(find)
      } else head.append(searchBar(list))
    }
    drawList(list)
    const settings = tool('gear', names.settings, () => showPopup('settings'), 'desk-settings')
    const quit = tool('power', names.quit, () => showPopup('quit'))
    const update = ui.prefs.updates && ui.prefs.updateAvailable
      ? tool('tray', tr('Update available', '有可用更新', 'アップデートがあります'), () => showPopup('update'), 'desk-update')
      : null
    if (!compact) settings.append(node('span', names.settings))
    const foot = box('desk-foot')
    if (compact) {
      if (update) foot.append(update)
      foot.append(quit, box('desk-mini-rule'), settings)
    } else {
      foot.append(settings, box('desk-spacer'))
      if (update) foot.append(update)
      foot.append(quit)
    }
    rail.replaceChildren(head, list, foot)
    list.scrollTop = position
  }
  desktop.addEventListener('keydown', e => {
    if (e.isComposing || e.defaultPrevented || !overlay.hidden || !rest.hidden) return
    if (e.key === 'Escape') {
      if (menu) {
        closeMenu()
        menuOwner.focus({ preventScroll: true })
      } else if (!shade.hidden) {
        drawer(false)
        fold.focus({ preventScroll: true })
      } else if (desktop.classList.contains('is-zoomed')) zoom(false)
    }
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'f' && !e.altKey) {
      e.preventDefault()
      if (e.shiftKey) return showPopup('search', searchQuery)
      if (folded && !small) { folded = false; layout() }
      if (small) drawer(true)
      const input = rail.querySelector('input')
      if (input) {
        input.focus({ preventScroll: true })
        input.select()
      } else showPopup('search')
    }
  })
  function openHash() {
    const id = location.hash.slice(1)
    if (id === 'demo') go('Atlas')
    else if (id.startsWith('session-')) {
      const chat = chats.find(c => c.id === id.slice(8) && enabled(c))
      if (chat) {
        openChat(chat)
        desktop.scrollIntoView({ block: 'center', behavior: 'instant' })
      }
    }
  }
  controls()
  appearance()
  desktop.hidden = false
  small = desktop.clientWidth < 760
  layout()
  resize.observe(desktop)
  go('overview')
  openHash()
  window.addEventListener('hashchange', openHash)
})()
