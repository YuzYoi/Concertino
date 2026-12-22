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

  const preview = $('#demo')
  const desktop = $('#desktop')
  const main = $('#desk-view')
  const rail = $('#desk-rail')
  const bar = $('#desk-bar')
  const shade = $('#desk-shade')
  const overlay = $('#desk-overlay')
  const status = $('#desk-status')
  const names = {
    overview: tr('Overview', '总览', '概要'), insights: tr('Insights', '洞察', 'インサイト'),
    network: tr('Network', '网络', 'ネットワーク'), usage: tr('Usage', '用量', '使用量'),
    projects: tr('Projects', '项目', 'プロジェクト'), chats: standalone, Codex: 'Codex', Antigravity: 'Antigravity',
    search: tr('Search chat history', '聚焦搜索', 'チャット履歴を検索'),
    titles: tr('Search titles', '搜索标题', 'タイトルを検索'), close: tr('Close', '关闭', '閉じる'),
    back: tr('Back', '返回', '戻る'), refresh: tr('Refresh', '刷新', '更新'),
    handoffs: tr('Handoffs', '跨 Agent 协作', 'エージェント連携'),
    links: tr('Linked sessions', '已关联的会话', '関連付けたセッション'),
    tokens: tr('Token activity', 'Token 活动', 'トークンの推移')
  }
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

  function normal(chat) { return !chat.archived && !chat.child && !chat.cli }
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)')
  const arrivals = new WeakMap()
  function enter(element, x = 0, y = 4) {
    if (!element?.animate || reducedMotion.matches) return
    arrivals.get(element)?.cancel()
    arrivals.set(element, element.animate({
      opacity: [.62, 1], translate: [x + 'px ' + y + 'px', '0 0']
    }, { duration: 165, easing: 'cubic-bezier(.2,.72,.3,1)' }))
  }
  const ui = {
    box, button, icon, named, tool, toggle, timestamp, copy, announce, chatURL, main, standalone, projects, names, enter,
    navigate, openChat, setHeader, drawSidebar, searchField, showPopup, dialog, closePopup, redraw,
    inProject: name => chats.filter(chat => chat.project === name),
    chats: () => chats.filter(normal),
    page: 'overview', hit: null, scale: 1,
    connected: new Set(['Atlas', 'Orbit']), auto: new Set(),
    notes: new Set(), memory: new Map(), links: new Map(),
    session: { pairs: new Map(), records: [] }, insights: {}, network: {}, stats: {}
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
    enter(panel)
    return panel
  }
  function showPopup(kind, item, project) {
    closeMenu()
    drawer(false)
    if (kind === 'search') showMessageSearch(ui, item, project)
    else if (kind === 'handoff') showHandoff(ui, item)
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

  // Window chrome is decorative. Only the workspace navigation is interactive.
  const lights = box('desk-lights', ...['red', 'yellow', 'green'].map(color =>
    node('span', '', 'desk-light desk-' + color)))
  lights.setAttribute('aria-hidden', 'true')
  const headLeft = box('desk-left')
  const title = node('span', '', 'desk-title')
  const headRight = box('desk-right')
  const fold = tool('sidebar', '', () => {
    desktop.classList.add('rail-motion')
    if (small) drawer(shade.hidden)
    else {
      folded = !folded
      layout()
    }
  }, 'desk-fold')
  const detail = icon('sidebar-detail')
  detail.classList.add('desk-detail')
  fold.append(detail)
  fold.setAttribute('aria-controls', rail.id)
  bar.append(lights, headLeft, title, headRight)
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
  // Scale the Mac layout with its frame. Phone layouts use unscaled controls.
  function fitPreview(width) {
    // The height can change on its own when the preview reaches its width limit.
    closeMenu(true)
    if (!width || width === lastWidth) return
    lastWidth = width
    const compact = width < 760
    ui.scale = compact ? 1 : Math.max(7 / 8, width / 963)
    desktop.style.zoom = ui.scale
    if (compact !== small) {
      desktop.classList.remove('rail-motion')
      small = compact
      layout()
    }
  }
  const resize = new ResizeObserver(([entry]) => fitPreview(entry.contentRect.width))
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
    const changing = page !== ui.page && main.childElementCount > 0
    closePopup()
    closeMenu()
    drawer(false)
    ui.page = page
    ui.hit = hit
    header = {}
    setHeader({ crumb: section(page), refresh: redraw })
    selectSidebar()
    main.setAttribute('aria-label', names[page] || page)
    main.replaceChildren()
    if (page === 'insights') renderInsights(ui, tab)
    else if (page === 'network') renderNetwork(ui, tab)
    else if (agents.includes(page)) renderUsage(ui, quotas.find(q => q.agent === page))
    else if (page === 'overview') renderOverview(ui)
    else renderProject(ui, chat)
    main.scrollTop = y
    if (changing) enter(main.firstElementChild)
  }
  function redraw() {
    const current = ui.page
    const narrow = main.querySelector('.pj-workspace[data-layout="detail"]')
    const chat = narrow && ui.session.routes?.get(current)?.selected
    load(current, chat, undefined, null, main.scrollTop)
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
  function closeMenu(returnFocus = false) {
    if (!menu) return
    menu.remove()
    menuOwner.setAttribute('aria-expanded', 'false')
    menu = null
    if (returnFocus) menuOwner.focus({ preventScroll: true })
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
    const right = folded && !small && rail.contains(owner)
    const x = ((right ? rect.right : rect.left) - frame.left) / ui.scale + (right ? 5 : 0)
    const y = ((right ? rect.top : rect.bottom) - frame.top) / ui.scale + (right ? 0 : 5)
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
  // Both title filters use the same leading menu. The route supplies the
  // search action, so the list can keep its own query and project scope.
  function searchField({ prompt, label = prompt, value = '', change, submit, history = true }) {
    const input = node('input')
    input.type = 'search'
    input.autocomplete = 'off'
    input.spellcheck = false
    input.placeholder = prompt
    input.setAttribute('aria-label', label)
    input.value = value
    let leading = icon('magnifier')
    if (history) {
      const scope = named(button('desk-scope', () => {
        popover(scope, [button('desk-menu-item', () => {
          closeMenu()
          scope.focus({ preventScroll: true })
          submit()
        }, names.search + '…')])
      }, leading, icon('down')), names.search)
      scope.setAttribute('aria-expanded', 'false')
      leading = scope
    }
    const clear = tool('cross', tr('Clear search', '清除搜索', '検索をクリア'), () => {
      input.value = ''
      filter()
      input.focus({ preventScroll: true })
    }, 'desk-clear')
    clear.hidden = !value
    function filter() {
      clear.hidden = !input.value
      change(input.value)
    }
    input.addEventListener('input', filter)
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
    return { element: box('desk-search', leading, input, clear), input, clear }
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
  // Keep sidebar focus and scroll position between routes. Search, folding
  // and connection changes still rebuild the rows when their contents change.
  let listedQuery = ''
  function selectSidebar() {
    if (listedQuery !== searchQuery) return drawSidebar()
    const item = Array.from(rail.querySelectorAll('[data-page]')).find(row => row.dataset.page === ui.page)
    if (!item) return drawSidebar()
    const previous = rail.querySelector('[aria-current="page"]')
    if (previous === item) return
    previous?.removeAttribute('aria-current')
    item.setAttribute('aria-current', 'page')
  }
  function drawList(list) {
    listedQuery = searchQuery
    const compact = folded && !small
    const term = searchQuery.trim().toLowerCase()
    list.replaceChildren()
    const group = label => list.append(node('div', label, 'desk-group'))
    const entry = (page, glyph) => {
      const label = names[page] || page
      const item = named(button('desk-row', () => go(page), glyph), label)
      item.dataset.page = page
      if (!compact) item.append(node('span', label))
      if (ui.page === page) item.setAttribute('aria-current', 'page')
      list.append(item)
    }
    if (term && !compact) {
      list.append(button('desk-row desk-wide-search', () => showPopup('search', searchQuery.trim()),
        icon('lens'), node('span', names.search), arrow, icon('return')))
      const matches = text => text.toLowerCase().includes(term)
      const folders = projects.filter(p => matches('/Projects/' + p))
      if (folders.length) group(names.projects)
      for (const folder of folders) entry(folder, projectIcon(folder))
      const results = ui.chats().filter(c => matches(c.title) || matches(c.id))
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
    entry('insights', icon('history'))
    entry('network', icon('globe'))
    if (!compact) group(names.usage)
    for (const agent of agents) entry(agent, symbol(agent))
    if (compact) {
      list.append(box('desk-mini-rule'), named(button('desk-row desk-mini-find',
        () => showPopup('search', searchQuery), icon('magnifier')), names.search))
      const pick = named(button('desk-row', () => popover(pick, projects.map(name => {
        const mark = name === ui.page ? icon('check') : node('i')
        return button('desk-menu-item', () => go(name), projectIcon(name), name, box('desk-spacer'), mark)
      })), icon('folder')), names.projects)
      pick.setAttribute('aria-expanded', 'false')
      if (projects.includes(ui.page) && !ui.connected.has(ui.page)) pick.setAttribute('aria-current', 'page')
      list.append(pick)
    } else group(names.projects)
    for (const name of projects) {
      if (!compact || ui.connected.has(name)) entry(name, projectIcon(name, compact))
    }
    entry(standalone, icon('bubbles'))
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
    if (!compact) head.append(searchField({
      prompt: names.titles, value: searchQuery,
      change(value) { searchQuery = value; drawList(list) },
      submit: () => showPopup('search', searchQuery.trim())
    }).element)
    drawList(list)
    const foot = box('desk-foot')
    foot.setAttribute('aria-hidden', 'true')
    if (compact) foot.append(icon('power'), icon('gear'))
    else foot.append(icon('gear'), node('span', tr('Settings', '设置', '設定')), box('desk-spacer'), icon('power'))
    rail.replaceChildren(head, list, foot)
    list.scrollTop = position
  }
  desktop.addEventListener('keydown', e => {
    if (e.isComposing || e.defaultPrevented || !overlay.hidden) return
    if (e.key === 'Escape') {
      if (menu) {
        closeMenu(true)
      } else if (!shade.hidden) {
        drawer(false)
        fold.focus({ preventScroll: true })
      }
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
      const chat = chats.find(c => c.id === id.slice(8))
      if (chat) {
        openChat(chat)
        desktop.scrollIntoView({ block: 'center', behavior: 'instant' })
      }
    }
  }
  desktop.hidden = false
  small = preview.clientWidth < 760
  fitPreview(preview.clientWidth)
  layout()
  resize.observe(preview)
  go('overview')
  openHash()
  window.addEventListener('hashchange', openHash)
})()
