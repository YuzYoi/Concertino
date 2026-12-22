// Overview and the two usage pages share the same daily samples, totals and charts.
const overviewPages = (() => {
  'use strict'
  const today = tr('Today', '今天', '今日')
  const week = tr('Last 7 Days', '最近 7 天', '過去7日間')
  const costTitle = tr('30-day API equivalent', '近 30 天 API 等值', '30 日間の API 換算額')
  const sessions = n => tr(n + (n === 1 ? ' session' : ' sessions'), n + ' 个会话', n + ' セッション')
  const connected = tr('Connected', '已连接', '接続済み')
  const number = new Intl.NumberFormat(locale, { notation: 'compact', maximumSignificantDigits: 3 })
  const short = new Intl.NumberFormat(locale, { notation: 'compact' })
  const units = tr('tokens', 'token', 'トークン')
  const tokens = n => number.format(n) + ' ' + units
  const share = (n, total) => (n > 0 && n < total / 100 ? '<1' : Math.round(100 * n / total)) + '%'
  const sum = values => values.reduce((a, b) => a + b, 0)
  const currency = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' })
  const usd = cents => currency.format(cents / 100)
  const time = new Intl.DateTimeFormat(locale, { hour: 'numeric', minute: '2-digit' })
  const date = new Intl.DateTimeFormat(locale, { month: 'short', day: 'numeric' })
  const fullDate = new Intl.DateTimeFormat(locale, { year: 'numeric', month: 'short', day: 'numeric' })
  const month = new Intl.DateTimeFormat(locale, { month: 'short' })
  const weekday = new Intl.DateTimeFormat(locale, { weekday: 'narrow' })
  const dayLabel = new Intl.DateTimeFormat(locale, { month: 'short', day: 'numeric', weekday: 'short' })
  // Calendar days belong to the snapshot's time zone. Never parse a YYYY-MM-DD as UTC.
  const now = new Date(activitySnapshot.end + 'T12:00:00')
  const first = new Date(activitySnapshot.start + 'T12:00:00')
  function day(offset) {
    return new Date(now.getFullYear(), now.getMonth(), now.getDate() + offset, 12)
  }
  const interval = back => date.format(day(-back) < first ? first : day(-back)) + ' – ' + date.format(now)
  const label = (text, cls = '') => node('span', String(text), cls)
  const note = text => label(text, 'ov-note')
  const title = text => label(text, 'ov-heading')
  const space = () => node('span', '', 'ov-spacer')
  const dot = () => node('i', '', 'ov-dot')
  function chevron(ui, name = 'next') {
    const icon = ui.icon(name)
    icon.classList.add('ov-chevron')
    return icon
  }
  function transition(element, frames, duration = 170) {
    if (element.animate && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
      element.animate(frames, { duration, easing: 'ease-out' })
    }
  }
  function named(element, name) {
    element.title = name
    element.setAttribute('aria-label', name)
    return element
  }
  function svgElement(tag, attributes) {
    const element = document.createElementNS('http://www.w3.org/2000/svg', tag)
    for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value)
    return element
  }
  function glyph(d) {
    const icon = svgElement('svg', { viewBox: '0 0 24 24', 'aria-hidden': true })
    icon.append(svgElement('path', { d }))
    return icon
  }

  function profile(ui, data) {
    const records = activitySnapshot[data.agent]
    const detail = activitySnapshot.detail?.[data.agent] || {}
    const elapsed = (now.getDay() + 6) % 7 + 1
    // Keep Monday at the top and leave unrecorded dates blank on the calendar.
    const weeks = Math.max(52, Math.ceil((records.length - elapsed) / 7) + 1)
    const history = Array((weeks - 1) * 7 + elapsed - records.length).fill(null).concat(records)
    const days = history.slice(-7)
    const prices = detail.prices || []
    const chats = ui.chats().filter(chat => chat.agent === data.agent)
    // All timestamps and session assignments belong to the sample library.
    const hours = Array(24).fill(0)
    const projects = new Map()
    const ranked = chats.filter(chat => chat.days < 7 && chat.tokens > 0).sort((a, b) => b.tokens - a.tokens)
    for (const chat of ranked) {
      hours[parseInt(chat.time, 10)] += chat.tokens
      projects.set(chat.project, (projects.get(chat.project) || 0) + chat.tokens)
    }
    const buckets = [...projects].sort((a, b) => b[1] - a[1])
    return { data, days, history, detail, prices, amount: days.at(-1), total: sum(days),
      cost: sum(prices.map(row => row.cents)), tint: data.agent === 'Codex' ? 'ov-codex' : 'ov-antigravity',
      chats, ranked, hours, buckets }
  }

  function quota(ui, entry, { weekly, percent, minutes, speed }, detailed = false) {
    const { box } = ui
    const windowLabel = weekly ? tr('Weekly', '每周', '週間') : tr('5-hour', '5 小时', '5時間')
    const reset = new Date(now.getTime() + minutes * 60000)
    const stamp = date.format(reset) + tr(' at ', ' ', ' ') + time.format(reset)
    const resetLabel = value => tr('Resets ' + value, value + ' 重置', value + ' にリセット')
    const compact = now.toDateString() === reset.toDateString() ? time.format(reset) : date.format(reset)
    // QuotaRingTile shows the longest reset label that fits beneath each ring.
    const caption = note('')
    caption.append(label(resetLabel(stamp), 'ov-reset-full'), label(resetLabel(compact), 'ov-reset-brief'),
      label(compact, 'ov-reset-time'))
    const circle = svgElement('svg', { viewBox: '0 0 58 58', 'aria-hidden': true })
    const paint = entry.tint + (weekly ? '-weekly' : '-5h')
    const gradient = svgElement('linearGradient', { id: paint, x1: '65%', x2: '25%', y1: '100%', y2: '0%' })
    gradient.append(svgElement('stop', { offset: 0, 'stop-color': 'currentColor', 'stop-opacity': .75 }),
      svgElement('stop', { offset: 1, 'stop-color': 'currentColor' }))
    const track = { cx: 29, cy: 29, r: 26, 'stroke-width': 6, pathLength: 100 }
    circle.append(gradient, svgElement('circle', { ...track, class: 'ov-track' }),
      svgElement('circle', { ...track, stroke: 'url(#' + paint + ')', 'stroke-dasharray': percent + ' 100', transform: 'rotate(-90 29 29)' }))
    const ring = box('ov-ring', circle, label(percent + '%'))
    const forecast = Math.round(percent - minutes / (weekly ? 1440 : 60) * speed) + '%'
    const pace = weekly ? tr('On pace', '节奏平稳', '順調なペース') : tr('Plenty left', '余量充裕', '余裕あり')
    const rate = speed + (weekly ? tr('%/day', '%/天', '%/日') : tr('%/h', '%/小时', '%/時'))
    const outlook = tr('About ' + forecast + ' left at reset', '重置时预计余 ' + forecast, 'リセット時の残り約 ' + forecast)
    // Keep the original hover help available to keyboard and touch users too.
    const description = [windowLabel + ' · ' + percent + '%', resetLabel(stamp), pace + ' · ' + rate, outlook]
    const help = box('ov-tip ov-quota-tip', ...description.map(line => label(line)))
    const tile = ui.button('ov-quota', () => {
      tile.focus({ preventScroll: true })
      inspect(help.hidden)
    }, ring, label(windowLabel), caption, help)
    function inspect(show) {
      help.hidden = !show
      tile.title = show ? '' : description.join('\n')
      tile.setAttribute('aria-expanded', show)
    }
    tile.setAttribute('aria-label', description.join(', '))
    tile.addEventListener('blur', () => inspect(false))
    tile.addEventListener('keydown', event => {
      if (event.key === 'Escape' && !help.hidden) {
        event.stopPropagation()
        inspect(false)
      }
    })
    inspect(false)
    if (detailed) tile.append(box('ov-outlook', label(pace + ' · ' + rate), note(outlook)))
    return tile
  }

  function hero(ui, entry) {
    const { box, button } = ui
    const { data } = entry
    const header = button('ov-line ov-jump', () => ui.navigate(data.agent), symbol(data.agent),
      title(data.agent), space(), note(sessions(entry.chats.length)), chevron(ui))
    const peak = Math.max(...entry.days)
    const spark = sparkline({ agent: data.agent, bars: entry.days.map(n => n ? Math.max(20, n / peak * 100) : 14) })
    entry.days.forEach((count, i) => { if (!count) spark.children[i].classList.add('ov-zero') })
    const summary = box('ov-mini',
      box('ov-baseline', label(short.format(entry.amount), 'ov-value'), note(today)),
      spark, note(week + '  ' + short.format(entry.total)))
    summary.title = today + ' · ' + tokens(entry.amount) + '\n' + week + ' · ' + tokens(entry.total)
    return box('ov-card ov-hero ' + entry.tint, header,
      box('ov-hero-body', ...data.windows.map(w => quota(ui, entry, w)), summary))
  }

  function timeRow(ui) {
    const { apps, total, switches } = desktopTimeSummary(ui)
    const icons = apps.map(app => {
      const icon = ui.box('ov-app', app.icon)
      icon.title = app.name + ' · ' + app.duration
      return icon
    })
    const count = tr(switches + (switches === 1 ? ' switch' : ' switches'), '切入 ' + switches + ' 次', '切り替え ' + switches + ' 回')
    return ui.button('ov-card ov-line ov-time', () => ui.navigate('insights', null, 0),
      ui.icon('clock'), title(tr('Time', '使用时间', '利用時間')), ui.box('ov-line ov-apps', ...icons), space(),
      label(today, 'ov-today'), label(total), label(count, 'ov-switches'), chevron(ui))
  }

  function network(ui) {
    const { box, button } = ui
    const { profile, proxy, ip, location, vps, loss } = desktopNetworkSummary(ui)
    const jump = tab => () => ui.navigate('network', null, tab)
    const readings = box('ov-readings')
    function reading(tab, heading, value) {
      readings.append(button('ov-reading', jump(tab), label(heading), label(value)))
    }
    reading(0, tr('System proxy', '系统代理', 'システムプロキシ'), proxy)
    if (ip) reading(1, location || 'IPv4', ip)
    if (vps) {
      reading(2, vps, loss ? tr('Ping loss ', 'Ping 丢包率 ', 'Ping 損失率 ') + loss : tr('No tests yet', '暂无测试记录', 'テスト未実施'))
    }
    return box('ov-card ov-network', button('ov-line ov-jump', jump(0), ui.icon('globe'),
      title(tr('Network', '网络', 'ネットワーク')), space(), label(profile || '', 'ov-profile'), chevron(ui)), readings)
  }

  function disclosure(ui, key, text, redraw) {
    const expanded = ui.stats[key]
    const name = expanded ? tr('Collapse ' + text, '收起' + text, text + 'を折りたたむ')
      : tr('Expand ' + text, '展开' + text, text + 'を展開')
    const control = named(ui.button('ov-disclosure', () => {
      ui.stats[key] = !expanded
      redraw(key)
    }, chevron(ui, 'down')), name)
    control.dataset.disclosure = key
    control.setAttribute('aria-expanded', !!expanded)
    return control
  }

  function projects(ui, redraw) {
    const { box, button } = ui
    const text = tr('Projects', '项目', 'プロジェクト')
    const header = box('ov-line ov-head', ui.icon('folder'), title(text), space(), note(ui.projects.length))
    const expanded = ui.stats.projects
    if (ui.projects.length > 2) header.append(disclosure(ui, 'projects', text, redraw))
    const tiles = box('ov-tiles' + (expanded ? ' ov-expanded' : ''))
    const sorted = ui.projects.slice().sort((a, b) => Number(ui.connected.has(b)) - Number(ui.connected.has(a)))
    const visible = ui.chats()
    for (const name of expanded ? sorted : sorted.slice(0, 2)) {
      const items = visible.filter(chat => chat.project === name)
      const agents = quotas.filter(q => items.some(chat => chat.agent === q.agent))
      const row = box('ov-line', space(), ...agents.map(q => symbol(q.agent)))
      if (ui.connected.has(name)) {
        const status = dot()
        status.title = connected
        row.prepend(status)
      }
      tiles.append(button('ov-inset ov-tile', () => ui.navigate(name), row,
        label(name, 'ov-truncate'), note(sessions(items.length))))
    }
    return box('ov-card ov-projects', header, tiles)
  }

  function handoffs(ui, redraw) {
    const { box, button } = ui
    const expanded = ui.stats.handoffs
    const text = tr('Handoffs', '跨 Agent 协作', 'エージェント連携')
    const helpTitle = tr('How handoffs work', '如何协作', '連携の仕組み')
    const help = tr('Ask for a review in chat. Auto lets either agent suggest one. Approving it uses the other agent’s quota.',
      '在会话里发起审查。开启自动建议后，任一 Agent 都可提议审查，确认后会消耗对方额度。',
      'チャットでレビューを依頼できます。自動をオンにすると両者から提案できます。承認すると相手の利用枠を消費します。')
    const info = named(button('ov-info', () => ui.dialog(helpTitle, node('p', help), { width: 368, height: 166 }),
      glyph('M21.5 12a9.5 9.5 0 1 1-19 0 9.5 9.5 0 1 1 19 0ZM10.6 10.9h1.6v5.5m-1.8 0H14M12 7.4v.25')), helpTitle)
    const header = box('ov-line ov-head', ui.icon('switch'), title(text), info, space())
    const names = ui.projects.filter(project => ui.connected.has(project))
    // A completed handoff stays in history when its live session link is removed.
    const records = [[chats[0], chats[1]], [chats[3], chats[8]]]
    if (expanded) header.append(note(tr('Last 24 hours', '最近 24 小时', '過去24時間')))
    header.append(disclosure(ui, 'handoffs', text, redraw))
    const body = box('ov-handoff-list' + (expanded ? ' ov-expanded' : ''))
    for (const name of expanded ? names : names.slice(0, 1)) {
      const mode = () => ui.auto.has(name) ? tr('Auto', '自动', '自動') : tr('Manual', '手动', '手動')
      const caption = label(mode(), 'ov-mode')
      const toggle = ui.toggle(tr('Suggest reviews for ', '建议审查项目 ', 'レビューの提案 ') + name, ui.auto.has(name), value => {
        if (value) ui.auto.add(name)
        else ui.auto.delete(name)
        caption.textContent = mode()
        ui.drawSidebar()
      })
      toggle.title = tr('Suggest a review for regressions or conflicting tests. Send only after approval.',
        '发现回归或测试冲突时建议审查。确认后才会发送。', '不具合やテストの矛盾があればレビューを提案します。承認後にのみ送信します。')
      const link = button('ov-line ov-row', () => ui.navigate(name), label(name, 'ov-truncate'), chevron(ui))
      body.append(box('ov-line', box('ov-project-link', link, box('ov-line ov-note', dot(), connected)), space(), caption, toggle))
    }
    if (!names.length) body.append(note(tr('Open the same folder in Codex and Antigravity.',
      '在 Codex 和 Antigravity 中打开同一文件夹。', 'Codex と Antigravity で同じフォルダを開いてください。')))
    body.append(box('ov-rule'))
    for (const [source, target] of expanded ? records : records.slice(0, 1)) {
      const direction = box('ov-line ov-direction', symbol(source.agent), ui.icon('arrow'), symbol(target.agent))
      const summary = box('ov-transfer-name', label(expanded ? target.title : source.project, 'ov-truncate'))
      if (expanded) summary.append(note(source.project))
      const row = button('ov-line ov-row ov-transfer', () => ui.openChat(target), direction, summary, space(),
        note(tr('Completed', '已完成', '完了')))
      if (expanded) row.append(note(ui.timestamp(target)))
      row.title = source.agent + ' → ' + target.agent + '\n' + target.title
      body.append(row)
    }
    return box('ov-card ov-handoffs', header, body)
  }

  function linked(ui, pairs, redraw) {
    const { box, button } = ui
    const header = box('ov-line', ui.icon('link'), title(tr('Linked sessions', '关联会话', '関連セッション')), space())
    const card = box('ov-card ov-linked', header)
    if (!pairs.length) {
      card.append(note(tr('Share the title and link with the other agent.', '向另一位 Agent 分享会话标题和链接。',
        '相手のエージェントとタイトルとリンクを共有します。')))
      return card
    }
    header.append(note(pairs.length))
    const expanded = ui.stats.pairs
    for (const [a, b] of expanded ? pairs : pairs.slice(0, 2)) {
      const unlink = named(button('ov-remove', () => {
        for (const [chat, other] of [[a, b], [b, a]]) {
          const targets = ui.session.pairs.get(chat)
          targets.delete(other)
          if (targets.size) ui.links.set(chat, [...targets].at(-1))
          else ui.links.delete(chat)
        }
        ui.auto.delete(a.project)
        ui.auto.delete(b.project)
        ui.drawSidebar()
        redraw()
      }, ui.icon('cross')), tr('Unlink session', '解除会话关联', 'セッションの関連付けを解除'))
      const newest = a.days < b.days || (a.days === b.days && a.time >= b.time) ? a : b
      const meta = box('ov-line', note(a.project), space(), note(ui.timestamp(newest, true)), unlink)
      const chips = [a, b].map(chat => named(button('ov-line ov-row', () => ui.openChat(chat),
        symbol(chat.agent), label(chat.title, 'ov-truncate'), space(), chevron(ui)), chat.agent + ' · ' + chat.title))
      card.append(box('ov-inset ov-pair', meta, box('ov-chips', ...chips)))
    }
    if (pairs.length > 2) {
      const rest = pairs.length - 2
      const text = expanded ? tr('Show less', '收起', '折りたたむ')
        : tr('Show ' + rest + ' more', '展开其余 ' + rest + ' 条', 'さらに ' + rest + ' 件を表示')
      const more = button('ov-more', () => {
        ui.stats.pairs = !expanded
        redraw('pairs')
      }, chevron(ui, 'down'), text)
      more.dataset.disclosure = 'pairs'
      more.setAttribute('aria-expanded', !!expanded)
      card.append(more)
    }
    return card
  }

  function estimate(ui, entries, combined) {
    const { box, button } = ui
    const total = sum(entries.map(entry => entry.cost))
    const description = combined ? tr('30 Days equivalent', '近 30 天等值', '30 日間の換算額') : costTitle
    const partial = entries.some(entry => entry.detail.unpricedTokens > 0)
    const coverage = tr('Partial', '部分计价', '一部のみ')
    const formatted = (combined ? '' : '≈ ') + usd(total)
    function show() {
      const body = box('ov-prices', box('ov-line', note(interval(29)), space(), title('≈ ' + usd(total))))
      for (const entry of entries) {
        body.append(box('ov-rule'), box('ov-line ov-price-agent', symbol(entry.data.agent), entry.data.agent, space(), usd(entry.cost)))
        for (const row of entry.prices) {
          const line = box('ov-line ov-price', label(row.id, 'ov-truncate'), space(), note(tokens(row.tokens)), label(usd(row.cents)))
          line.title = row.id + ' · ' + row.tokens.toLocaleString(locale) + ' ' + units
          body.append(line)
        }
        if (entry.detail.unpricedTokens) body.append(box('ov-line ov-price ov-note',
          label(tr('Unpriced', '未计价', '価格未設定')), space(), note(tokens(entry.detail.unpricedTokens)), label('—')))
      }
      ui.dialog(costTitle, body, { width: 418, height: 118 + 45 * entries.length + 23 * entries.reduce((n, e) => n + e.prices.length + Number(!!e.detail.unpricedTokens), 0) })
    }
    const control = button('ov-line ov-estimate' + (combined ? ' ov-pill' : ' ov-row'), show, label(description))
    if (partial) control.append(note(coverage))
    control.append(label(formatted))
    control.title = tr('API estimate by model', '查看各模型的 API 等值估算', 'モデル別の API 換算額を表示')
    return control
  }

  function combinedCard(ui, entries) {
    const amount = sum(entries.map(entry => entry.amount))
    const total = sum(entries.map(entry => entry.total))
    const metric = (text, count) => ui.box('ov-metric', note(text), title(short.format(count) + ' ' + units))
    const summary = ui.box('ov-totals', metric(today, amount), metric(week, total))
    if (entries.some(entry => entry.prices.length)) summary.append(estimate(ui, entries, true))
    return ui.box('ov-card ov-combined', summary, activity(ui, entries, 'overview'))
  }

  // Daily shades use the same quartiles as ActivityCalendar. Weekly and cumulative
  // columns use the peak of the current page and exclude future days.
  function activity(ui, entries, key) {
    const { box, button } = ui
    const history = entries[0].history.map((n, i) => n == null ? null : sum(entries.map(entry => entry.history[i])))
    const recorded = history.findIndex(value => value != null)
    const allWeeks = Math.ceil(history.length / 7)
    const state = ui.stats[key + 'Activity'] ??= { mode: 0, page: 0 }
    const name = entries.length === 1 ? tr('Token activity', 'Token 用量日历', 'トークン使用履歴')
      : tr('Combined activity', '合计活动', '合計アクティビティ')
    const modes = [tr('Daily', '每日', '日別'), tr('Weekly', '每周', '週別'), tr('Cumulative', '累计', '累計')]
    const descriptions = [tr('Daily token usage', '每日 token 用量', '日ごとのトークン使用量'),
      tr('Weekly token usage', '每周 token 用量', '週ごとのトークン使用量'),
      tr('Running total from the first day shown', '从所示首日起累计', '表示初日からの合計')]
    const controls = box('ov-line ov-controls')
    const total = note('')
    const header = box('ov-activity-head', title(name), total, controls)
    const image = svgElement('svg', { 'aria-hidden': true, class: 'ov-grid' })
    const tip = box('ov-tip')
    tip.hidden = true
    const plot = box('ov-plot', image, tip)
    plot.tabIndex = 0
    plot.setAttribute('role', 'slider')
    plot.setAttribute('aria-valuemin', '0')
    const labels = box('ov-months')
    const chart = box('ov-activity', header, plot, labels)
    const buttons = modes.map((name, i) => {
      const control = button('ov-mode-button', () => {
        if (state.mode === i) return
        state.mode = i
        draw()
        transition(image, { opacity: [.38, 1] })
      }, name)
      control.title = descriptions[i]
      return control
    })
    function page(step, text) {
      return named(button('ov-step', () => {
        state.page += step
        draw()
        transition(image, { opacity: [.38, 1] })
      }, chevron(ui, step > 0 ? 'prev' : 'next')), text)
    }
    const earlier = page(1, tr('Earlier weeks', '更早的几周', '前の期間'))
    const later = page(-1, tr('Later weeks', '更近的几周', '次の期間'))
    const pages = box('ov-line ov-pages', earlier, later)
    controls.append(...buttons, pages)
    let width = 0, weeks, offset, samples, selected, peak
    const dayAt = i => day(offset + i + 1 - history.length)
    const roundCell = (column, row) => 'M' + (column * 100 + 25) + ' ' + (row * 100)
      + 'h28q25 0 25 25v28q0 25 -25 25h-28q-25 0 -25 -25v-28q0 -25 25 -25z'

    const filledRows = count => count > 0 ? Math.max(1, Math.round(7 * count / peak)) : 0
    function draw() {
      if (!width) return
      weeks = Math.max(1, Math.min(52, Math.floor(width / 13.25)))
      const maxOffset = Math.max(0, allWeeks - Math.floor(recorded / 7) - weeks)
      const last = Math.ceil(maxOffset / weeks)
      state.page = Math.min(last, Math.max(0, state.page))
      offset = 7 * (allWeeks - weeks - Math.min(maxOffset, weeks * state.page))
      const series = history.slice(offset, offset + weeks * 7)
      const count = number.format(sum(series))
      total.textContent = tr(count + ' tokens in ' + weeks + ' weeks', weeks + ' 周共 ' + count + ' token', weeks + '週間で ' + count + ' トークン')
      total.title = fullDate.format(dayAt(Math.max(0, recorded - offset))) + ' – ' + fullDate.format(dayAt(series.length - 1))
      buttons.forEach((button, i) => button.setAttribute('aria-pressed', i === state.mode))
      pages.hidden = !last
      earlier.disabled = state.page === last
      later.disabled = state.page === 0
      const positive = series.filter(n => n > 0).sort((a, b) => a - b)
      const limits = [0.25, 0.5, 0.75].map(q => positive[Math.ceil(positive.length * q) - 1])
      samples = series
      if (state.mode) {
        let running = 0
        samples = Array.from({ length: weeks }, (_, i) => {
          const value = sum(series.slice(7 * i, 7 * (i + 1)))
          running += value
          return state.mode === 1 ? value : running
        })
      }
      peak = Math.max(...samples)
      const fills = ['', '', '', '', '']
      for (let i = 0; i < weeks; i++) {
        const height = filledRows(samples[i])
        for (let row = 0; row < 7; row++) {
          const n = series[i * 7 + row]
          const level = state.mode ? (row >= 7 - height ? 4 : 0) : n > 0 ? 1 + limits.filter(q => n >= q).length : 0
          fills[level] += roundCell(i, row)
        }
      }
      image.setAttribute('viewBox', '0 0 ' + (100 * weeks - 22) + ' 678')
      image.replaceChildren(...fills.map((d, i) => svgElement('path', {
        d, fill: i ? 'var(--ov-tint)' : 'var(--ov-empty)', opacity: [1, .25, .47, .72, 1][i]
      })))
      const pitch = width / (weeks - .22)
      labels.replaceChildren()
      let previous = Infinity
      for (let i = series.length - 1; i >= 0; i--) {
        const stamp = dayAt(i)
        if (i && stamp.getDate() !== 1) continue
        if (!i && weeks === 52 && stamp.getMonth() === dayAt(series.length - 1).getMonth()) continue
        const x = Math.min(Math.floor(i / 7) * pitch, Math.max(0, width - 32))
        if (previous - x < 40) continue
        const mark = note(month.format(stamp))
        mark.style.left = x + 'px'
        labels.prepend(mark)
        previous = x
      }
      selected = undefined
      tip.hidden = true
      plot.setAttribute('aria-label', descriptions[state.mode])
      plot.setAttribute('aria-valuemax', samples.length - 1)
      select(samples.length - 1, false)
    }

    function select(index, visible = true) {
      if (visible && !tip.hidden && selected === index) return
      selected = index
      const col = state.mode ? index : Math.floor(index / 7)
      const row = state.mode ? 0 : index % 7
      const end = Math.min(7 * col + 6, history.length - offset - 1)
      const startDate = fullDate.format(dayAt(7 * col))
      const endDate = fullDate.format(dayAt(end))
      const stamp = state.mode === 1 ? tr('Week of ' + startDate, startDate + ' 当周', startDate + ' の週')
        : state.mode === 2 ? tr('Through ' + endDate, '截至 ' + endDate, endDate + ' まで')
          : (state.page ? fullDate : date).format(dayAt(index))
      const value = samples[index] == null || offset + end < recorded
        ? tr('No records', '无记录', '記録なし') : tokens(samples[index])
      plot.setAttribute('aria-valuenow', index)
      plot.setAttribute('aria-valuetext', stamp + ' · ' + value)
      tip.hidden = !visible
      if (!visible) return
      const pitch = width / (weeks - .22)
      tip.replaceChildren(label(stamp), label(value))
      tip.style.left = Math.max(0, Math.min(width - tip.offsetWidth, pitch * (col + .39) - tip.offsetWidth / 2)) + 'px'
      const above = row * pitch - tip.offsetHeight - 4
      const spaceAbove = (plot.getBoundingClientRect().top - ui.main.getBoundingClientRect().top) / ui.scale
      tip.style.top = (spaceAbove + above >= 0 ? above : (state.mode ? 6.78 : row + .78) * pitch + 4) + 'px'
      // Keep the gaps clear while highlighting a whole week, just as in ActivityHoverOverlay.
      const marker = svgElement('g', { class: 'ov-marker' })
      const height = filledRows(samples[index])
      for (let r = row; r < (state.mode ? 7 : row + 1); r++) {
        const lit = state.mode ? r >= 7 - height : samples[index] > 0
        marker.append(svgElement('path', { d: roundCell(col, r), class: lit ? 'ov-used' : 'ov-unused' }))
      }
      image.querySelector('g')?.remove()
      image.append(marker)
    }
    function hide() {
      tip.hidden = true
      image.querySelector('g')?.remove()
    }
    function hover(event) {
      if (!samples) return
      const frame = plot.getBoundingClientRect()
      const column = Math.min(weeks - 1, Math.max(0, Math.floor((event.clientX - frame.left) / frame.width * (weeks - .22) + .11)))
      const row = Math.min(6, Math.max(0, Math.floor((event.clientY - frame.top) / frame.height * 6.78 + .11)))
      const index = state.mode ? column : column * 7 + row
      if (index < samples.length) select(index)
      else hide()
    }
    plot.addEventListener('pointermove', hover)
    plot.addEventListener('pointerdown', event => {
      plot.focus({ preventScroll: true })
      hover(event)
    })
    plot.addEventListener('pointerleave', event => { if (event.pointerType !== 'touch') hide() })
    plot.addEventListener('focus', () => { if (plot.matches(':focus-visible') && samples) select(selected) })
    plot.addEventListener('blur', hide)
    plot.addEventListener('keydown', event => {
      if (!samples) return
      const step = state.mode ? 1 : 7
      const keys = { ArrowRight: step, ArrowLeft: -step, ArrowUp: -1, ArrowDown: 1, Home: -selected, End: samples.length }
      if (event.key === 'Escape' && !tip.hidden) {
        event.stopPropagation()
        hide()
      }
      if (!(event.key in keys)) return
      event.preventDefault()
      select(Math.max(0, Math.min(samples.length - 1, selected + keys[event.key])))
    })
    const observer = new ResizeObserver(([entry]) => {
      if (!plot.isConnected) return observer.disconnect()
      if (!entry.contentRect.width || width === entry.contentRect.width) return
      width = entry.contentRect.width
      draw()
    })
    observer.observe(plot)
    return chart
  }

  function overview(ui) {
    const { box, main, stats } = ui
    const page = box('ov-page')
    const profiles = quotas.map(data => profile(ui, data))
    const heading = box('ov-line ov-title', ui.icon('grid'), label(tr('Overview', '总览', '概要')), space())
    const status = box('ov-line ov-status')
    const handoffProjects = box('ov-columns')
    const links = box('ov-links')
    function refresh(key) {
      // Expanding one card does not change the project count, its sibling or
      // the linked sessions. Keep those elements and their controls mounted.
      if (key === 'handoffs' || key === 'projects') {
        const card = key === 'handoffs' ? handoffs(ui, refresh) : projects(ui, refresh)
        const old = key === 'handoffs' ? handoffProjects.firstElementChild : handoffProjects.lastElementChild
        old.replaceWith(card)
        handoffProjects.classList.toggle('ov-full', !!(stats.handoffs || stats.projects))
        finishDisclosure(key, card)
        return
      }
      const projectsCount = ui.connected.size
      const pairs = []
      for (const [chat, targets] of ui.session.pairs) {
        if (chat.agent !== 'Codex') continue
        for (const target of targets) pairs.push([chat, target])
      }
      if (key === 'pairs') {
        links.replaceChildren(linked(ui, pairs, refresh))
        finishDisclosure(key, links)
        return
      }
      const pairCount = pairs.length
      status.replaceChildren()
      if (projectsCount) {
        const text = tr(projectsCount + (projectsCount === 1 ? ' project connected' : ' projects connected'),
          projectsCount + ' 个项目已连接', '接続済みのプロジェクト ' + projectsCount + ' 件')
        status.append(box('ov-line', dot(), text))
      }
      if (pairCount) {
        const text = tr(pairCount + (pairCount === 1 ? ' linked pair' : ' linked pairs'),
          pairCount + ' 组已关联', pairCount + ' 件の連携ペア')
        status.append(box('ov-line', ui.icon('link'), text))
      }
      handoffProjects.replaceChildren(handoffs(ui, refresh), projects(ui, refresh))
      handoffProjects.classList.toggle('ov-full', !!(stats.handoffs || stats.projects))
      links.replaceChildren(linked(ui, pairs, refresh))
    }
    function finishDisclosure(key, card) {
      const control = card.querySelector('[data-disclosure="' + key + '"]')
      control?.focus({ preventScroll: true })
      const arrow = control?.querySelector('.ov-chevron')
      if (arrow) transition(arrow, { transform: stats[key] ? ['rotate(0deg)', 'rotate(180deg)'] : ['rotate(180deg)', 'rotate(0deg)'] }, 220)
      ui.enter(card)
    }
    heading.append(status)
    page.append(heading, box('ov-columns', ...profiles.map(entry => hero(ui, entry))), timeRow(ui),
      handoffProjects, network(ui), combinedCard(ui, profiles), links)
    refresh()
    main.append(page)
  }

  // The bar selection survives pointer movement. A second click clears it.
  function bars(ui, entry, hourly, readout) {
    const { box, button } = ui
    const samples = hourly ? entry.hours : entry.days
    const total = sum(samples)
    const peak = Math.max(...samples)
    const peakIndex = samples.indexOf(peak)
    const normal = hourly ? tr('Peak ', '峰值 ', 'ピーク ') + hour(peakIndex) : interval(6)
    const chart = box(hourly ? 'ov-bars ov-hours' : 'ov-bars ov-days')
    let selected = -1
    function hour(index) { return String(index % 24).padStart(2, '0') + ':00' }
    function name(index) {
      return hourly ? hour(index) + '–' + hour(index + 1) : dayLabel.format(day(index - 6))
    }
    function display(index) {
      const value = samples[index]
      if (index < 0) readout.textContent = normal
      else readout.replaceChildren(label(name(index)), title(short.format(value)),
        label(value ? '(' + share(value, total) + ')' : ''))
      chart.classList.toggle('ov-active', index >= 0)
      buttons.forEach((item, i) => {
        item.classList.toggle('ov-lit', i === index)
        item.setAttribute('aria-pressed', i === selected)
      })
    }
    const buttons = samples.map((n, i) => {
      const ratio = n ? Math.max(hourly ? .16 : .2, n / peak) : hourly ? .08 : .14
      const bar = node('i', '', 'ov-bar')
      const primary = hourly ? i === peakIndex : i === 6
      if (hourly && !primary) bar.style.setProperty('--ov-alpha', .45 + .4 * ratio)
      bar.style.setProperty('--ov-fraction', ratio)
      const column = named(button('ov-column', () => {
        selected = selected === i ? -1 : i
        display(selected)
      }, bar), name(i) + ' · ' + tokens(n))
      if (!n) column.classList.add('ov-zero')
      if (primary) column.classList.add('ov-primary')
      if (!hourly) {
        column.prepend(label(short.format(n), 'ov-bar-value'))
        column.append(label(weekday.format(day(i - 6))))
      }
      column.addEventListener('pointerenter', event => { if (event.pointerType !== 'touch') display(i) })
      column.addEventListener('pointerleave', () => display(selected))
      column.tabIndex = primary ? 0 : -1
      column.addEventListener('focus', () => {
        buttons.forEach((item, j) => { item.tabIndex = j === i ? 0 : -1 })
        display(i)
      })
      column.addEventListener('blur', () => display(selected))
      column.addEventListener('keydown', event => {
        if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
          const next = buttons[i + (event.key === 'ArrowLeft' ? -1 : 1)]
          if (next) {
            event.preventDefault()
            next.focus({ preventScroll: true })
          }
        }
        if (event.key === 'Escape' && selected !== -1) {
          event.stopPropagation()
          selected = -1
          display(-1)
        }
      })
      return column
    })
    chart.append(...buttons)
    display(-1)
    return chart
  }

  function metrics(ui, entry) {
    const { box } = ui
    function metric(text, n) {
      const item = box('ov-metric', note(text), box('ov-baseline', label(short.format(n), 'ov-value'), note(units)))
      item.title = text + ' · ' + n.toLocaleString(locale) + ' ' + units
      return item
    }
    const readout = box('ov-line ov-readout')
    const card = box('ov-card ov-metrics', box('ov-line', metric(today, entry.amount), metric(week, entry.total)),
      box('ov-week', readout, bars(ui, entry, false, readout)), space())
    if (entry.prices.length) card.append(estimate(ui, [entry], false))
    return card
  }

  function windows(ui, entry) {
    const { box } = ui
    const heading = box('ov-line', glyph('M4.1 18.5a10 10 0 1 1 15.8 0ZM5.7 12.3h1.1M7.5 7.8l.8.8M12 5.8V7m6.3 5.3h-1.1M12 14l4.8-6.5M13.4 14a1.4 1.4 0 1 1-2.8 0 1.4 1.4 0 1 1 2.8 0Z'),
      title(tr('Remaining quota', '剩余额度', '残りの利用枠')))
    const source = entry.data.agent === 'Codex' ? 'Codex' : 'Gemini'
    const stamp = date.format(now) + ' ' + time.format(now)
    const footer = box('ov-line', note(source), space(), note(tr('Updated ' + stamp, '更新于 ' + stamp, stamp + ' に更新')))
    return box('ov-card ov-windows', heading,
      box('ov-window-rings', ...entry.data.windows.map(w => quota(ui, entry, w, true))), footer)
  }

  function ranking(ui, entry) {
    const { box, button } = ui
    const items = entry.chats.slice().sort((a,b) => a.days - b.days || b.time.localeCompare(a.time))
    const tabs = [tr('Top sessions', '会话排行', 'セッション別'), tr('Top projects', '项目排行', 'プロジェクト別'),
      tr('Recent sessions', '最近会话', '最近のセッション')]
    const project = tr('Project', '项目', 'プロジェクト')
    const period = note(week)
    const table = box('ov-table')
    const key = entry.data.agent + 'Ranking'
    const underline = node('i', '', 'ov-underline')
    const controls = tabs.map((text, i) => button('ov-tab', () => {
      if (i === ui.stats[key]) return
      const before = underline.getBoundingClientRect()
      display(i)
      const after = underline.getBoundingClientRect()
      if (after.width) transition(underline, { transform: [
        'translateX(' + (before.left - after.left) / ui.scale + 'px) scaleX(' + before.width / after.width + ')', 'none'
      ] }, 220)
    }, text))
    function display(index) {
      ui.stats[key] = index
      controls[index].append(underline)
      const buckets = index === 1, recent = index === 2
      period.hidden = recent
      table.classList.toggle('ov-buckets', buckets)
      table.classList.toggle('ov-recent', recent)
      controls.forEach((control, i) => control.setAttribute('aria-pressed', i === index))
      const header = box('ov-table-row ov-note', label(buckets ? project : tr('Session', '会话', 'セッション')))
      if (!buckets) header.append(label(project))
      if (recent) header.append(label(tr('Updated', '更新时间', '更新日時')))
      else header.append(label(tr('Tokens', '用量', 'トークン')), label(tr('Share', '占比', '割合')))
      const values = recent ? items : buckets ? entry.buckets : entry.ranked
      table.replaceChildren()
      if (!values.length) {
        const hint = entry.total ? tr('Usage unavailable', '暂无用量记录', '使用量を取得できません')
          : tr('No usage in the last 7 days', '最近 7 天暂无用量记录', '過去7日間の利用記録はありません')
        table.append(label(hint, 'ov-empty'))
        return
      }
      table.append(header)
      values.slice(0, 5).forEach(chat => {
        const value = buckets ? chat[1] : chat.tokens
        const text = buckets ? chat[0] : chat.title
        const first = box('ov-line', label(text, 'ov-truncate'))
        if (recent && ui.links.has(chat)) first.append(ui.icon('link'))
        if (buckets && ui.connected.has(text)) first.append(dot())
        const row = button('ov-table-row ov-row', () => buckets ? ui.navigate(text) : ui.openChat(chat), first)
        if (!buckets) row.append(label(chat.project, 'ov-truncate'))
        if (recent) row.append(label(ui.timestamp(chat, true)))
        else row.append(label(number.format(value)), label(share(value, entry.total)))
        row.title = text + (buckets ? '' : '\n' + chat.project) + (recent ? '' : '\n' + value.toLocaleString(locale) + ' ' + units)
        table.append(row)
      })
    }
    display(ui.stats[key] ?? 0)
    return box('ov-card ov-ranking', box('ov-line ov-tabs', ...controls, space(), period), table)
  }

  function breakdown(ui, entry) {
    const { box } = ui
    const header = box('ov-line', glyph('M10.5 3a9.4 9.4 0 1 0 10.4 10.5h-9.3a1.1 1.1 0 0 1-1.1-1.1ZM14 2.5a8.4 8.4 0 0 1 7.5 7.5H14Z'),
      title(tr('Token breakdown', 'Token 构成', 'トークン内訳')), space())
    const card = box('ov-card ov-breakdown', header)
    const counts = entry.detail.breakdown || []
    if (sum(counts)) {
      const denominator = counts[0] + counts[1]
      if (denominator) header.append(box('ov-line ov-cache', dot(), tr('Cache hit ', '缓存命中 ', 'キャッシュ率 ') + share(counts[0], denominator)))
      const segments = box('ov-segments')
      const legend = box('ov-legend')
      const names = [tr('Cached', '缓存命中', 'キャッシュ'), tr('Input', '新输入', '新規入力'), tr('Output', '输出', '出力')]
      counts.forEach((count, i) => {
        const item = box('ov-line', dot(), note(names[i]), label(number.format(count)))
        item.title = names[i] + ' · ' + count.toLocaleString(locale) + ' ' + units
        const segment = node('i')
        segment.style.flexGrow = count
        segment.hidden = !count
        segment.title = item.title
        segments.append(segment)
        legend.append(item)
      })
      card.append(segments, legend)
    } else card.append(note(tr('Token breakdown unavailable', '无可用的 Token 分类明细', 'トークンの内訳を取得できません')))
    const models = entry.detail.models || []
    if (models.length) {
      const list = box('ov-models', note(tr('Models', '模型分布', 'モデル別')))
      for (const model of models.slice(0, 4)) {
        list.append(box('ov-line', label(model.id, 'ov-truncate'), space(), label(number.format(model.tokens)),
          note(share(model.tokens, entry.total))))
      }
      card.append(list)
    }
    return card
  }

  function rhythm(ui, entry) {
    const { box } = ui
    const readout = box('ov-line ov-readout')
    const card = box('ov-card ov-rhythm', box('ov-line', glyph('M2 10v4m3.3-7v10m3.4-13v16M12 8v8m3.3-14v20m3.4-16v12m3.3-8v4'),
      title(tr('Hourly rhythm', '24 小时节律', '24時間リズム')), space(), readout))
    card.title = tr('By sample session time', '按演示会话时间分配', 'サンプルセッションの時刻で集計')
    if (entry.hours.some(n => n > 0)) {
      card.append(bars(ui, entry, true, readout), box('ov-ticks', ...['00','06','12','18','23'].map(value => note(value))))
    } else card.append(note(tr('Usage unavailable', '暂无用量记录', '使用量を取得できません')))
    return card
  }

  function usage(ui, data) {
    const { box } = ui
    const entry = profile(ui, data)
    const n = new Set(entry.chats.filter(chat => chat.project !== ui.standalone).map(chat => chat.project)).size
    const projects = tr(n + (n === 1 ? ' current project' : ' current projects'), '当前项目 ' + n + ' 个', '現在のプロジェクト ' + n + ' 件')
    const summary = box('ov-line ov-status', dot(), sessions(entry.chats.length) + '  ·  ' + projects)
    const header = box('ov-line ov-title', symbol(data.agent), label(data.agent), space(), summary)
    ui.main.append(box('ov-page ov-usage ' + entry.tint, header,
      box('ov-columns', metrics(ui, entry), windows(ui, entry)),
      box('ov-card', activity(ui, [entry], data.agent)), ranking(ui, entry),
      box('ov-columns', breakdown(ui, entry), rhythm(ui, entry))))
  }
  return { overview, usage }
})()

function renderOverview(ui) { overviewPages.overview(ui) }
function renderUsage(ui, data) { overviewPages.usage(ui, data) }
