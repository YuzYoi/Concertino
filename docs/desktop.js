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
  const sizeButton = $('#demo-size')
  const overlay = $('#desk-overlay')
  const status = $('#desk-status')
  const names = {
    overview: tr('Overview', '总览', '概要'), insights: tr('Insights', '洞察', 'インサイト'),
    network: tr('Network', '网络', 'ネットワーク'), usage: tr('Usage', '用量', '使用量'),
    projects: tr('Projects', '项目', 'プロジェクト'), chats: standalone, Codex: 'Codex', Antigravity: 'Antigravity',
    search: tr('Search chat history', '聚焦搜索', 'チャット履歴を検索'),
    titles: tr('Search titles', '搜索标题', 'タイトルを検索'), close: tr('Close', '关闭', '閉じる'),
    back: tr('Back', '返回', '戻る'), refresh: tr('Refresh', '刷新', '更新'),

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
    expanded: new Set(['Atlas']), selected: null, filter: '', runs: new Map(), links: new Map(),
    session: { pairs: new Map(), drafts: new Map() }, insights: {}, network: {}, stats: {},
    sessionDemo: null, ensembleDemo: null
  }
  for (const [a, b] of [[chats[0], chats[1]], [chats[3], chats[8]], [chats[4], chats[10]], [chats[11], chats[12]]]) {
    ui.links.set(a, b).set(b, a)
    ui.session.pairs.set(a, new Set([b])).set(b, new Set([a]))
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
    if (kind === 'search') showMessageSearch(ui, item, project)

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
    folded = !folded
    layout()
  }, 'desk-fold')
  const detail = icon('sidebar-detail')
  detail.classList.add('desk-detail')
  fold.append(detail)
  fold.setAttribute('aria-controls', rail.id)
  bar.append(lights, headLeft, title, headRight)
  let folded = false
  let header = {}
  const stack = []
  function layout() {
    closeMenu()
    desktop.classList.toggle('is-folded', folded)
    fold.setAttribute('aria-expanded', String(!folded))
    named(fold, tr('Toggle sidebar', '切换侧边栏', 'サイドバーを切り替える'))
    drawSidebar()
  }
  // Fit the same 970 × 880 minimum as DesignTokens.minimumWindowSize.
  // A narrow browser never changes the app into a single-column phone UI.
  let enlarged = false
  function fitPreview() {
    const width = preview.clientWidth
    if (!width) return
    if (enlarged && width >= 970) enlarged = false
    preview.classList.toggle('enlarged', enlarged)
    const height = preview.clientHeight
    const scale = enlarged ? 1 : Math.min(1, width / 970, height / 880)
    const newWidth = Math.max(970, width / scale)
    const newHeight = Math.max(880, height / scale)
    if (scale !== ui.scale || Math.abs(newWidth - desktop.offsetWidth) > .5) closeMenu(true)
    ui.scale = scale
    desktop.style.width = newWidth + 'px'
    desktop.style.height = newHeight + 'px'
    preview.style.setProperty('--window-scale', scale)
    sizeButton.hidden = width >= 970 || (!enlarged && scale >= .95)
    sizeButton.setAttribute('aria-pressed', String(enlarged))
    sizeButton.querySelector('span').textContent = enlarged
      ? tr('Fit window', '查看完整窗口', 'ウインドウ全体を表示')
      : tr('View at actual size', '按原始大小查看', '実際のサイズで表示')
  }
  sizeButton.addEventListener('click', () => {
    enlarged = !enlarged
    fitPreview()
    preview.scrollLeft = enlarged ? main.offsetLeft : 0
    preview.scrollTop = 0
    preview.scrollIntoView({ block: 'nearest' })
  })
  const resize = new ResizeObserver(fitPreview)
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
    const menuBtn = tool('note', tr('Menu bar preview', '菜单栏预览', 'メニューバー'), () => openMenuBar(menuBtn), 'desk-menubar-btn')
    menuBtn.setAttribute('aria-expanded', 'false')
    headRight.append(menuBtn)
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
  function openMenuBar(owner) {
    const fmtLeft = minutes => {
      const h = Math.floor(minutes / 60)
      if (h >= 24) {
        const d = Math.floor(h / 24), r = h % 24
        return r ? d + 'd ' + r + 'h' : d + 'd'
      }
      return h ? h + 'h ' + (minutes % 60) + 'm' : minutes + 'm'
    }
    const quotaRow = (model, period, pct, minutes, color, showModel = true) => {
      const fill = node('i')
      fill.style.width = Math.max(4, Math.min(100, pct)) + '%'
      fill.style.background = pct <= 10 ? '#e5484d' : color
      const row = box('mb-quota-row' + (showModel ? '' : ' no-model'))
      if (showModel) row.append(node('span', model, 'mb-quota-model'))
      row.append(node('span', period, 'mb-quota-period'), box('mb-track', fill),
        node('span', pct + '%', 'mb-quota-pct'), node('span', fmtLeft(minutes), 'mb-quota-reset'))
      return row
    }
    const codex = quotas[0]
    const anti = quotas[1]
    const codexSec = box('mb-section',
      button('mb-section-head', () => { closeMenu(); go('Codex') },
        symbol('Codex'), node('span', 'Codex'), node('span', 'Pro', 'mb-plan')),
      quotaRow('', '7d', codex.windows[0].percent, codex.windows[0].minutes, 'var(--codex)', false))
    const antiSec = box('mb-section',
      button('mb-section-head', () => { closeMenu(); go('Antigravity') },
        symbol('Antigravity'), node('span', 'Antigravity'), node('span', 'Ultra', 'mb-plan')),
      quotaRow('Gemini', '5h', anti.windows[0].percent, anti.windows[0].minutes, 'var(--antigravity)', true),
      quotaRow('', '7d', anti.windows[1].percent, anti.windows[1].minutes, 'var(--antigravity)', true),
      quotaRow('Claude', '5h', 84, 192, '#d97757', true),
      quotaRow('', '7d', 71, 3 * 1440 + 9 * 60, '#d97757', true))
    const netSummary = desktopNetworkSummary(ui)
    const netActive = Boolean(ui.network.system || ui.network.tun)
    const pillEl = node('span', netSummary.proxy, 'mb-net-pill' + (netActive ? ' is-on' : ''))
    const speedRow = box('mb-net-row', node('span', tr('Speed', '速度', '速度')),
      box('mb-speeds', node('span', '↓ 1.8 MB/s', 'mb-speed-down'), node('span', '↑ 248 KB/s', 'mb-speed-up')))
    const netSec = box('mb-section',
      button('mb-section-head', () => { closeMenu(); load('network', null, 0) },
        icon('globe'), node('span', names.network), box('desk-spacer'), pillEl),
      box('mb-net-row', node('span', tr('Profile', '配置', 'プロファイル')),
        box('mb-net-value', node('span', netSummary.profile || 'Subscription'))),
      box('mb-net-row', node('span', tr('Route', '节点', 'ノード')),
        box('mb-net-value', node('span', ui.network.profiles?.[ui.network.profile]?.mode === 2 ? tr('Direct', '直连', '直接') : 'Tokyo · 32 ms'))),
      speedRow)
    const foot = box('mb-footer',
      button('', () => { closeMenu(); go('overview') }, icon('grid'), node('span', tr('Open', '打开', '開く'))),
      button('', () => { closeMenu(); announce(tr('Refreshed', '已刷新', '更新しました')) }, icon('refresh'), node('span', tr('Refresh', '刷新', '更新'))),
      button('', () => { closeMenu(); announce(tr('Demo stays open in browser', '浏览器演示保持打开', 'ブラウザデモは継続します')) }, icon('power'), node('span', tr('Quit', '退出', '終了'))))
    popover(owner, [box('mb-panel', codexSec, box('mb-rule'), antiSec, box('mb-rule'), netSec, box('mb-rule'), foot)])
  }
  const section = page => projects.includes(page) ? names.projects : agents.includes(page) ? names.usage : names[page] || page
  function load(page, chat, tab, hit = null, y = 0) {
    const changing = (page !== ui.page || chat !== ui.selected) && main.childElementCount > 0
    if (ui.cleanup) {
      ui.cleanup()
      ui.cleanup = null
    }
    ui.sessionDemo = null
    ui.ensembleDemo = null
    if (changing) {
      clearTimeout(feedback)
      status.textContent = ''
    }
    if (chat) page = chat.project
    if (page === standalone && !chat) chat = ui.chats().find(c => c.project === standalone)
    ui.selected = chat || null
    if ((projects.includes(page) || page === standalone) && !folded) ui.expanded.add(page)
    closePopup()
    closeMenu()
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
    else if (chat) renderProject(ui, chat)
    else renderEnsemble(ui)
    main.scrollTop = y
    if (changing) enter(main.firstElementChild)
    syncScenarios()
  }
  function redraw() {
    const current = ui.page, chat = ui.selected
    load(current, chat, undefined, null, main.scrollTop)
  }
  function navigate(page, chat, tab, hit) {
    if (page !== ui.page || (chat || null) !== ui.selected) {
      stack.push({ page: ui.page, chat: ui.selected, y: main.scrollTop })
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
    const right = folded && rail.contains(owner)
    const x = ((right ? rect.right : rect.left) - frame.left) / ui.scale + (right ? 5 : 0)
    const y = ((right ? rect.top : rect.bottom) - frame.top) / ui.scale + (right ? 0 : 5)
    menu.style.left = Math.max(6, Math.min(x, desktop.clientWidth - menu.offsetWidth - 8)) + 'px'
    menu.style.top = Math.max(6, Math.min(y, desktop.clientHeight - menu.offsetHeight - 8)) + 'px'
    menu.addEventListener('keydown', e => {
      const buttons = [...e.currentTarget.querySelectorAll('button:enabled')]
      const direction = e.key === 'ArrowUp' ? -1 : e.key === 'ArrowDown' ? 1 : 0
      if (direction) {
        e.preventDefault()
        buttons[(buttons.indexOf(e.target) + direction + buttons.length) % buttons.length].focus()
      }
    })
    menu.querySelector('button, select')?.focus({ preventScroll: true })
    return menu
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

  function projectIcon(open) {
    return box('desk-project-icon', icon(open ? 'folder-open' : 'folder'))
  }
  const filterOptions = [['', tr('All', '全部', 'すべて')], ...agents.map(name => [name, name])]
  const filterName = tr('Filter by client', '按客户端筛选', 'クライアントで絞り込む')
  function sessionRow(chat, flat, list) {
    const linked = Boolean(ui.session.pairs.get(chat)?.size)
    const control = named(button('desk-row desk-chat', () => openChat(chat),
      symbol(chat.agent), node('span', chat.title)), chat.title)
    if (flat) control.classList.add('flat')
    if (ui.selected === chat) control.setAttribute('aria-current', 'page')
    const wrap = box('desk-chat-wrap', control)
    if (linked) {
      const badge = box('desk-chat-link', icon('link'))
      badge.title = names.links
      wrap.append(badge)
    }
    const more = tool('dots', tr('More options', '更多选项', 'その他のオプション'), () => {
      const entries = [
        button('desk-menu-item', () => { closeMenu(); copy(chatURL(chat)) },
          icon('copy-icon'), node('span', tr('Copy session link', '复制会话链接', 'セッションリンクをコピー'))),
        button('desk-menu-item', () => { closeMenu(); showPopup('search', '', chat.project) },
          icon('lens'), node('span', names.search + '…'))
      ]
      if (projects.includes(chat.project)) {
        entries.unshift(button('desk-menu-item', () => { closeMenu(); go(chat.project) },
          icon('note'), node('span', tr('Open Ensemble', '打开协奏', 'アンサンブルを開く'))))
      }
      popover(more, entries)
    })
    more.setAttribute('aria-expanded', 'false')
    wrap.append(box('desk-row-actions', more))
    return wrap
  }
  function projectRows(list, projectNames, expanded, floating = false) {
    for (const name of projectNames) {
      const isSolo = name === standalone
      const open = expanded.has(name)
      const items = ui.chats().filter(c => c.project === name && (!ui.filter || c.agent === ui.filter))
        .sort((a, b) => a.days - b.days || b.time.localeCompare(a.time))
      if (!items.length && ui.filter) continue
      if (!(floating && isSolo)) {
        // Match ProjectTree.swift: clicking the folder row only toggles expand/collapse.
        // Clicking the hover #note icon jumps straight to Ensemble without collapsing.
        const toggleRow = () => {
          if (open) expanded.delete(name)
          else expanded.add(name)
          const previous = list.scrollTop
          const keyboard = row.matches(':focus-visible')
          if (floating) {
            list.replaceChildren()
            projectRows(list, projectNames, expanded, true)
          } else drawList(list)
          list.scrollTop = previous
          if (keyboard) [...list.querySelectorAll('[data-project]')].find(r => r.dataset.project === name)?.focus({preventScroll: true})
        }
        const row = button('desk-row desk-folder', toggleRow,
          isSolo ? icon('bubbles') : projectIcon(open), node('span', name))
        row.dataset.project = name
        row.setAttribute('aria-expanded', String(open))
        if (ui.page === name && (!ui.selected || !open)) row.setAttribute('aria-current', 'page')
        const wrap = box('desk-folder-wrap' + (isSolo ? '' : ' has-ensemble'), row)
        const actions = box('desk-row-actions')
        if (!isSolo) {
          const launch = named(button('desk-tool desk-ensemble', e => {
            e.stopPropagation()
            go(name)
          }, icon('note')), tr('Open Ensemble', '打开协奏', 'アンサンブルを開く') + ' · ' + name)
          actions.append(launch)
        }
        const more = tool('dots', tr('More options', '更多选项', 'その他のオプション'), e => {
          e.stopPropagation()
          const entries = []
          if (!isSolo) {
            entries.push(button('desk-menu-item', () => { closeMenu(); go(name) },
              icon('note'), node('span', tr('Open Ensemble', '打开协奏', 'アンサンブルを開く'))))
          }
          entries.push(
            button('desk-menu-item', () => { closeMenu(); showPopup('search', '', isSolo ? standalone : name) },
              icon('lens'), node('span', names.search + '…')),
            box('desk-menu-sep'),
            button('desk-menu-item', () => {
              closeMenu()
              expanded.clear()
              if (floating) {
                list.replaceChildren()
                projectRows(list, projectNames, expanded, true)
              } else drawList(list)
            }, icon('prev'), node('span', tr('Collapse all', '全部收起', 'すべて折りたたむ')))
          )
          popover(more, entries)
        })
        more.setAttribute('aria-expanded', 'false')
        actions.append(more)
        wrap.append(actions)
        list.append(wrap)
      }
      if (open || (floating && isSolo)) {
        for (const chat of items) list.append(sessionRow(chat, floating && isSolo, list))
      }
    }
    if (!list.childElementCount) list.append(node('div', tr('No sessions', '暂无会话', 'セッションなし'), 'desk-missing'))
  }
  function projectMenu(solo) {
    const label = solo ? standalone : names.projects
    const open = () => {
      const list = box('desk-fly-list')
      const expanded = new Set()
      const draw = () => {
        list.replaceChildren()
        projectRows(list, solo ? [standalone] : projects, expanded, true)
      }
      const filter = valueMenu(ui, filterName, filterOptions, ui.filter, value => { ui.filter = value; draw() })
      draw()
      const title = box('desk-fly-title', node('strong', label), filter)
      popover(pick, [box('desk-fly', title, list)])
    }
    const pick = named(button('desk-row', open, icon(solo ? 'bubbles' : 'folder')), label)
    pick.setAttribute('aria-expanded', 'false')
    if (solo ? ui.page === standalone : projects.includes(ui.page)) pick.setAttribute('aria-current', 'page')
    return pick
  }
  function drawList(list) {
    const compact = folded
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
      for (const folder of folders) entry(folder, projectIcon(false))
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
    if (compact) list.append(named(button('desk-row desk-mini-find',
      () => showPopup('search', searchQuery), icon('magnifier')), names.search))
    entry('overview', icon('grid'))
    entry('insights', icon('history'))
    entry('network', icon('globe'))
    if (!compact) group(names.usage)
    for (const agent of agents) entry(agent, symbol(agent))
    if (compact) {
      list.append(projectMenu(false), projectMenu(true))
      return
    }
    const filter = valueMenu(ui, filterName, filterOptions, ui.filter, value => {
      ui.filter = value
      drawList(list)
      list.querySelector('select')?.focus({ preventScroll: true })
    })
    list.append(box('desk-group desk-project-group', node('span', names.projects), filter))
    projectRows(list, [...projects, standalone], ui.expanded)
  }
  function drawSidebar() {
    closeMenu()
    const compact = folded
    const position = rail.querySelector('.desk-list')?.scrollTop || 0
    const logo = node('img')
    logo.src = 'assets/Concertino.svg'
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
    if (e.isComposing || e.defaultPrevented || !overlay.hidden || $('.feature-viewer[open]')) return
    if (e.key === 'Escape') {
      if (menu) {
        closeMenu(true)
      }
    }
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'f' && !e.altKey) {
      e.preventDefault()
      if (e.shiftKey) return showPopup('search', searchQuery)
      if (folded) { folded = false; layout() }
      const input = rail.querySelector('input')
      if (input) {
        input.focus({ preventScroll: true })
        input.select()
      } else showPopup('search')
    }
  })
  // Cursor-style interactive scenario pills right above the live preview window.
  const scenarioBar = $('.scenario-bar')
  const scenarios = [
    {
      id: 'ensemble', glyph: 'play',
      label: tr('Watch Ensemble run', '观看协奏运行', 'アンサンブルを実行'),
      active: () => projects.includes(ui.page) && !ui.selected,
      run() {
        go('Atlas')
        requestAnimationFrame(() => {
          if (ui.ensembleDemo?.play) ui.ensembleDemo.play(0)
          else requestAnimationFrame(() => ui.ensembleDemo?.play?.(0))
        })
      }
    },
    {
      id: 'session', glyph: 'bubbles',
      label: tr('Try live Session handoff', '体验会话追问与协作', 'セッション連携を試す'),
      active: () => Boolean(ui.selected),
      run() {
        openChat(chats[0])
        requestAnimationFrame(() => {
          if (ui.sessionDemo?.playPreset) ui.sessionDemo.playPreset(0)
          else requestAnimationFrame(() => ui.sessionDemo?.playPreset?.(0))
        })
      }
    },
    {
      id: 'overview', glyph: 'grid',
      label: tr('Inspect Overview', '浏览总览与额度', '概要と利用枠を見る'),
      active: () => ui.page === 'overview' || agents.includes(ui.page),
      run() { go('overview') }
    },
    {
      id: 'network', glyph: 'globe',
      label: tr('Network & traffic', '网络与流量详情', 'ネットワークと通信量'),
      active: () => ui.page === 'network',
      run() { load('network', null, 0) }
    }
  ]
  const scenarioButtons = scenarios.map(item => {
    const el = button('scenario-pill', () => {
      item.run()
      syncScenarios()
      preview.scrollIntoView({ block: 'nearest', behavior: reducedMotion.matches ? 'instant' : 'smooth' })
    }, node('span', '', 'scenario-dot'), icon(item.glyph), node('span', item.label))
    el.dataset.scenario = item.id
    el.setAttribute('aria-pressed', 'false')
    return el
  })
  function syncScenarios() {
    if (!scenarioBar) return
    scenarioButtons.forEach((el, i) => {
      el.setAttribute('aria-pressed', String(scenarios[i].active()))
    })
  }
  if (scenarioBar) {
    scenarioBar.replaceChildren(...scenarioButtons)
    scenarioBar.hidden = false
  }

  // The screenshots and the interactive tour use the same example projects.
  function tryFeature(key) {
    stack.length = 0
    searchQuery = ''
    if (key === 'session') openChat(chats[0])
    else if (key === 'weekly') load('insights', null, 2)
    else if (key === 'network') {
      load('network', null, 1)
      main.scrollTop = main.scrollHeight
    } else if (key === 'search') {
      go('overview')
      showPopup('search', tr('offline', '离线', 'オフライン'))
    } else go(key === 'ensemble' ? 'Atlas' : 'overview')
    if (enlarged) {
      preview.scrollLeft = overlay.hidden ? main.offsetLeft : (preview.scrollWidth - preview.clientWidth) / 2
      preview.scrollTop = key === 'network' ? preview.scrollHeight : 0
    }
    if (overlay.hidden) main.focus({preventScroll: true})
    preview.scrollIntoView({block: 'center', behavior: reducedMotion.matches ? 'instant' : 'smooth'})
  }

  function mountFeatures() {
    const items = all('#features [data-feature]')
    const viewer = node('dialog', '', 'feature-viewer')
    const title = node('strong')
    title.id = 'feature-title'
    title.setAttribute('aria-live', 'polite')
    viewer.setAttribute('aria-labelledby', title.id)
    const frame = button('feature-frame', () => {
      const zoomed = frame.classList.toggle('zoomed')
      frame.setAttribute('aria-pressed', String(zoomed))
      frame.scrollLeft = frame.scrollTop = 0
    })
    const picture = node('img')
    frame.setAttribute('aria-label', tr('Zoom image', '放大图片', '画像を拡大'))
    frame.append(picture)
    let index = 0
    function display(i) {
      index = (i + items.length) % items.length
      const item = items[index]
      const image = item.querySelector('img')
      title.textContent = item.querySelector('h2').textContent
      picture.src = document.documentElement.dataset.theme === 'dark' ? item.querySelector('source').srcset : image.src
      picture.alt = image.alt
      frame.setAttribute('aria-description', image.alt)
      frame.classList.remove('zoomed')
      frame.setAttribute('aria-pressed', 'false')
      viewer.scrollTop = frame.scrollTop = frame.scrollLeft = 0
    }
    const back = named(button('', () => display(index - 1), icon('prev')), tr('Previous image','上一张','前の画像'))
    const next = named(button('', () => display(index + 1), icon('next')), tr('Next image','下一张','次の画像'))
    const close = named(button('', () => viewer.close(), icon('cross')), names.close)
    viewer.append(box('feature-tools', title, back, next, close), frame)
    viewer.addEventListener('close', () => { if (!viewer.open) viewer.remove() })
    viewer.addEventListener('keydown', e => {
      if (frame.classList.contains('zoomed') || e.altKey || e.metaKey || e.ctrlKey) return
      if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
        e.preventDefault()
        display(index + (e.key === 'ArrowLeft' ? -1 : 1))
      }
    })
    viewer.addEventListener('click', e => {
      if (e.target === viewer) viewer.close()
    })
    items.forEach((item, i) => {
      const art = item.querySelector('.feature-art')
      const heading = item.querySelector('h2')
      const label = heading.textContent
      const action = tr('Try it','试一试','試してみる')
      const launch = button('feature-try', () => tryFeature(item.dataset.feature), action, icon('arrow'))
      launch.setAttribute('aria-label', action + ' · ' + label)
      const row = box('feature-heading', heading, launch)
      art.after(row)
      const expand = button('feature-art', () => {
        display(i)
        document.body.append(viewer)
        viewer.showModal()
        close.focus({preventScroll:true})
      }, art.querySelector('picture'))
      expand.setAttribute('aria-label', tr('Enlarge','查看大图','拡大表示') + ' · ' + label)
      expand.setAttribute('aria-haspopup', 'dialog')
      expand.setAttribute('aria-description', expand.querySelector('img').alt)
      art.replaceWith(expand)
    })
  }
  mountFeatures()

  function openHash() {
    const id = location.hash.slice(1)
    if (id === 'demo' || id === 'ensemble') go('Atlas')
    else if (id === 'conversation') openChat(chats[0])
    else if (id === 'product') go('overview')
    else if (id.startsWith('session-')) {
      const chat = chats.find(c => c.id === id.slice(8))
      if (chat) {
        openChat(chat)
        preview.scrollIntoView({ block: 'center', behavior: 'instant' })
      }
    }
  }
  desktop.hidden = false
  fitPreview()
  layout()
  resize.observe(preview)
  go('overview')
  openHash()
  window.addEventListener('hashchange', openHash)
})()
