// The window in the product hero. All state belongs to this page.
;(() => {
  'use strict'

  const desk = $('#desktop')
  const main = $('#desk-view')
  const sidebar = $('#rail')
  const list = $('#rail-list')
  const titleQuery = $('#title-query')
  const popup = $('.popup')
  const veil = $('.veil')
  const settings = $('#utilities-panel')
  const compact = matchMedia('(max-width: 760px)')
  const projects = ['Atlas', 'Orbit', 'Field Notes', 'Prism', 'Studio', 'Lighthouse']
  const standalone = chats.at(-1).project
  const pageNames = {
    overview: tr('Overview', '总览', '概要'),
    insights: tr('Insights', '洞察', 'インサイト'),
    network: tr('Network', '网络', 'ネットワーク')
  }
  const projectLabel = tr('Projects', '项目', 'プロジェクト')
  const handoff = tr('Plan a handoff', '安排接力', '引き継ぎの準備')
  const searchLabel = tr('Search chat history', '聚焦搜索', 'チャット履歴を検索')
  const today = tr('Today', '今天', '今日')
  const week = tr('Last 7 days', '最近 7 天', '過去7日間')
  const sessions = n => tr(n + (n === 1 ? ' session' : ' sessions'), n + ' 个会话', n + '件のセッション')
  const inProject = project => chats.filter(chat => chat.project === project)
  const notes = new Set()
  let page = 'overview'
  let sidebarOpen = !compact.matches
  let showNetwork = true
  let auto = false
  let period = 0
  let focusBeforePopup

  function icon(name) {
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    const use = document.createElementNS(svg.namespaceURI, 'use')
    use.setAttribute('href', '#' + name)
    svg.setAttribute('aria-hidden', 'true')
    svg.append(use)
    return svg
  }

  function box(cls, ...children) {
    const el = node('div', '', cls)
    el.append(...children)
    return el
  }

  function button(cls, action, ...children) {
    const el = node('button', '', cls)
    el.append(...children)
    el.addEventListener('click', action)
    return el
  }

  function toggle(label, value, change) {
    const control = button('desk-toggle', () => {
      value = !value
      control.setAttribute('aria-checked', value)
      change(value)
    })
    control.setAttribute('role', 'switch')
    control.setAttribute('aria-label', label)
    control.setAttribute('aria-checked', value)
    return control
  }

  const tour = createTour(desktopPanels, 'window-', which => {
    popup.setAttribute('aria-label', desktopPanels.querySelector('.sheet:not([hidden]) h3').textContent)
    if (!veil.hidden) press('scene', which === 'search' ? 'search' : '')
  }, notes)
  popup.append(desktopPanels)
  function showPopup(kind, item) {
    focusBeforePopup = document.activeElement
    scopeMenu(false)
    if (compact.matches) fold(false)
    $('.workspace').inert = true
    veil.hidden = false
    desktopPanels.hidden = kind === 'settings'
    settings.hidden = kind !== 'settings'
    if (kind === 'settings') {
      const title = tr('Settings', '设置', '設定')
      popup.setAttribute('aria-label', title)
      settings.replaceChildren(node('h3', title))
      const network = toggle(pageNames.network, showNetwork, value => {
        showNetwork = value
        if (!value && page === 'network') navigate('overview')
        else drawSidebar()
      })
      settings.append(box('desk-line', pageNames.network, network))
      const linked = tr('Automatic handoffs', '自动接力', '自動引き継ぎ')
      settings.append(box('desk-line', linked, toggle(linked, auto, value => {
        auto = value
        if (page === 'overview') overview()
      })))
      settings.append(button('desk-chip', reset, tr('Reset demo', '重置演示', 'デモをリセット')))
    } else {
      tour.open(kind, item)
    }
    if (kind !== 'search') $('#dismiss').focus({ preventScroll: true })
    const rect = popup.getBoundingClientRect()
    if (rect.bottom > innerHeight || rect.top < 0) popup.scrollIntoView({ block: 'center' })
  }

  function closePopup() {
    if (veil.hidden) return
    veil.hidden = true
    $('.workspace').inert = false
    markScene()
    const back = focusBeforePopup?.getClientRects().length ? focusBeforePopup : $('#fold')
    back.focus({ preventScroll: true })
  }
  $('#dismiss').addEventListener('click', closePopup)
  veil.addEventListener('click', e => { if (e.target === veil) closePopup() })
  veil.addEventListener('keydown', e => {
    if (e.key === 'Escape') {
      e.stopPropagation()
      closePopup()
    } else if (e.key === 'Tab') {
      const items = [...popup.querySelectorAll('button:enabled, input, [tabindex="0"]')].filter(el => el.getClientRects().length)
      const first = items[0], last = items.at(-1)
      if (e.target === (e.shiftKey ? first : last)) {
        e.preventDefault()
        ;(e.shiftKey ? last : first).focus()
      }
    }
  })

  function fold(open) {
    sidebarOpen = open
    sidebar.hidden = !open
    $('#fold').setAttribute('aria-expanded', open)
    desk.classList.toggle('drawer', compact.matches && open)
    main.inert = compact.matches && open
    if (!open) scopeMenu(false)
  }
  compact.addEventListener('change', () => fold(!compact.matches))
  $('#fold').addEventListener('click', () => fold(!sidebarOpen))
  for (const control of desk.querySelectorAll('button[aria-label]')) control.title = control.getAttribute('aria-label')

  function scopeMenu(open) {
    $('#scope-menu').hidden = !open
    $('#scope').setAttribute('aria-expanded', open)
  }
  $('#scope').addEventListener('click', () => scopeMenu($('#scope-menu').hidden))
  document.addEventListener('click', e => {
    if (!e.target.closest('.title-search')) scopeMenu(false)
    if (compact.matches && sidebarOpen && !e.target.closest('#rail, #fold')) fold(false)
  })
  desk.addEventListener('keydown', e => {
    if (e.key !== 'Escape' || e.isComposing) return
    if (!$('#scope-menu').hidden) {
      scopeMenu(false)
      $('#scope').focus()
    } else if (compact.matches && sidebarOpen && !titleQuery.value) {
      fold(false)
      $('#fold').focus()
    }
  })
  function openSearch() {
    showPopup('search', titleQuery.value.trim() || undefined)
  }
  $('#quick-search').addEventListener('click', openSearch)
  $('[data-action="search"]').addEventListener('click', openSearch)
  $('[data-action="settings"]').addEventListener('click', () => showPopup('settings'))
  titleQuery.placeholder = titleQuery.getAttribute('aria-label')
  titleQuery.addEventListener('input', drawSidebar)
  titleQuery.addEventListener('focus', () => scopeMenu(false))
  titleQuery.addEventListener('keydown', e => {
    if (e.isComposing || e.key !== 'Enter' || !titleQuery.value.trim()) return
    e.preventDefault()
    list.querySelector('button')?.click()
  })

  function drawSidebar() {
    const term = titleQuery.value.toLowerCase().trim()
    list.replaceChildren()
    const add = (key, label, graphic, go) => {
      const item = button('nav-item', go || (() => navigate(key)), graphic, node('span', label))
      if (page === key) item.setAttribute('aria-current', 'page')
      list.append(item)
    }
    if (term) {
      for (const project of projects) {
        if (project.toLowerCase().includes(term)) add(project, project, icon('folder'))
      }
      for (const chat of chats) {
        if (chat.title.toLowerCase().includes(term)) add('', chat.title, symbol(chat.agent), () => openChat(chat))
      }
      if (!list.childElementCount) list.append(node('p', tr('No matching titles', '没有匹配的标题', '一致するタイトルはありません'), 'rail-label'))
      add('', searchLabel, icon('magnifier'), openSearch)
      return
    }
    add('overview', pageNames.overview, icon('grid'))
    add('insights', pageNames.insights, icon('history'))
    if (showNetwork) add('network', pageNames.network, icon('globe'))
    list.append(node('div', tr('Usage', '用量', '使用状況'), 'rail-label'))
    for (const data of quotas) add('', data.agent, symbol(data.agent), () => showPopup('quota', data))
    list.append(node('div', projectLabel, 'rail-label'))
    for (const project of projects) add(project, project, icon('folder'))
    add(standalone, standalone, icon('bubbles'))
  }

  function markScene() {
    press('scene', pageNames[page] ? page : 'project')
  }

  function openChat(chat) {
    navigate(chat.project, chat)
  }

  function navigate(next, chat, tab) {
    const fromList = list.contains(document.activeElement)
    page = next
    if (compact.matches) fold(false)
    titleQuery.value = ''
    drawSidebar()
    markScene()
    $('#crumb').textContent = pageNames[page] || page
    main.replaceChildren()
    if (page === 'overview') overview()
    else if (page === 'insights') renderInsights(main, i => openChat(chats[i]), tab)
    else if (page === 'network') renderNetwork(main)
    else projectView(chat)
    main.scrollTop = 0
    if (fromList) main.focus({ preventScroll: true })
  }

  function quotaCard(data) {
    const card = button('desk-card quota-card', () => showPopup('quota', data))
    const n = chats.filter(c => c.agent === data.agent).length
    const label = box('desk-line', symbol(data.agent), node('strong', data.agent), node('small', sessions(n), 'push'), icon('down'))
    const stats = box('quota-stats')
    data.remaining.forEach((amount, i) => {
      const number = node('span', amount + '%', 'quota-ring')
      number.style.setProperty('--value', amount + '%')
      const caption = i ? tr('Weekly', '每周', '週間') : tr('5-hour', '5 小时', '5時間')
      const reset = i ? (data === quotas[0] ? '12/25' : '12/23') : (data === quotas[0] ? '12:50' : '13:55')
      const resetAt = node('small')
      resetAt.append(node('span', tr('Resets ', '重置于 ', 'リセット '), 'reset-label'), reset)
      stats.append(box('quota-stat', number, node('span', caption), resetAt))
    })
    const amount = box('desk-amount', node('b', data.amount), node('small', today))
    stats.append(box('quota-trend', amount, sparkline(data), node('small', week + ' ' + data.week)))
    card.append(label, stats)
    if (data === quotas[1]) card.classList.add('jade')
    return card
  }

  function disclosure(title, glyph, rows, count) {
    const head = button('desk-line desk-heading', () => {
      rows.hidden = !rows.hidden
      head.setAttribute('aria-expanded', !rows.hidden)
    }, icon(glyph), node('strong', title), node('small', count, 'push'), icon('down'))
    head.setAttribute('aria-expanded', 'true')
    return box('desk-card ' + glyph + '-card', head, rows)
  }

  function overview() {
    const connected = box('desk-meta', node('i', '', 'presence'), tr('2 projects connected', '已连接 2 个项目', '2件のプロジェクトが接続中'),
      icon('link'), tr('2 linked pairs', '2 组关联', '2組のリンク'))
    const title = box('desk-title', icon('grid'), node('h3', pageNames.overview), connected)
    const cards = box('desk-grid', ...quotas.map(quotaCard))
    const time = button('desk-card desk-line time-card', () => navigate('insights', undefined, 0),
      icon('clock'), node('strong', tr('Time', '使用时间', '利用時間')),
      node('small', today, 'push'), tr('1 hr, 52 min', '1 小时 52 分钟', '1時間52分'),
      node('small', tr('30 switches', '切入 30 次', '切り替え 30回')), icon('down'))
    const mode = node('small')
    const syncMode = value => {
      auto = value
      mode.textContent = auto ? tr('Auto', '自动', '自動') : tr('Manual', '手动', '手動')
    }
    syncMode(auto)
    const active = box('desk-line', button('desk-link', () => navigate('Atlas'), 'Atlas', icon('down')), node('span', '', 'push'),
      mode, toggle(tr('Automatic handoffs', '自动接力', '自動引き継ぎ'), auto, syncMode))
    const plan = button('desk-line plan-link', () => showPopup('handoff', chats[0]),
      symbol('Codex'), icon('arrow'), symbol('Antigravity'), node('span', handoff), icon('down'))
    const history = button('desk-line history-link', () => openChat(chats[1]),
      node('i', '', 'presence'), tr('Review map downloads', '复核地图下载', '地図のダウンロードを検証'),
      node('small', tr('Completed', '已完成', '完了'), 'push'))
    const passes = disclosure(tr('Handoffs', '跨 Agent 协作', 'エージェント連携'), 'switch', box('desk-passes', active, history, plan), '')
    const tiles = box('desk-projects')
    for (const project of projects.slice(0, 2)) {
      const top = box('desk-line', node('i', '', 'presence'), node('span', '', 'push'), ...quotas.map(q => symbol(q.agent)))
      const count = inProject(project).length
      const summary = locale === 'ja' ? '会話' + count + '件' : sessions(count)
      tiles.append(button('desk-tile', () => navigate(project), top, node('span', project), node('small', summary)))
    }
    const recent = disclosure(projectLabel, 'folder', tiles, String(projects.length))
    main.replaceChildren(title, cards, time, box('desk-grid', passes, recent), activityChart())
  }

  function activityChart() {
    const labels = [tr('Daily', '每日', '日別'), tr('Weekly', '每周', '週別'), tr('Cumulative', '累计', '累計')]
    const details = node('small', '', 'chart-detail')
    const buttons = box('chart-ranges')
    const heading = box('desk-line chart-title', node('strong', tr('Combined activity', '综合活动', 'アクティビティ')), details, buttons)
    const heat = box('heat')
    const months = box('months')
    const value = (n, label) => box('chart-stat', node('small', label), node('strong', n + ' tokens'))
    const totals = box('chart-totals', value('1.4M', today), value('13M', week))
    const chart = box('desk-card activity-card', totals, heading, heat, months)
    const days = Array.from({ length: 364 }, (_, i) => 95 + ((i + 711) * (i + 149) * 73) % 1451)
    days.splice(-7, 7, 1130, 1300, 2490, 2950, 1544, 2135, 1351)
    const sum = a => a.reduce((n, d) => n + d, 0)
    const fmt = n => n < 1000 ? n + 'K' : Number((n / 1000).toFixed(2)) + 'M'
    const dates = new Intl.DateTimeFormat(locale, { month: 'short', day: 'numeric' })
    const date = i => dates.format(new Date(2026, 0, 1 + i))
    const monthNames = new Intl.DateTimeFormat(locale, { month: 'short' })
    for (let i = 0; i < 12; i++) {
      months.append(node('span', monthNames.format(new Date(2026, i, 1))))
    }
    function draw() {
      const total = sum(days)
      const caption = fmt(total) + tr(' tokens in 52 weeks', ' tokens · 52 周', ' トークン · 52週間')
      details.textContent = caption
      heat.replaceChildren()
      heat.classList.toggle('weekly', period !== 0)
      Array.from(buttons.children).forEach((btn, i) => btn.setAttribute('aria-pressed', i === period))
      const length = period === 0 ? 364 : 52
      for (let i = 0; i < length; i++) {
        const end = period ? i * 7 + 6 : i
        const start = period === 1 ? end - 6 : period === 2 ? 0 : i
        const amount = sum(days.slice(start, end + 1))
        const range = (period ? date(start) + ' – ' : '') + date(end)
        const text = range + ' · ' + fmt(amount)
        const cell = node('i')
        cell.setAttribute('aria-hidden', 'true')
        cell.style.setProperty('--level', Math.min(1, amount / [1800, 10500, total][period]))
        cell.title = text
        heat.append(cell)
      }
      heat.onpointerover = e => { if (e.target.title) details.textContent = e.target.title }
      heat.onpointerleave = () => { details.textContent = caption }
      heat.setAttribute('aria-label', caption + ' · ' + labels[period])
      heat.setAttribute('role', 'img')
    }
    labels.forEach((label, i) => buttons.append(button('', () => { period = i; draw() }, label)))
    draw()
    return chart
  }

  function projectView(initial) {
    const records = inProject(page)
    const title = box('desk-title', icon(page === standalone ? 'bubbles' : 'folder'), node('h3', page))
    const picker = box('session-list')
    const reading = box('reading')
    const layout = box('project-split', picker, reading)
    const memory = button('desk-chip', () => {
      memory.setAttribute('aria-pressed', memory.getAttribute('aria-pressed') !== 'true')
      populate()
    }, tr('Project memory', '项目记忆', 'プロジェクトメモ'))
    memory.setAttribute('aria-pressed', false)
    if (page !== standalone) title.append(memory)
    let currentChat = initial || records[0]
    function choose(chat) {
      currentChat = chat
      for (const el of picker.children) el.setAttribute('aria-pressed', el.chat === chat)
      const author = box('desk-line', symbol(chat.agent), chat.agent)
      const actions = box('reading-actions')
      if (page !== standalone) {
        const saved = notes.has(chat)
        const save = button('desk-chip', () => {
          if (saved) notes.delete(chat)
          else notes.add(chat)
          if (memory.getAttribute('aria-pressed') === 'true') populate()
          else choose(chat)
          reading.querySelector('button')?.focus({ preventScroll: true })
        }, saved ? tr('Remove note', '移除笔记', 'メモを削除') : tr('Save to memory', '记入项目记忆', 'メモに保存'))
        actions.append(save, button('desk-chip dark-chip', () => showPopup('handoff', chat), handoff, icon('arrow')))
      }
      reading.replaceChildren(node('h4', chat.title), node('p', chat.question, 'chat-question'), author, node('p', chat.reply, 'chat-reply'), actions)
      reading.scrollTop = 0
    }
    function populate() {
      const onlyNotes = memory.getAttribute('aria-pressed') === 'true'
      picker.replaceChildren()
      const items = records.filter(c => !onlyNotes || notes.has(c))
      if (!items.length) {
        reading.replaceChildren()
        picker.append(node('p', tr('Save a reply to find it here.', '把回复记入项目记忆后，就能在这里找到。', '会話から保存したメモがここに表示されます。'), 'empty'),
          button('desk-chip', () => memory.click(), tr('Back to chats', '返回会话', '会話に戻る')))
        return
      }
      for (const chat of items) {
        const title = onlyNotes ? chat.reply : chat.title
        const row = button('session-row', () => choose(chat), symbol(chat.agent), node('span', title), node('small', chat.agent))
        row.chat = chat
        picker.append(row)
      }
      choose(items.includes(currentChat) ? currentChat : items[0])
    }
    main.replaceChildren(title, layout)
    populate()
  }

  function reset() {
    closePopup()
    auto = false
    showNetwork = true
    period = 0
    notes.clear()
    tour.reset()
    resetPanels()
    fold(!compact.matches)
    navigate('overview')
    list.scrollTop = 0
    const arrow = $('#restart svg')
    if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
      arrow.animate([{ transform: 'rotate(-180deg)' }, { transform: 'rotate(0)' }], { duration: 300, easing: 'ease-out' })
    }
  }

  $('#restart').addEventListener('click', reset)
  for (const scene of scenes) scene.addEventListener('click', () => {
    closePopup()
    if (scene.dataset.scene === 'search') openSearch()
    else navigate(scene.dataset.scene === 'project' ? 'Atlas' : scene.dataset.scene)
    const bounds = desk.getBoundingClientRect()
    if (bounds.top < 0) desk.scrollIntoView({ block: 'start' })
  })
  fold(sidebarOpen)
  navigate('overview')
  desk.hidden = false
  $('.scenes').hidden = false
  for (const link of all('[data-jump]')) {
    link.hidden = false
    link.addEventListener('click', () => {
      closePopup()
      switch (link.dataset.jump) {
        case 'search': showPopup('search', tr('offline', '离线', 'オフライン')); break
        case 'quota': showPopup('quota', quotas[0]); break
        case 'project': openChat(chats[0]); break
        case 'weekly': navigate('insights', undefined, 2); break
      }
      if (veil.hidden) {
        main.focus({ preventScroll: true })
        desk.scrollIntoView({ block: 'start' })
      } else {
        popup.scrollIntoView({ block: 'center' })
      }
    })
  }
})()
