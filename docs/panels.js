// The Insights and Network views in the interactive window. All readings and
// routes are local examples. Switching a sample never starts a network request.
;(() => {
  'use strict'

  const t = tr
  const today = t('Today', '今天', '今日')
  const network = t('Network', '网络', 'ネットワーク')
  const insights = t('Insights', '洞察', 'インサイト')
  const insightTabs = [t('Statistics','统计数据','統計'), t('Timeline','时间线','タイムライン'), t('Weekly review','周报','週間レポート')]
  const networkTabs = [t('Proxy','代理','プロキシ'), 'IP', 'VPS', t('Profiles','配置','プロファイル'), t('Rules','规则','ルール')]
  const cancel = t('Cancel','取消','キャンセル')
  const save = t('Save','保存','保存')
  const collapse = t('Collapse','收起','折りたたむ')
  const remove = t('Remove','移除','削除')
  const sample = t('Sample data','示例数据','サンプルデータ')
  const noMatches = t('No matching results','没有匹配的结果','一致する項目はありません')
  const more = n => t('Show ' + n + ' more', '再显示 ' + n + ' 项', 'あと' + n + '件を表示')
  const text = (value, cls = '') => node('span', value, cls)
  const dim = value => text(value, 'cp-dim')
  const small = value => node('small', value, 'cp-dim')
  const bold = value => node('strong', value, 'cp-bold')
  const block = (cls, ...items) => {
    const result = node('div', '', 'cp-' + cls)
    result.append(...items)
    return result
  }
  const row = (...items) => block('row', ...items)
  const line = (...items) => block('line', ...items)
  const card = (...items) => block('card', ...items)
  const right = (...items) => block('right', ...items)
  const action = (cls, run, ...items) => {
    const button = node('button', '', 'cp-' + cls)
    button.type = 'button'
    button.append(...items)
    button.addEventListener('click', run)
    return button
  }
  const pill = (label, run) => action('pill', run, label)
  function describe(el, title) {
    el.setAttribute('aria-label', title)
    el.title = title
    return el
  }
  function iconButton(ui, icon, title, run) {
    return describe(action('icon', run, ui.icon(icon)), title)
  }
  function arrow(ui, side = 'right') {
    const svg = ui.icon('down')
    svg.classList.add('cp-chevron', 'cp-' + side + '-arrow')
    return svg
  }
  const paths = {
    nodes: 'M7 6a2.6 2.6 0 1 1-5.2 0A2.6 2.6 0 1 1 7 6Zm15.2 0a2.6 2.6 0 1 1-5.2 0 2.6 2.6 0 1 1 5.2 0ZM14.6 18a2.6 2.6 0 1 1-5.2 0 2.6 2.6 0 1 1 5.2 0Z',
    route: 'M12 21v-5.7c0-2.4-1-3.7-2.6-5.3L4 4.6M12 15.3c0-2.4 1-3.7 2.6-5.3L20 4.6M4 9.2v-5h5m5.6 0h5v5',
    wave: 'M1.8 12h4.5L9.6 3l3.7 18 3-13 1.9 4h4',
    bars: 'M2 10v4m4-7v10m4-14v18m4-15v12m4-14v16m4-11v6',
    server: 'M4 3h16a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2ZM2 9h20M2 15h20M17.5 6h.6m-.6 6h.6m-.6 6h.6',
    laptop: 'M4 17V6.5A1.5 1.5 0 0 1 5.5 5h13A1.5 1.5 0 0 1 20 6.5V17M1.5 18h21',
    info: 'M21.5 12a9.5 9.5 0 1 1-19 0 9.5 9.5 0 1 1 19 0ZM10.6 11h1.6v5.6m-1.6 0h3.1M12 7.5v.1',
    dots: 'M5 12h.3m6.5 0h.3m6.6 0h.3'
  }
  function glyph(name) {
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    const path = document.createElementNS(svg.namespaceURI, 'path')
    svg.setAttribute('viewBox', '0 0 24 24')
    svg.setAttribute('aria-hidden', 'true')
    svg.classList.add('cp-glyph-' + name)
    path.setAttribute('d', paths[name])
    if (name === 'nodes') {
      const edges = document.createElementNS(svg.namespaceURI, 'path')
      edges.setAttribute('d', 'M9.5 6h5M7 10l2.5 4M17 10l-2.5 4')
      edges.setAttribute('stroke-dasharray', '.25 2.1')
      edges.setAttribute('opacity', '.58')
      svg.append(edges)
    }
    if (name === 'dots') path.setAttribute('stroke-width', '3.3')
    svg.append(path)
    return svg
  }
  function menu(ui, title, items, selected, pick, cls = '', display) {
    const select = node('select')
    select.setAttribute('aria-label', title)
    items.forEach(item => select.append(node('option', item)))
    select.selectedIndex = selected
    const label = block('menu ' + cls, display ?? text(items[selected]))
    if (!display) label.append(arrow(ui, 'down'))
    label.append(select)
    select.addEventListener('change', () => {
      const value = select.selectedIndex
      select.selectedIndex = selected
      if (value !== selected) pick(value)
    })
    return label
  }
  function picker(title, items, selected, pick, cls = 'tabs', indices = items.map((_, i) => i)) {
    const group = block(cls)
    group.setAttribute('role', 'group')
    group.setAttribute('aria-label', title)
    group.dataset.segments = String(indices.length)
    group.style.setProperty('--cp-segments', String(indices.length))
    group.style.setProperty('--cp-index', String(indices.indexOf(selected)))
    indices.forEach((i,index) => {
      const button = action('choice', () => {
        if (selected === i) return
        selected = i
        group.style.setProperty('--cp-index', index)
        for (const item of group.children) item.setAttribute('aria-pressed', item === button)
        pick(i)
      }, items[i])
      button.setAttribute('aria-pressed', selected === i)
      if (cls !== 'range') button.addEventListener('keydown', event => {
        if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return
        event.preventDefault()
        const next = group.children[index + (event.key === 'ArrowLeft' ? -1 : 1)]
        next?.focus({preventScroll:true})
        next?.click()
      })
      group.append(button)
    })
    return group
  }
  function input(label, value = '', type = 'search') {
    const el = node('input', '', 'cp-field')
    el.type = type
    el.placeholder = label
    el.setAttribute('aria-label', label)
    el.autocomplete = 'off'
    el.value = value
    el.maxLength = 100
    return el
  }
  function track(width, color) {
    const fill = node('i')
    fill.style.width = Math.min(100, width) + '%'
    fill.style.background = color
    return block('track', fill)
  }
  function disclosure(button, expanded) {
    button.setAttribute('aria-expanded', expanded)
    return button
  }
  function sheet(ui, title, content, width = 504, height = 416) {
    content.classList.add('cp-sheet')
    ui.dialog(title, content, {width, height})
  }
  function footer(ui, confirm, run) {
    return right(pill(cancel, () => ui.closePopup()), action('pill cp-primary', run, confirm))
  }
  function confirmLocal(ui, title, detail, button, apply) {
    sheet(ui, title, block('stack', text(detail), footer(ui, button, () => {
      ui.closePopup()
      apply()
    })), 424, 200)
  }

  // Keep the page selector in place while the body scrolls. Only a section
  // change resets the scroll position. Filtering never redraws the title bar.
  function page(ui, state, title, symbolName, tabs, available, draw) {
    const header = block('header')
    const body = block('body')
    const panel = block('panel', header, body)
    ui.main.replaceChildren(panel)
    function change(i) {
      const direction = Math.sign(i - state.tab)
      state.tab = i
      ui.main.scrollTop = 0
      if (i > 2 || !header.querySelector('.cp-tabs')) heading()
      content()
      if (direction) ui.enter(body, direction * 6, 0)
    }
    function heading() {
      const detail = state.tab > 2
      const heading = node('h3')
      heading.append(detail ? describe(action('back', () => change(0), arrow(ui, 'left')), t('Back','返回','戻る')) : ui.icon(symbolName),
        detail ? tabs[state.tab] : title)
      header.replaceChildren(heading)
      if (!detail && available.length > 1) {
        const control = picker(title, tabs, state.tab, change, 'tabs', available)
        control.style.setProperty('--cp-segments', available.length)
        header.append(control)
      }
    }
    function content() {
      const previous = ui.main.scrollTop
      body.replaceChildren()
      draw(body, content, change)
      ui.main.scrollTop = previous
    }
    heading()
    content()
  }

  // Minutes and switches for ChatGPT, Antigravity and Gemini, Nov 22 – Dec 21.
  const days = [
    [28,47,14,7,12,4], [65,39,52,20,10,10], [138,126,63,35,33,17], [76,34,17,20,9,5],
    [134,66,74,34,17,20], [86,164,41,22,42,11], [37,27,0,10,7,0], [28,53,8,7,14,2],
    [141,114,45,36,29,12], [79,138,18,20,36,5], [55,66,43,14,17,12], [153,96,51,39,25,14],
    [127,73,20,33,19,5], [0,18,0,0,5,0], [65,55,7,17,14,2], [120,129,32,31,33,9],
    [152,65,84,39,17,23], [110,86,22,28,22,6], [103,136,43,26,35,12], [136,83,35,35,21,9],
    [42,0,22,11,0,6], [32,14,18,8,4,5], [128,56,42,33,14,11], [151,133,48,39,34,13],
    [84,100,41,22,26,11], [113,48,69,29,12,18], [165,79,52,42,20,14], [94,32,6,24,8,2],
    [24,46,25,6,12,7], [58,35,19,13,11,6]
  ]
  const intervals = [
    [0,0,0],[3,0,0],[7,1,0],[6,0,0],[0,5,0],[2,3,0],[0,0,4],[0,0,0],[0,0,0],[8,0,0],
    [5,2,0],[0,6,0],[0,2,3],[4,0,0],[0,0,0],[0,0,0],[0,0,2],[3,0,0],[0,0,5],[0,0,0],
    [6,1,0],[4,0,0],[0,7,0],[2,1,0],[0,0,0],[0,4,0],[0,3,2],[0,0,0],[6,0,3],[2,0,0]
  ].map(row => [...row, ...row.map(v => Number(v > 0))])
  const total = row => row[0] + row[1] + row[2]
  const sum = rows => rows.reduce((a, b) => a.map((v, i) => v + b[i]))
  const switches = n => tr(n + (n === 1 ? ' switch' : ' switches'), '切入 ' + n + ' 次', '切り替え ' + n + ' 回')
  function duration(minutes) {
    const h = Math.floor(minutes / 60), m = minutes % 60
    return (h ? h + tr('h ', '小时 ', '時間 ') : '') + m + tr('m', '分', '分')
  }
  function date(i) {
    const month = i < 9 ? 11 : 12
    const d = i < 9 ? i + 22 : i - 8
    return tr((month === 11 ? 'Nov ' : 'Dec ') + d, month + '月' + d + '日', month + '月' + d + '日')
  }
  const clock = i => String(7 + Math.floor(i / 6)).padStart(2,'0') + ':' + (i % 6) + '0'


  // Original 128px PNG entries (ic07) from the signed Mac apps. OpenAI's
  // ChatGPT uses electron.icns, Google's Antigravity icon.icns and Gemini AppIcon.icns.
  // These include the icon plate and shadow, unlike the monochrome usage marks.
  const apps = ['ChatGPT', 'Antigravity', 'Gemini']
  function artwork(src, cls) {
    const image = node('img', '', cls)
    image.src = 'assets/' + src
    image.alt = ''
    image.draggable = false
    return image
  }
  const appIcon = i => artwork('apps/' + apps[i] + '.png', 'cp-app-icon')
  function desktopTimeSummary() {
    const values = days[29]
    return {
      apps: apps.map((name,i) => ({icon: appIcon(i), name, duration: duration(values[i])})),
      total: duration(total(values)), switches: total(values.slice(3))
    }
  }

  function statistics(ui, body, state) {
    const plot = block('plot')
    const detail = card()
    const suggestion = block('tip')
    const periods = [t('Last 5 Hours','最近 5 小时','過去5時間'), t('Last 7 Days','最近 7 天','過去7日間'), t('Last 30 Days','最近 30 天','過去30日間')]
    const range = picker(t('Period','时间范围','期間'), [t('5 hours','5 小时','5時間'), t('7 days','7 天','7日'), t('30 days','30 天','30日')], state.range, i => {
      state.range = i
      state.bar = null
      draw()
    }, 'range')
    const metrics = block('metrics')
    const names = block('apps')
    const caption = row()
    detail.append(caption, names)
    body.append(card(block('chart-head', metrics, range), plot), detail, suggestion)
    function draw() {
      const hours = state.range === 0
      const week = state.range === 1
      const rows = hours ? intervals : days.slice(week ? -7 : 0)
      const label = hours ? clock : i => date(30 - rows.length + i)
      const whole = sum(rows)
      const peak = Math.max(...rows.map(total))
      const limit = [1,2,5,10,20,30,60,120,180,240,360].find(v => v >= peak)
      const metric = (name, n) => block('metric', small(name), text(duration(n)))
      metrics.replaceChildren(metric(today, total(days[29])), metric(periods[state.range], total(whole)))
      const bars = block('bars')
      plot.classList.toggle('cp-week', week)
      plot.replaceChildren(bars)
      if (!week) {
        const ticks = hours ? [0, 6, 12, 18, 24, 30] : [0, 7, 15, 22, 29]
        const scale = [limit, limit / 2, 0].map(n => text(!n ? '0' : n < 60 ? n + t('m','分','分') : n / 60 + t('h','时','時')))
        plot.append(block('scale', ...scale), block('ticks', ...ticks.map(i => text(label(i)))))
      }
      const dayCount = rows.filter(values => total(values) >= 60).length
      suggestion.hidden = hours || dayCount < 4
      suggestion.replaceChildren(ui.icon('clock'), block('name',
        text(t('On busy days, pause for a few minutes each hour.', '忙碌时，每小时留几分钟休息。', '忙しい日は1時間ごとに数分休みましょう。')),
        small(t('At least an hour of app time on ' + dayCount + ' of the last ' + rows.length + ' days.',
          '最近 ' + rows.length + ' 天中，有 ' + dayCount + ' 天的应用使用时间超过一小时。',
          '過去' + rows.length + '日間のうち' + dayCount + '日は、アプリの使用時間が1時間以上でした。'))))
      const clear = iconButton(ui, 'cross', t('Show full period','查看整个时段','期間全体を表示'), () => {
        bars.children[state.bar]?.focus({preventScroll: true})
        select(null)
      })
      const stamp = i => label(i) + (hours ? ' – ' + clock(i + 1) : '')
      function inspect(i) {
        const active = i !== null
        const values = active ? rows[i] : whole
        const period = active ? stamp(i) : label(0) + ' – ' + label(hours ? rows.length : rows.length - 1)
        const title = line(small(period))
        if (state.bar !== null) title.append(clear)
        caption.replaceChildren(title)
        if (active) caption.append(small(duration(total(values))))
        names.replaceChildren(...apps.map((name,j) => {
          const fraction = total(values) ? 100 * values[j] / total(values) : 0
          const count = rows.filter(v => v[j]).length
          const daysLabel = t(count + (count === 1 ? ' active day' : ' active days'), '活跃 ' + count + ' 天', '利用 ' + count + ' 日')
          const caption = (active || hours ? '' : daysLabel + ' · ') + switches(values[j+3])
          const label = block('name', text(name))
          if (values[j] || values[j+3]) label.append(small(caption))
          else label.classList.add('cp-dim')
          const percent = !values[j] ? '—' : (fraction < 1 ? '<1' : Math.round(fraction)) + '%'
          return block('app', line(appIcon(j), label), text(duration(values[j])), track(fraction, 'var(--cp-' + j + ')'), dim(percent))
        }))
        Array.from(bars.children).forEach((button, j) => button.classList.toggle('cp-muted', active && i !== j))
      }
      function select(i) {
        state.bar = i
        Array.from(bars.children).forEach((button, j) => button.setAttribute('aria-pressed', i === j))
        inspect(i)
      }
      const weekdays = t(['Tue','Wed','Thu','Fri','Sat','Sun','Mon'], ['周二','周三','周四','周五','周六','周日','周一'], ['火','水','木','金','土','日','月'])
      rows.forEach((values, i) => {
        const column = block('column')
        const bar = describe(action('bar', () => select(state.bar === i ? null : i), column),
          stamp(i) + ' · ' + duration(total(values)) + ' · ' + switches(total(values.slice(3))))
        const amount = total(values)
        column.style.height = amount ? amount * 100 / limit + '%' : '2px'
        if (!amount) column.classList.add('cp-empty')
        else apps.forEach((_,j) => {
          const segment = node('i')
          segment.style.height = values[j] * 100 / amount + '%'
          segment.style.background = 'var(--cp-' + j + ')'
          column.append(segment)
        })
        if (week) {
          if (amount) bar.append(text(duration(amount), 'cp-bar-value'))
          bar.append(text(weekdays[i], 'cp-weekday'))
        }
        bar.tabIndex = i === (state.bar ?? 0) ? 0 : -1
        bar.addEventListener('focus', () => {
          for (const member of bars.children) member.tabIndex = member === bar ? 0 : -1
          if (state.bar === null) inspect(i)
        })
        bar.addEventListener('mouseenter', () => { if (state.bar === null) inspect(i) })
        bar.addEventListener('keydown', e => {
          if (e.key === 'Escape') select(null)
          if (!['ArrowLeft','ArrowRight'].includes(e.key)) return
          e.preventDefault()
          const next = (i + (e.key === 'ArrowLeft' ? -1 : 1) + rows.length) % rows.length
          bars.children[next].focus()
          if (state.bar !== null) select(next)
        })
        bars.append(bar)
      })
      bars.addEventListener('mouseleave', () => { if (state.bar === null) inspect(null) })
      bars.addEventListener('focusout', e => { if (!bars.contains(e.relatedTarget) && state.bar === null) inspect(null) })
      select(state.bar)
    }
    draw()
  }

  // These revisions are example changes for the matching demo conversations.
  // No local repository, session or credentials are read.
  const revisions = {
    0: ['f38a21d', 'Atlas/MapStore.swift', '- try replaceMap(tiles)\n+ try verify(tiles)\n+ try replaceMap(tiles)'],
    2: ['6ce84b3', 'Field Notes/Sync.swift', '- try await send(note)\n+ try queue.append(note)\n+ if online { try await flush() }'],
    3: ['ffa04c7', 'Orbit/LaunchView.swift', '- animateLogo()\n  showNextDeparture()'],
    4: ['eb52d46', 'Atlas/Views/Trail.swift', '  chart.draw(profile)\n+ chart.highlight(profile.steepestMile)'],
    5: ['f13ae5a', 'Prism/Colors.swift', '- let secondary = white.opacity(0.48)\n+ let secondary = white.opacity(0.72)'],
    6: ['de82504', 'Studio/Mixer.swift', '- fader.level = 1\n+ fader.level = track.volume'],
    7: ['c7e7cfe', 'Lighthouse/Alerts.swift', '- notify(at: highTide)\n+ notify(at: highTide.addingTimeInterval(-1800))'],
    8: ['efba329', 'Orbit/Board.swift', '- rows = departures\n+ rows = pinnedFirst(departures)']
  }
  function sourcesPanel(ui, event) {
    const {chat} = event
    const open = (target, role) => {
      ui.closePopup()
      ui.openChat(target, role ? {role, term: target[role]} : undefined)
    }
    const link = (label, run) => action('source-link', run, label, arrow(ui))
    const conversation = row(t('Conversation','对话内容','会話'), right(
      link(t('Question','提问','質問'), () => open(chat, 'question')),
      link(t('Reply','回复','回答'), () => open(chat, 'reply'))))
    const content = block('sources',
      row(line(symbol(chat.agent), small(chat.client || chat.agent)), small(ui.timestamp(chat, true))),
      text(chat.reply, 'cp-excerpt'), conversation)
    const pairs = ui.session?.pairs?.get(chat) || [ui.links.get(chat)]
    const reviews = [...pairs].filter(other => other && other.project === chat.project)
    if (reviews.length) {
      const title = t('Independent review','独立复核','独立レビュー')
      const chooser = reviews.length === 1 ? link(reviews[0].agent, () => open(reviews[0])) :
        menu(ui, title, reviews.map(item => item.title), -1, i => open(reviews[i]), '', line(String(reviews.length), arrow(ui, 'down')))
      content.append(row(title, chooser))
    }
    if (chat.project !== ui.standalone) {
      const commits = ui.insights.commits
      const examples = Object.entries(revisions).filter(([index]) => chats[index].project === chat.project).map(([, item]) => item)
      const suggested = revisions[chats.indexOf(chat)] || revisions[chats.indexOf(reviews[0])]
      const section = block('source-change')
      let expanded = false
      function changes() {
        const show = disclosure(action('source-link', () => { expanded = !expanded; changes() },
          commits.get(chat) || t('Link commit','关联提交','コミットをリンク'), arrow(ui, expanded ? 'up' : 'down')), expanded)
        section.replaceChildren(row(t('Git changes','Git 改动','Git の変更'), show))
        if (!expanded) return
        const header = row(small(chat.project))
        if (commits.has(chat)) header.append(action('text', () => { commits.delete(chat); changes() }, t('Unlink','解除关联','リンクを解除')))
        const value = input(t('Commit hash','提交哈希','コミットハッシュ'), commits.get(chat) || suggested?.[0] || '', 'text')
        const preview = block('preview')
        function lookup() {
          const revision = examples.find(item => item[0] === value.value.trim().toLowerCase())
          if (!revision) {
            preview.replaceChildren(small(t('No matching sample commit.', '没有匹配的示例提交。', '一致するサンプルコミットはありません。')))
            return
          }
          const commit = row(bold(revision[1]))
          const title = commits.has(chat) ? t('Replace link','替换关联','リンクを置換') : t('Link commit','关联提交','コミットをリンク')
          if (commits.get(chat) !== revision[0]) commit.append(pill(title, () => {
            commits.set(chat, revision[0])
            changes()
          }))
          preview.replaceChildren(commit, node('pre', revision[2]))
        }
        const view = pill(t('View changes','查看改动','変更を表示'), lookup)
        value.addEventListener('keydown', e => { if (e.key === 'Enter') lookup() })
        value.addEventListener('input', () => { preview.replaceChildren() })
        section.append(header, line(value, view), small(sample + ' · ' + examples.map(item => item[0]).join(' / ')), preview)
        if (commits.has(chat)) lookup()
      }
      changes()
      content.append(section)
    }
    sheet(ui, t('Sources and changes','来源与改动','参照元と変更'), content, 504, 452)
  }

  const weekLabel = date(23) + ' – ' + date(29)
  const timelineFilters = [t('All events','全部动态','すべてのイベント'), t('Sessions','会话','セッション'), t('Handoffs','跨 Agent 协作','エージェント連携'), network]
  const localTime = time => {
    const [hour, minute] = time.split(':')
    return locale === 'en' ? (Number(hour) % 12 || 12) + ':' + minute + (hour < 12 ? ' AM' : ' PM') : time
  }
  function entries(ui) {
    return ui.chats().filter(chat => chat.days < 7).map(chat => {
      const linked = ui.links.get(chat)
      const from = linked && chat.agent === 'Antigravity' ? linked.agent : null
      return {chat, from, day: chat.days, stamp: chat.time, time: localTime(chat.time)}
    }).sort((a,b) => a.day - b.day || b.stamp.localeCompare(a.stamp))
  }

  function weekly(ui, state, list, tools, events, projects) {
    const groups = projects.filter(p => !state.project || p === state.project).map(project => ({
      project, items: events.filter(e => e.chat.project === project)
    }))
    function markdown(links, button) {
      const escape = value => value.replace(/[\\*_{}\[\]<>#!|~]/g, '\\$&')
      const lines = ['# ' + insightTabs[2] + ' · ' + weekLabel]
      for (const {project, items} of groups) {
        lines.push('', '## ' + escape(project))
        for (const {chat} of items) {
          const link = links ? ' [' + chat.agent + '](' + ui.chatURL(chat) + ')' : ''
          lines.push('- ' + escape(chat.reply) + link)
        }
      }
      ui.copy(lines.join('\n'), button)
    }
    const copyLabel = t('Copy weekly review as Markdown','以 Markdown 格式复制周报','週間レポートを Markdown でコピー')
    const copy = iconButton(ui, 'copy-icon', copyLabel, () => markdown(false, copy))
    const options = [t('Copy as Markdown','复制为 Markdown','Markdown でコピー'), t('Copy with session links','复制并附上会话链接','セッションリンク付きでコピー')]
    const variants = menu(ui, copyLabel, options, -1, i => markdown(i === 1, copy), 'cp-copy-menu', arrow(ui, 'down'))
    if (groups.length) tools.append(block('copy', copy, variants))
    else list.append(dim(t('No completed work in the last 7 days.', '近 7 天暂无已完成的工作。', '直近 7 日間に完了した作業はありません。')))
    for (const {project, items} of groups) {
      const heading = line(ui.icon(project === ui.standalone ? 'bubbles' : 'folder'), text(project))
      const group = block('outcomes', heading)
      items.forEach(event => {
        const item = action('outcome', () => sourcesPanel(ui, event), text(event.chat.reply))
        item.title = [event.chat.agent, event.chat.title, date(29 - event.day)].join(' · ')
        group.append(item)
      })
      if (items.length > 3) {
        const extra = action('more', () => toggle(extra.getAttribute('aria-expanded') !== 'true'))
        function toggle(open) {
          disclosure(extra, open).replaceChildren(open ? collapse : more(items.length - 3), arrow(ui, open ? 'up' : 'down'))
          Array.from(group.children).slice(4, 1 + items.length).forEach(item => { item.hidden = !open })
        }
        toggle(false)
        group.append(extra)
      }
      list.append(group)
    }
  }

  function timeline(ui, state, list, events) {
    const entries = events.filter(e => !state.project || state.project === e.chat.project)
      .filter(e => !state.filter || state.filter === 1 || (state.filter === 2 && e.from))
    if (!state.project && (!state.filter || state.filter === 3)) {
      const [server] = networkState(ui).servers
      const net = (day, stamp, tab, title, summary) => entries.push({day, stamp, time: localTime(stamp), tab, title, summary})
      net(0, '11:03', 1, httpsTitle, t('Google · Slow start · TLS','Google · 首次响应慢 · TLS','Google · 初回応答の遅延 · TLS'))
      if (server) net(0, '09:42', 2, 'VPS · ' + server.name, pingLoss + ' ' + server.loss + '%')
      net(1, '16:34', 1, t('Slower under load','负载下响应变慢','負荷時に遅延'), t('Upload','上传','アップロード'))
      net(3, '16:41', 0, t('VPN route','VPN 线路','VPN 経路'), t('Restored','已恢复','復元済み'))
    }
    entries.sort((a, b) => b.stamp.localeCompare(a.stamp))
    for (let day = 0; day < 7; day++) {
      if (state.day && state.day !== day + 1) continue
      const items = entries.filter(e => e.day === day)
      if (!items.length) continue
      const rows = block('moments')
      const expand = action('day', () => {
        rows.hidden = !rows.hidden
        disclosure(expand, !rows.hidden)
      }, day ? date(29 - day) : today, arrow(ui, 'down'))
      list.append(disclosure(expand, true), rows)
      for (const {chat, from, tab, title, summary, time} of items) {
        const meta = line()
        if (chat) {
          if (from) meta.append(symbol(from), ui.icon('arrow'))
          meta.append(symbol(chat.agent), chat.project)
          meta.setAttribute('aria-label', (from ? from + ' → ' : '') + chat.agent + ' · ' + chat.project)
        } else meta.append(ui.icon('globe'), network)
        const content = block('moment-copy', bold(chat?.title || title), dim(chat?.reply || summary), meta)
        rows.append(action('moment', () => {
          if (chat) ui.openChat(chat, {role:'reply', term:chat.reply})
          else ui.navigate('network', undefined, tab)
        }, small(time), node('i'), content))
      }
    }
    if (!list.children.length) list.append(dim(state.day ?
      t('No activity recorded for this day.','当天没有活动记录。','この日の記録はありません。') :
      t('No events match this filter.','没有符合筛选条件的事件。','条件に一致するイベントはありません。')))
  }

  function workHistory(ui, body, state, redraw) {
    const events = entries(ui)
    const projects = [...new Set(events.map(e => e.chat.project))]
    projects.sort((a,b) => Number(a === ui.standalone) - Number(b === ui.standalone))
    if (!projects.includes(state.project)) state.project = null
    const all = t('All projects','所有项目','すべてのプロジェクト')
    const filter = menu(ui, all, [all, ...projects], projects.indexOf(state.project) + 1, i => {
      state.project = projects[i - 1] || null
      if (state.project && state.filter === 3) state.filter = 0
      redraw()
    })
    const tools = right(filter)
    const list = block('events')
    let title
    if (state.tab === 1) {
      const days = [t('Last 7 Days','最近 7 天','過去7日間'), today, ...[28,27,26,25,24,23].map(date)]
      title = menu(ui, insightTabs[1], days, state.day, i => { state.day = i; redraw() }, 'cp-date',
        line(text(state.day ? date(30 - state.day) : weekLabel), arrow(ui, 'down')))
      const filters = state.project ? timelineFilters.slice(0,3) : timelineFilters
      if (state.filter >= filters.length) state.filter = 0
      tools.append(menu(ui, filters[0], filters, state.filter, i => { state.filter = i; redraw() }))
      timeline(ui, state, list, events)
    } else {
      title = line(bold(t('Completed work','本周成果','今週の成果')), small(weekLabel))
      weekly(ui, state, list, tools, events, projects)
    }
    body.append(block('card cp-history', block('filters', title, tools), list))
  }

  function renderInsights(ui, tab) {
    const state = ui.insights
    if (!state.commits) Object.assign(state, {tab: 0, range: 2, bar: null, day: 0, project: null, filter: 0, commits: new Map()})
    const available = [0,1,2]
    if (Number.isInteger(tab)) {
      state.tab = tab
      state.project = null
      if (tab === 1) state.day = state.filter = 0
    }
    if (!available.includes(state.tab)) state.tab = 1
    page(ui, state, insights, 'history', insightTabs, available, (body, redraw) => {
      if (state.tab === 0) statistics(ui, body, state)
      else workHistory(ui, body, state, redraw)
    })
  }


  const modes = [t('Rule','规则','ルール'), t('Global','全局','グローバル'), t('Direct','直连','直接')]
  const automatic = t('Automatic','自动','自動')
  const systemProxy = t('System proxy','系统代理','システムプロキシ')
  const connections = t('Connections','连接','接続')
  const httpsTitle = t('HTTPS response time','HTTPS 响应时间','HTTPS 応答時間')
  const pingLoss = t('Ping loss','Ping 丢包率','Ping 損失率')
  const downLabel = t('Download','下载','ダウンロード')
  const upLabel = t('Upload','上传','アップロード')
  const routeLabel = t('Route','线路','経路')
  const nameLabel = t('Name','名称','名前')
  const demoNote = t('This changes only the sample data in this window.', '仅更改这个窗口中的演示数据。', 'このウインドウ内のサンプルデータのみ変更されます。')
  const nodeNames = ['Tokyo','Seoul','Singapore','Frankfurt','Osaka','Amsterdam','Seattle','Sydney','London','Toronto','Paris','Stockholm']
  const nodeTimes = [32,47,79,185,39,178,122,132,190,161,202,224]
  const measurements = ['11:48','11:31','10:14']
  const groups = [t('Regional','地区','地域別'), t('Streaming','流媒体','ストリーミング'), t('Development','开发','開発')]
  const places = [
    [t('Amsterdam, Netherlands','荷兰 · 阿姆斯特丹','オランダ · アムステルダム'), t('Netherlands','荷兰','オランダ'), '192.0.2.48','AS64496'],
    [t('Tokyo, Japan','日本 · 东京','日本 · 東京'), t('Japan','日本','日本'), '198.51.100.26','AS64497']
  ]
  const baseRules = [
    'DOMAIN-SUFFIX,example.org,DIRECT', 'DOMAIN,cdn.example.net,Streaming',
    'DOMAIN-SUFFIX,github.com,Development', 'DOMAIN-SUFFIX,githubusercontent.com,Development',
    'DOMAIN-SUFFIX,youtube.com,Streaming', 'DOMAIN-SUFFIX,googlevideo.com,Streaming',
    'DOMAIN-SUFFIX,example.net,Regional', 'DOMAIN-SUFFIX,local,DIRECT',
    'IP-CIDR,10.0.0.0/8,DIRECT,no-resolve', 'IP-CIDR,192.168.0.0/16,DIRECT,no-resolve', ...Array.from({length:256}, (_, i) => 'IP-CIDR,100.64.' + i + '.0/24,DIRECT,no-resolve'),
    'MATCH,Regional'
  ]
  const profile = (name, quota, count) => ({
    name, quota, count, mode: 0, group: 0, picks: [null,null,null], delays: new Map(), priority: [], usage: 0
  })
  function server(name, index) {
    return {name, index, host: '192.0.2.' + (40 + index), loss: index % 2 ? 0 : 4, focus: 0, reading: 0}
  }
  function networkState(ui) {
    const state = ui.network
    if (!state.profiles) {
      Object.assign(state, {
        tab: 0, core: false, system: false, tun: false, profile: 0, expanded: false, query: '',
        profiles: [profile(t('Subscription','订阅','サブスクリプション'), 94, 34), profile('Atlas', 72, 12)],
        servers: [server('Atlas', 0), server('Cirrus', 1)], address: 0, reading: 0,
        load: 0, issues: false, target: 0, compare: false, auto: false, diagnostic: false
      })
    }
    return state
  }
  function desktopNetworkSummary(ui) {
    const state = networkState(ui)
    const current = state.profiles[state.profile]
    const proxy = [state.system && systemProxy, state.tun && 'TUN'].filter(Boolean).join(' + ') ||
      (state.core ? t('Running','运行中','実行中') : t('Stopped','已停止','停止中'))
    const [vps] = state.servers
    return {
      profile: current?.name || '', proxy, ip: places[state.address][2], location: places[state.address][0],
      vps: vps?.name || '', loss: vps ? vps.loss + '%' : ''
    }
  }
  const remaining = p => p.quota - p.usage
  const usageText = p => t(remaining(p) + ' GiB left','剩余 ' + remaining(p) + ' GiB','残り ' + remaining(p) + ' GiB')
  function usageRing(p) {
    const icon = block('ring', text(remaining(p) + '%'))
    icon.style.setProperty('--cp-quota', remaining(p) + '%')
    return icon
  }
  function serverOptions(ui, title, edit, del) {
    return menu(ui, title, [t('Edit','编辑','編集'), remove], -1, i => i === 0 ? edit() : del(), 'cp-options', glyph('dots'))
  }
  function samplePicker(ui, title, selected, draw, times = measurements) {
    return menu(ui, title, times.map(time => sample + ' · ' + localTime(time)), selected, draw, 'cp-sample',
      selected < 0 ? line(text(sample), arrow(ui,'down')) : null)
  }
  function nodeName(i) {
    return nodeNames[i % nodeNames.length] + (i >= nodeNames.length ? ' · ' + (1 + Math.floor(i / nodeNames.length)) : '')
  }
  const nodeTime = i => nodeTimes[i % nodeTimes.length] + Math.floor(i / nodeNames.length) * 8
  const groupNodes = p => Array.from({length:p.count}, (_, i) => i).filter(i => !p.group || i % 3 !== p.group - 1)
  const choice = p => p.picks[p.group]
  const routeIndex = p => choice(p) ?? groupNodes(p)[0]
  const via = p => p.mode === 2 ? modes[2] : nodeName(routeIndex(p))
  const radio = (ui, selected) => block('radio', ...(selected ? [ui.icon('check')] : []))
  function resetNodes(state) {
    state.expanded = state.compare = state.auto = false
    state.query = ''
    state.candidate = state.undo = null
  }
  function nodeList(ui, state, p, redraw) {
    const nodes = groupNodes(p)
    const selected = choice(p)
    const title = t('Nodes','节点','ノード')
    const policy = t('Routing policy','选择策略','選択ポリシー')
    const tools = right(menu(ui, t('Policy group','策略组','ポリシーグループ'), groups, p.group, i => {
      p.group = i
      resetNodes(state)
      redraw()
    }))
    const measured = nodes.every(i => p.delays.has(i))
    const all = pill(measured ? t('Hide results','隐藏结果','結果を隠す') : t('Test all nodes','批量测延迟','遅延を一括測定'), () => {
      for (const i of nodes) {
        if (measured) p.delays.delete(i)
        else p.delays.set(i, nodeTime(i))
      }
      state.expanded = !measured
      state.query = ''
      redraw()
    })
    all.title = t('Show sample latency for all nodes.', '查看所有节点的延迟示例。', '全ノードの遅延のサンプルを表示します。')
    tools.append(all)
    const heading = row(line(glyph('nodes'), bold(title), small(String(nodes.length))), tools)
    const selections = [automatic, ...nodes.map(nodeName)]
    const pick = index => {
      p.picks[p.group] = index
      state.undo = null
      state.compare = state.auto = false
      redraw()
    }
    const policyMenu = menu(ui, policy, selections, nodes.indexOf(selected) + 1, i => pick(nodes[i - 1] ?? null))
    const list = block('nodes')
    const card = block('card cp-node-card', heading, row(line(glyph('route'), policy), policyMenu))
    if (p.delays.size) card.append(small(sample + ' · ' + localTime('11:48')))
    const expanded = state.expanded && nodes.length > 6
    if (expanded) {
      const query = input(t('Filter nodes','搜索节点','ノードを検索'), state.query)
      query.addEventListener('input', () => { state.query = query.value; rows() })
      card.append(query)
    }
    function rows() {
      let visible = nodes
      if (expanded) visible = nodes.filter(i => nodeName(i).toLowerCase().includes(state.query.trim().toLowerCase()))
      else if (nodes.length > 6) {
        visible = nodes.slice(0,5)
        if (selected !== null && !visible.includes(selected)) visible = [selected, ...visible.slice(0,4)]
      }
      list.replaceChildren(...visible.map(i => {
        const pickNode = action('pick-node', () => pick(i), radio(ui, selected === i), text(nodeName(i)))
        pickNode.setAttribute('aria-pressed', selected === i)
        const latency = p.delays.get(i)
        const test = action('delay', () => {
          if (latency) p.delays.delete(i)
          else p.delays.set(i, nodeTime(i))
          redraw()
        }, ...(latency ? [node('i','','cp-dot'), text(latency + ' ms')] : [glyph('wave')]))
        describe(test, (latency ? sample + ' · ' + latency + ' ms' : t('Test latency','测延迟','遅延を測定') + ' · ' + sample) + ' · ' + nodeName(i))
        return line(pickNode, test)
      }))
      if (!visible.length) list.append(dim(noMatches))
    }
    rows()
    card.append(list)
    if (nodes.length > 6) card.append(disclosure(action('more cp-expand', () => {
      state.expanded = !expanded
      state.query = ''
      redraw()
    }, arrow(ui, expanded ? 'up' : 'down'), expanded ? collapse : more(nodes.length - 5)), expanded))
    return card
  }

  const connectionRows = p => [
    ['Codex','api.example.net','Regional','7.4 MB','4m 21s'],
    ['Antigravity','workspace.example.org','Development','3.6 MB','2m 08s'],
    ['Atlas','tiles.example.org','DIRECT','1.2 MB','1m 12s'],
    ['GitHub','github.com','Development','0.9 MB','28s']
  ].map(([app, host, rule, bytes, duration]) => {
    const direct = p.mode === 2 || (p.mode === 0 && rule === 'DIRECT')
    return {app, host, rule: p.mode ? modes[p.mode] : rule, bytes, duration, direct, route: direct ? modes[2] : via(p)}
  })
  function connectionSheet(ui, p) {
    const query = input(t('Search apps, destinations or rules','搜索应用、目标地址或规则','アプリ、接続先、ルールを検索'))
    const data = connectionRows(p)
    const table = block('connections')
    const count = small('')
    let filter = 0
    const scope = picker(connections, [t('All','全部','すべて'), networkTabs[0], modes[2]], 0, i => { filter = i; draw() }, 'modes')
    function draw() {
      const match = query.value.trim().toLowerCase()
      const rows = data.filter(item => (!filter || filter === (item.direct ? 2 : 1)) &&
        [item.app,item.host,item.rule,item.route].some(field => field.toLowerCase().includes(match)))
      count.textContent = rows.length + '/' + data.length
      table.replaceChildren(block('connection', small(t('Destination','目标地址','接続先')), small(routeLabel),
        small(t('Matched rule','命中规则','適用ルール')), small(t('Duration','持续时间','経過時間'))))
      for (const item of rows) {
        table.append(block('connection', block('name', text(item.host), small(item.app + ' · ' + item.bytes)),
          text(item.route), dim(item.rule), dim(item.duration)))
      }
      if (!rows.length) table.append(dim(noMatches))
    }
    draw()
    query.addEventListener('input', draw)
    sheet(ui, connections, block('stack', row(small(sample + ' · ' + localTime('11:48')), count), row(query, scope), table), 712, 408)
  }

  function diagnostics(ui, state, p, redraw) {
    const heading = action('diagnostic', () => { state.diagnostic = !state.diagnostic; redraw() },
      glyph('bars'), bold(t('Network diagnostics','网络诊断','ネットワーク診断')), right(arrow(ui, state.diagnostic ? 'up' : 'down')))
    const panel = block('card cp-diagnostics', disclosure(heading, state.diagnostic))
    if (!state.diagnostic) return panel
    const applications = connectionRows(p)
    const active = applications.filter(item => !item.direct)
    panel.append(row(bold(t('App traffic','应用流量','アプリの通信')), pill(connections + '  ' + applications.length, () => connectionSheet(ui, p))))
    if (!active.length) {
      panel.append(dim(t('No apps using proxy routes.','此刻没有识别到使用代理的应用。','プロキシ経由のアプリは検出されていません。')))
      return panel
    }
    panel.append(row(line(node('i','','cp-dot'), via(p)), small(sample)), ...active.map(item => row(item.app, dim(item.bytes))))
    const current = routeIndex(p)
    const choices = groupNodes(p).filter(i => i !== current).sort((a, b) => nodeTime(a) - nodeTime(b))
    const index = choices.includes(state.candidate) ? choices.indexOf(state.candidate) + 1 : 0
    const candidate = choices[Math.max(0,index - 1)]
    const title = t('Auto-switch to a faster route','自动切换到更快的线路','より速い経路に自動で切り替える')
    const compare = t('Compare nodes','对比节点','ノードを比較')
    const group = t('Policy group','策略组','ポリシーグループ')
    const alternative = t('Compare with','候选线路','比較する経路')
    const targets = ['ChatGPT','GitHub','Google']
    function switchTo(i) {
      state.undo = {group: p.group, node: choice(p)}
      p.picks[p.group] = i
      state.compare = false
      state.candidate = null
      redraw()
    }
    const automaticControl = ui.toggle(title, state.auto, enabled => {
      state.auto = enabled
      if (enabled && nodeTime(choices[0]) < nodeTime(current)) switchTo(choices[0])
      else { state.compare = enabled; redraw() }
    })
    panel.append(block('rule'), row(line(automaticControl, title), pill(compare, () => { state.compare = !state.compare; redraw() })),
      row(line(small(group), menu(ui, group, groups, p.group, i => { p.group = i; resetNodes(state); redraw() })),
        line(small(alternative), menu(ui, alternative, [automatic, ...choices.map(nodeName)], index, i => {
          state.candidate = choices[i - 1] ?? null
          state.compare = false
          redraw()
        }))))
    if (state.compare) {
      const target = menu(ui, t('Site','站点','サイト'), targets, state.target, i => { state.target = i; redraw() })
      panel.append(block('comparison', small(sample), target, dim('Cloudflare')))
      for (const node of [current, candidate]) panel.append(block('comparison',
        text(nodeName(node)), text(nodeTime(node) + [16,6,0][state.target] + ' ms'), text(nodeTime(node) + 5 + ' ms')))
      const gain = nodeTime(current) - nodeTime(candidate)
      if (gain > 0) {
        const switchLabel = t('Switch route','切换路线','経路を切り替え')
        panel.append(row(small(t(gain + ' ms faster', '快 ' + gain + ' ms', gain + ' ms 高速')),
          pill(switchLabel + '…', () => confirmLocal(ui, switchLabel, nodeName(current) + ' → ' + nodeName(candidate) + '\n' + demoNote,
            switchLabel, () => switchTo(candidate)))))
      } else panel.append(small(t('Keep the current route.', '保留当前路线。', '現在の経路を維持します。')))
    }
    if (state.undo?.group === p.group) {
      panel.append(row(small(groups[p.group] + ' → ' + (state.undo.node === null ? automatic : nodeName(state.undo.node))),
        pill(state.auto ? t('Stop and undo','停止并撤销','停止して元に戻す') : t('Undo','撤销','取り消す'), () => {
          p.picks[p.group] = state.undo.node
          state.undo = null
          state.compare = state.auto = false
          redraw()
        })))
    }
    return panel
  }
  function chooseProfile(state, i) {
    state.profile = i
    resetNodes(state)
  }
  function proxyTrafficDetails(ui, samples) {
    const day = samples.at(-1)
    const wkDown = samples.reduce((a, r) => a + r[0], 0)
    const wkUp = samples.reduce((a, r) => a + r[1], 0)
    const fmt = val => (val >= 1 ? val.toFixed(2) + ' GiB' : Math.round(val * 1024) + ' MiB')
    const grid = block('traffic-grid',
      text(''), text(today, 'cp-traffic-hdr'), text(t('Last 7 Days', '最近 7 天', '過去7日間'), 'cp-traffic-hdr'),
      text(downLabel, 'cp-traffic-down'), text(fmt(day[0])), text(fmt(wkDown)),
      text(upLabel, 'cp-traffic-up'), text(fmt(day[1])), text(fmt(wkUp)),
      block('traffic-div'),
      text(t('Total transferred', '合计', '合計'), 'cp-traffic-total'),
      text(fmt(day[0] + day[1]), 'cp-traffic-total'), text(fmt(wkDown + wkUp), 'cp-traffic-total')
    )
    const note = small(t(
      'Days start at local midnight. A server may count traffic again when forwarding it. 1 GiB ≈ 1.074 GB.',
      '按本地午夜分日。服务器转发时可能再次计费。1 GiB ≈ 1.074 GB。',
      '日付は現地の午前0時で切り替わります。転送時にサーバー側でも計上される場合があります。1 GiB ≈ 1.074 GB。'
    ))
    sheet(ui, t('Profile traffic on this Mac', '本机当前配置流量', 'このMacのプロファイル別通信量'),
      block('stack', grid, note), 408, 258)
  }
  const traffic7d = [
    [1.12, 0.24], [0.86, 0.18], [1.64, 0.41], [0.95, 0.22], [1.48, 0.36], [1.89, 0.44], [0.75, 0.20]
  ]
  const fmtGiB = val => (val >= 1 ? val.toFixed(2) + ' GiB' : Math.round(val * 1024) + ' MiB')
  const fmtRate = kb => kb >= 1024 ? (kb / 1024).toFixed(1) + ' MB/s' : kb.toFixed(1) + ' KB/s'
  const baseDown = [280, 420, 960, 1840, 1120, 460, 320, 880, 2160, 3420, 2890, 3040, 2610, 1280, 410, 190, 140, 220, 920, 2480, 4820, 6240, 4610, 2940, 1620, 940, 1380, 1120, 684]
  const baseUp = [120, 180, 260, 340, 510, 420, 290, 190, 140, 110, 190, 460, 880, 1240, 960, 620, 310, 480, 740, 520, 340, 220, 180, 260, 310, 220, 190, 240, 258]

  function trafficCard(ui, state, redraw) {
    const weekly = Boolean(state.trafficWeekly)
    const modeSwitch = block('traffic-modes',
      ...[[false, t('5 min', '5 分钟', '5分')], [true, t('7 days', '7 天', '7日')]].map(([isWeek, label]) => {
        const btn = action('traffic-mode', () => {
          if (weekly === isWeek) return
          state.trafficWeekly = isWeek
          redraw()
        }, label)
        btn.setAttribute('aria-pressed', String(weekly === isWeek))
        return btn
      }))
    const head = row(line(glyph('wave'), bold(t('Network traffic', '网络流量', 'ネットワーク通信量'))), modeSwitch)
    const card = block('card cp-traffic-card', head)
    if (weekly) {
      const totals = traffic7d.map(r => r[0] + r[1])
      const peak = Math.max(...totals)
      const wkDown = traffic7d.reduce((a, r) => a + r[0], 0)
      const wkUp = traffic7d.reduce((a, r) => a + r[1], 0)
      const sumRow = block('traffic-legend',
        line(small(t('Last 7 Days', '最近 7 天', '過去7日間')), bold(fmtGiB(wkDown + wkUp))),
        line(text('↓ ' + fmtGiB(wkDown), 'cp-traffic-down'), text('↑ ' + fmtGiB(wkUp), 'cp-traffic-up')))
      const cols = block('traffic-week-bars')
      const weekdays = t(['Wed','Thu','Fri','Sat','Sun','Mon','Today'], ['周三','周四','周五','周六','周日','周一','今天'], ['水','木','金','土','日','月','今日'])
      traffic7d.forEach((pair, i) => {
        const val = pair[0] + pair[1]
        const bar = node('i', '', 'cp-traffic-week-bar')
        bar.style.height = Math.max(12, Math.round(62 * val / peak)) + 'px'
        const col = block('traffic-week-col' + (i === 6 ? ' is-today' : ''), small(fmtGiB(val)), bar, text(weekdays[i]))
        col.title = date(23 + i) + ' · ↓ ' + fmtGiB(pair[0]) + ' / ↑ ' + fmtGiB(pair[1])
        cols.append(col)
      })
      card.append(sumRow, cols)
      return card
    }
    const down = (state.liveDown ??= baseDown.slice())
    const up = (state.liveUp ??= baseUp.slice())
    const maxRate = 8192
    const w = 520, h = 98
    const ns = 'http://www.w3.org/2000/svg'
    const mk = (tag, attrs) => {
      const el = document.createElementNS(ns, tag)
      for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v)
      return el
    }
    const pts = arr => arr.map((v, i) => [(i / (arr.length - 1)) * (w - 6) + 3, h - 4 - (Math.min(maxRate, v) / maxRate) * (h - 8)])
    const curve = arr => {
      const p = pts(arr)
      return p.reduce((d, pt, i) => {
        if (!i) return 'M' + pt[0].toFixed(1) + ',' + pt[1].toFixed(1)
        const prev = p[i - 1], mx = ((prev[0] + pt[0]) / 2).toFixed(1)
        return d + ' C' + mx + ',' + prev[1].toFixed(1) + ' ' + mx + ',' + pt[1].toFixed(1) + ' ' + pt[0].toFixed(1) + ',' + pt[1].toFixed(1)
      }, '')
    }
    const gradId = 'cp-tgrad-' + Math.random().toString(36).slice(2, 7)
    const defs = mk('defs', {})
    const gDown = mk('linearGradient', { id: gradId + '-d', x1: 0, y1: 0, x2: 0, y2: 1 })
    gDown.append(mk('stop', { offset: '0%', 'stop-color': 'var(--cp-dl)', 'stop-opacity': '0.18' }),
      mk('stop', { offset: '100%', 'stop-color': 'var(--cp-dl)', 'stop-opacity': '0.01' }))
    const gUp = mk('linearGradient', { id: gradId + '-u', x1: 0, y1: 0, x2: 0, y2: 1 })
    gUp.append(mk('stop', { offset: '0%', 'stop-color': 'var(--cp-ul)', 'stop-opacity': '0.16' }),
      mk('stop', { offset: '100%', 'stop-color': 'var(--cp-ul)', 'stop-opacity': '0.01' }))
    defs.append(gDown, gUp)
    const svg = mk('svg', { viewBox: '0 0 ' + w + ' ' + h, preserveAspectRatio: 'none', class: 'cp-traffic-svg', 'aria-hidden': 'true' })
    svg.append(defs)
    for (const y of [4, h / 2, h - 4]) {
      svg.append(mk('line', { x1: 0, x2: w, y1: y, y2: y, stroke: 'var(--ui-ink)', 'stroke-opacity': 0.12, 'stroke-width': 0.75, 'stroke-dasharray': y === h - 4 ? '' : '3 4' }))
    }
    const dArea = mk('path', { fill: 'url(#' + gradId + '-d)', stroke: 'none' })
    const dLine = mk('path', { fill: 'none', stroke: 'var(--cp-dl)', 'stroke-width': 1.7, 'stroke-linecap': 'round' })
    const uArea = mk('path', { fill: 'url(#' + gradId + '-u)', stroke: 'none' })
    const uLine = mk('path', { fill: 'none', stroke: 'var(--cp-ul)', 'stroke-width': 1.6, 'stroke-linecap': 'round' })
    const dDot = mk('circle', { r: 3.2, fill: 'var(--cp-dl)', stroke: 'none' })
    const uDot = mk('circle', { r: 3.2, fill: 'var(--cp-ul)', stroke: 'none' })
    const guide = mk('line', { x1: 0, x2: 0, y1: 4, y2: h - 4, stroke: 'var(--ui-ink)', 'stroke-opacity': 0.32, 'stroke-width': 1, visibility: 'hidden' })
    svg.append(dArea, uArea, dLine, uLine, dDot, uDot, guide)
    const liveDownText = text('↓ ' + fmtRate(down.at(-1)), 'cp-traffic-down')
    const liveUpText = text('↑ ' + fmtRate(up.at(-1)), 'cp-traffic-up')
    function paint() {
      const dc = curve(down), uc = curve(up)
      const dp = pts(down).at(-1), upPt = pts(up).at(-1)
      dLine.setAttribute('d', dc)
      dArea.setAttribute('d', dc + ' L' + dp[0].toFixed(1) + ',' + (h - 4) + ' L3,' + (h - 4) + ' Z')
      uLine.setAttribute('d', uc)
      uArea.setAttribute('d', uc + ' L' + upPt[0].toFixed(1) + ',' + (h - 4) + ' L3,' + (h - 4) + ' Z')
      dDot.setAttribute('cx', dp[0].toFixed(1)); dDot.setAttribute('cy', dp[1].toFixed(1))
      uDot.setAttribute('cx', upPt[0].toFixed(1)); uDot.setAttribute('cy', upPt[1].toFixed(1))
      liveDownText.textContent = '↓ ' + fmtRate(down.at(-1))
      liveUpText.textContent = '↑ ' + fmtRate(up.at(-1))
    }
    paint()
    const tip = block('traffic-hover')
    tip.hidden = true
    svg.addEventListener('pointermove', e => {
      const rect = svg.getBoundingClientRect()
      const idx = Math.max(0, Math.min(down.length - 1, Math.round((e.clientX - rect.left) / rect.width * (down.length - 1))))
      const xPos = (idx / (down.length - 1)) * (w - 6) + 3
      guide.setAttribute('x1', xPos); guide.setAttribute('x2', xPos); guide.setAttribute('visibility', 'visible')
      const secsAgo = (down.length - 1 - idx) * 10
      tip.replaceChildren(text('-' + secsAgo + 's'), text('↓ ' + fmtRate(down[idx]), 'cp-traffic-down'), text('↑ ' + fmtRate(up[idx]), 'cp-traffic-up'))
      tip.hidden = false
      tip.style.left = Math.max(0, Math.min(rect.width / ui.scale - tip.offsetWidth, (e.clientX - rect.left) / ui.scale - tip.offsetWidth / 2)) + 'px'
    })
    svg.addEventListener('pointerleave', () => { guide.setAttribute('visibility', 'hidden'); tip.hidden = true })
    if (state.core && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
      const timer = setInterval(() => {
        if (!svg.isConnected) return clearInterval(timer)
        const nextD = Math.max(120, Math.min(7600, down.at(-1) * 0.72 + (Math.random() * 1400 + 250) * 0.28 + (Math.random() - 0.5) * 600))
        const nextU = Math.max(60, Math.min(3400, up.at(-1) * 0.75 + (Math.random() * 520 + 120) * 0.25 + (Math.random() - 0.5) * 240))
        down.push(nextD); down.shift()
        up.push(nextU); up.shift()
        paint()
      }, 1000)
      const prevCleanup = ui.cleanup
      ui.cleanup = () => { clearInterval(timer); prevCleanup?.() }
    }
    const chartBox = block('traffic-svg-wrap', svg, block('traffic-axis', text('8 MB/s'), text('0')), tip)
    const legend = block('traffic-legend',
      line(small(t('Live speed', '实时速率', '通信速度')), liveDownText, liveUpText),
      line(small(t('Since startup', '启动后累计', '起動後の合計')),
        text('↓ 910.2 MiB', 'cp-traffic-down'), text('↑ 194.1 MiB', 'cp-traffic-up')))
    card.append(chartBox, legend)
    return card
  }

  function proxy(ui, state, body, redraw, change) {
    const p = state.profiles[state.profile]
    if (!p) {
      body.append(card(row(bold(t('No profiles yet','暂无配置','プロファイルがありません')),
        pill(t('Add profile','添加配置','プロファイルを追加'), () => change(3)))))
      return
    }
    const names = state.profiles.map(item => item.name)
    names.push(t('Manage profiles','管理配置','プロファイルを管理') + ' · ' + state.profiles.length,
      networkTabs[4] + ' · ' + (baseRules.length + p.priority.length))
    const choose = menu(ui, networkTabs[3], names, state.profile, i => {
      if (i === state.profiles.length) return change(3)
      if (i === state.profiles.length + 1) return change(4)
      chooseProfile(state, i)
      redraw()
    }, 'cp-profile-name')
    const status = state.core ? null : line(node('i', '', 'cp-dot cp-stopped'), small(t('Stopped', '已停止', '停止中')))
    const usage = iconButton(ui, 'refresh', t('Refresh usage','刷新用量','使用量を更新') + ' · ' + sample, () => {
      p.usage = (p.usage + 1) % 3
      redraw()
    })
    // Match ProxyDashboard.swift: profile header with refresh flush right, then balance + traffic side-by-side (no divider/footer).
    const cardHead = row(choose, right(...(status ? [status] : []), usage))
    const balance = block('sub-balance', usageRing(p), text(usageText(p)), small(t('Expires Dec 31', '12月31日到期', '12月31日に期限切れ')))
    const totals = traffic7d.map(r => r[0] + r[1])
    const peak = Math.max(...totals)
    const todayTotal = totals.at(-1)
    const weekTotal = totals.reduce((a, b) => a + b, 0)
    const trafficHead = action('traffic-head', () => proxyTrafficDetails(ui, traffic7d),
      line(text(today), glyph('info')),
      text(fmtGiB(todayTotal), 'cp-traffic-value'))
    trafficHead.title = t('Profile traffic on this Mac', '本机当前配置流量', 'このMacのプロファイル別通信量')
    const miniBars = block('traffic-mini')
    totals.forEach((v, i) => {
      const bar = node('i', '', i === totals.length - 1 ? 'is-today' : '')
      bar.style.height = Math.max(20, Math.round(100 * v / peak)) + '%'
      bar.title = date(23 + i) + ' · ' + fmtGiB(v)
      miniBars.append(bar)
    })
    const trafficTile = block('traffic-tile', trafficHead, miniBars,
      small(t('Last 7 Days', '最近 7 天', '過去7日間') + ' ' + fmtGiB(weekTotal)))
    const info = block('card cp-provider', cardHead, block('provider-body', balance, trafficTile))
    const mode = t('Routing mode','分流模式','ルーティング')
    function toggle(key, title) {
      const control = ui.toggle(title, state[key], value => {
        state[key] = value
        state.core = state.system || state.tun
        if (value) state.diagnostic = true
        if (!state.core) state.auto = false
        redraw()
      })
      control.title = demoNote
      return row(text(title), control)
    }
    const routing = block('card cp-routing',
      row(bold(mode), picker(mode, modes, p.mode, i => {
        p.mode = i
        state.compare = state.auto = false
        redraw()
      }, 'modes')), toggle('system', systemProxy), toggle('tun', 'TUN'))
    body.append(block('two cp-proxy-top', info, routing), trafficCard(ui, state, redraw), nodeList(ui, state, p, redraw), diagnostics(ui, state, p, redraw))
  }

  const addProfile = t('Add subscription','添加订阅','サブスクリプションを追加')
  const addVPS = t('Add VPS','添加 VPS','VPS を追加')
  // Only named examples are available. Never ask for subscription URLs,
  // private servers, passwords, files or any access to the visitor's machine.
  function editExample(ui, list, entry, isServer, onSave) {
    const title = isServer ? entry ? t('Edit VPS','编辑 VPS','VPS を編集') : addVPS :
      entry ? t('Edit profile','编辑配置','プロファイルを編集') : addProfile
    const id = list.length + 1
    const field = input(nameLabel, entry?.name || (isServer ? 'Orion ' : 'Atlas ') + id, 'text')
    field.maxLength = 36
    const source = isServer ? t('Host','主机','ホスト') : t('Subscription URL','订阅地址','サブスクリプション URL')
    const host = isServer ? (entry?.host ?? '192.0.2.' + (40 + id)) : 'https://example.org/profile.yaml'
    const form = block('stack', small(demoNote), row(text(nameLabel), field), row(text(source), dim(host)))
    if (isServer) form.append(row(text(t('Port','端口','ポート')), dim('22')))
    const actions = footer(ui, save, () => {
      const name = field.value.trim()
      if (!name || list.some(item => item !== entry && item.name === name)) return
      if (entry) entry.name = name
      else list.push(isServer ? server(name,id) : profile(name, 64, 12))
      ui.closePopup()
      onSave()
    })
    function validate() {
      const value = field.value.trim()
      actions.lastChild.disabled = !value || list.some(item => item !== entry && item.name === value)
    }
    validate()
    field.addEventListener('input', validate)
    form.append(actions)
    sheet(ui, title, form, 440, 296)
  }
  function profiles(ui, state, body, redraw) {
    if (!state.profiles.length) body.append(card(dim(t('No profiles yet','暂无配置','プロファイルがありません'))))
    state.profiles.forEach((p, index) => {
      const current = index === state.profile
      const identity = action('pick-node', () => { chooseProfile(state, index); redraw() }, radio(ui, current),
        block('name', bold(p.name), small(p.count + ' ' + t('nodes','个节点','ノード') + ' · ' + (baseRules.length + p.priority.length) + ' ' + t('rules','条规则','ルール'))))
      identity.setAttribute('aria-pressed', current)
      const usage = line(usageRing(p), block('name', text(usageText(p)), small(sample + ' · ' + localTime(measurements[p.usage]))))
      const actions = right()
      if (!current) actions.append(pill(t('Select','选用','選択'), () => { chooseProfile(state, index); redraw() }))
      actions.append(iconButton(ui, 'refresh', t('Refresh usage','刷新用量','使用量を更新') + ' · ' + sample, () => {
        p.usage = (p.usage + 1) % 3
        redraw()
      }), serverOptions(ui, t('Profile options','配置选项','プロファイルのオプション'),
        () => editExample(ui, state.profiles, p, false, redraw),
        () => confirmLocal(ui, t('Remove the local copy of this profile?', '移除这份配置的本地副本？', 'このプロファイルのローカルコピーを削除しますか？'),
          p.name + '\n' + demoNote, remove, () => {
            state.profiles.splice(index, 1)
            if (current) {
              chooseProfile(state, 0)
              state.system = state.tun = state.core = false
            } else if (index < state.profile) state.profile--
            redraw()
          })))
      body.append(block('card cp-profile-row', identity, usage, actions))
    })
  }
  function rules(ui, state, body) {
    const p = state.profiles[state.profile]
    if (!p) return body.append(card(dim(t('Choose a profile first.','请先选择一份配置。','先にプロファイルを選択してください。'))))
    const editTitle = t('Edit priority rules','编辑优先规则','優先ルールを編集')
    const search = input(t('Filter rules by domain, type or policy','搜索域名、类型或策略','ドメイン、種類、ポリシーで検索'))
    const count = dim('')
    const list = block('rule-list')
    function draw(limit = 60) {
      const term = search.value.trim().toLowerCase()
      const matches = [...p.priority, ...baseRules].map((rule,i) => ({rule,i})).filter(({rule}) => rule.toLowerCase().includes(term))
      count.textContent = matches.length + ' ' + t('rules','条规则','ルール')
      list.replaceChildren(...matches.slice(0,limit).map(({rule,i}) => {
        const number = i < p.priority.length ? text((i+1) + ' ' + t('Priority','优先','優先'), 'cp-blue') : dim(String(i + 1))
        return line(number, node('code', rule))
      }))
      if (!matches.length) list.append(dim(noMatches))
      if (matches.length > limit) list.append(action('text', () => draw(limit + 100), t('Show more','显示更多','さらに表示')))
    }
    function edit() {
      const field = node('textarea', '', 'cp-editor')
      field.placeholder = 'DOMAIN-SUFFIX,example.com,DIRECT'
      field.setAttribute('aria-label', editTitle)
      field.value = p.priority.join('\n')
      field.maxLength = 2000
      field.spellcheck = false
      const error = small('')
      const controls = footer(ui, save, () => {
        const values = field.value.split('\n').map(v => v.trim()).filter(Boolean)
        if (values.some(v => !/^[A-Za-z-]+,[^,\s]+(?:,[^,\s]+)+$/.test(v))) {
          error.textContent = t('Check the rule format.', '请检查规则格式。', 'ルールの形式を確認してください。')
          return
        }
        p.priority = values
        ui.closePopup()
        draw()
      })
      sheet(ui, editTitle, block('stack', text(t('One Mihomo rule per line. These rules run first.', '每行一条 Mihomo 规则，优先匹配。', 'Mihomo ルールを1行ずつ入力します。先に適用されます。')),
        small(demoNote), field, error, controls), 544, 410)
    }
    search.addEventListener('input', () => draw())
    draw()
    body.append(block('card cp-stack', row(line(bold(p.name), count), pill(editTitle, edit)), search, list))
  }

  const evidenceTitle = t('IP evidence','IP 检测依据','IP 判定の根拠')
  const nativeIP = t('Native IP','原生 IP','ネイティブ IP')
  const risk = t('Risk','风险','リスク')
  function evidence(state) {
    const [,country,ip,asn] = places[state.address]
    const prefix = ip.slice(0, ip.lastIndexOf('.') + 1)
    const range = prefix + '0/24'
    function section(title, values) {
      return block('evidence-group', dim(title), ...values.map(([key,value]) => row(dim(key), text(value))))
    }
    return block('evidence',
      section(nativeIP, [
        [t('RIR allocation','RIR 分配记录','RIR 割り振り'), country + ' · ' + range],
        [t('RDAP registration','RDAP 网段登记','RDAP 登録'), country + ' · ' + prefix + '0 – ' + prefix + '255'],
        ['IPinfo',country], ['MaxMind',country]
      ]),
      section(t('Routing','路由','経路'), [['BGP · RIPE RIS', range + ' · ' + asn],
        ['RPKI',t('Origin authorized','起源 ASN 已获授权','起点 ASN は認可済み')]]),
      section(risk, [['IPsum',t('List hits: 0','命中列表 0 个','リスト該当数 0')],
        ['Spamhaus DROP', t('Not listed','未收录','掲載なし')],
        [t('SANS ISC (30 days)','SANS ISC（近 30 天）','SANS ISC（過去30日）'), t('No recent reports','近期无报告','最近の報告なし')]]))
  }

  // Local copies of the services' own icons. The preview makes no third-party requests.
  const siteAssets = {
    Google: 'sites/google.png',         // www.gstatic.com/images/branding/searchlogo/ico/favicon.ico
    YouTube: 'sites/youtube.png',       // www.youtube.com/s/desktop/3692d572/img/favicon_96x96.png
    Bilibili: 'sites/bilibili.png',     // www.bilibili.com/favicon.ico (blue TV, 32px)
    GitHub: 'GitHub-Black.svg',         // brand.github.com/foundations/logo
    Cloudflare: 'sites/cloudflare.png', // www.cloudflare.com/favicon.ico
    ChatGPT: 'sites/chatgpt.svg',       // chatgpt.com/cdn/assets/startup-v2/optimized/assets/favicon.6a33781f61.svg
    Muse: 'sites/muse.svg',             // muse.ai/images/favicon/app-squiggle.svg
    Gemini: 'sites/gemini.png',         // www.gstatic.com/lamda/images/gemini_sparkle_4g_512_lt_f94943af3be039176192d.png
    X: 'sites/x.png',                  // abs.twimg.com/responsive-web/client-web/icon-ios.77d25eba.png
    Facebook: 'sites/facebook.png',     // www.facebook.com/favicon.ico (60px)
    Threads: 'sites/threads.png',       // static.cdninstagram.com/rsrc.php/yP/r/0Qa-AOmHi0c.ico (64px)
    Apple: 'sites/apple.svg'           // www.apple.com global navigation SVG
  }
  const sites = Object.keys(siteAssets)
  const latencySamples = [
    [63,73,102,88,53,76,131,86,111,125,94,88],
    [69,82,96,91,62,84,140,87,115,126,102,85],
    [68,80,97,90,57,72,128,89,106,121,86,83]
  ]
  const loadSamples = [[49,81,217,48,51],[45,53,61,46,49],[51,203,83,49,55]]
  function siteIcon(i) {
    const name = sites[i]
    const icon = text('', 'cp-brand')
    icon.append(artwork(siteAssets[name], ['Apple', 'GitHub'].includes(name) ? 'cp-template' : ''))
    return icon
  }
  function timing(ui, index, first, median) {
    const results = block('stack', small(sample + ' · HTTPS · HTTP/2'),
      row(t('First request','首次请求','初回リクエスト'), bold(first + ' ms')))
    const tls = first > 400 ? first - 109 : Math.round(first * 0.26)
    const phases = [5,Math.floor(median * .42),tls,first - 5 - Math.floor(median * .42) - tls]
    const stages = ['DNS', t('Connect','连接','接続'), 'TLS', t('First byte','等待首字节','初期応答')]
    const colors = ['#43b9fa','#1fb9bd','#8b71f1','#e5a442']
    const meter = block('stages')
    results.append(meter)
    phases.forEach((value,i) => {
      const bar = node('i')
      bar.style.width = value * 100 / first + '%'
      bar.style.background = colors[i]
      meter.append(bar)
      const dot = node('i','','cp-dot')
      dot.style.background = colors[i]
      results.append(row(line(dot, dim(stages[i])), text(value + ' ms')))
    })
    results.append(block('rule'), row(t('Next 3 · median','后 3 次中位数','続く3回の中央値'), bold(median + ' ms')),
      row(dim(t('Response variation','响应波动','応答のばらつき')), text((3 + index % 5) + ' ms')))
    sheet(ui, sites[index], results, 376, 372)
  }
  function websiteBoard(ui, state, redraw) {
    const issue = state.address ? 3 : 0
    const values = latencySamples[state.reading].map(v => v + state.address * 4)
    const sorted = [...values].sort((a,b) => a - b)
    const median = Math.round((sorted[5] + sorted[6]) / 2)
    const fast = t('Median ' + median + ' ms · 11/12 fast', '中位数 ' + median + ' ms · 11/12 快', '中央値 ' + median + ' ms · 11/12 高速')
    const title = row(bold(httpsTitle))
    if (!state.issues) title.append(small(fast))
    const toggle = pill(state.issues ? t('All sites','全部站点','全サイト') : t('Issues · 1','问题 · 1','問題 · 1'), () => {
      state.issues = !state.issues
      redraw()
    })
    toggle.setAttribute('aria-pressed', state.issues)
    const note = block('name', text(sites[issue] + ' · ' + t('Slow start','首次请求慢','初回の遅延') + ' · TLS'),
      small(t('Subsequent requests were faster. Check the first request for details.', '后续请求更快。点按站点查看首次耗时。', '後続の応答は速くなりました。サイトを選ぶと初回の内訳を確認できます。')))
    const list = block('sites')
    values.forEach((ms, i) => {
      if (state.issues && i !== issue) return
      const first = issue === i ? [509,485,518][state.reading] : ms + 30 + 2 * i
      const mark = issue === i ? '#df932e' : 'var(--cp-green)'
      const dot = node('i','','cp-dot')
      dot.style.background = mark
      const entry = action('site', () => timing(ui, i, first, ms), siteIcon(i), text(sites[i]))
      if (issue === i) entry.append(small(t('First ','首次 ','初回 ') + first + ' ms'))
      entry.append(track(Math.max(5, ms * 0.05), mark), text(ms + ' ms'), dot)
      list.append(entry)
    })
    return block('card cp-board', title, line(note, toggle), list, small(sample + ' · ' + localTime(measurements[state.reading])))
  }
  function latency(ui, state, redraw) {
    const readings = loadSamples[state.load].map(v => v + state.address * 4)
    const title = t('Latency under load','传输时的延迟','通信中の遅延')
    const actions = samplePicker(ui, title, state.load, i => { state.load = i; redraw() })
    const metrics = [t('Idle','空闲','待機中'), t('Downloading','下载时','ダウンロード中'), t('Uploading','上传时','アップロード中')]
    const bars = metrics.map((metric,i) => block('latency', dim(metric),
      track(100 * readings[i] / Math.max(...readings.slice(0,3)), !i ? '#929292' : readings[i] > 150 ? '#df982d' : '#5486ec'),
      text(readings[i] + ' ms')))
    const explanations = [
      t('Responses slowed during upload. Try pausing cloud backups and retest.', '上传时响应变慢了。可以暂停云备份后复测。', 'アップロード中に応答が遅くなりました。クラウドのバックアップを一時停止して再測定してください。'),
      t('Response times stayed close to idle in both directions.', '下载和上传时的响应速度均接近空闲状态。', '上りも下りもアイドル時と同程度でした。'),
      t('Responses slowed during download.', '下载时响应变慢。', 'ダウンロード時に応答が遅くなりました。')
    ]
    return block('card cp-load', row(line(glyph('bars'), bold(title)), actions), ...bars,
      row(text(explanations[state.load]), small('IPv4 ' + readings[3] + ' ms　IPv6 ' + readings[4] + ' ms')))
  }
  function ipPage(ui, state, body, redraw) {
    const [place,,ip,asn] = places[state.address]
    const metric = (name,value) => block('name', small(name), text(value))
    const chooser = menu(ui, t('Switch exit address','切换出口地址','出口アドレスを切り替える'), places.map(p => p[2]), state.address, i => {
      state.address = i
      state.load = state.reading = i
      state.issues = false
      redraw()
    }, 'cp-options', ui.icon('switch'))
    const show = action('icon cp-narrow', () => sheet(ui, evidenceTitle, block('stack', text(ip), evidence(state)), 398, 458), glyph('info'))
    describe(show, evidenceTitle)
    const address = block('card cp-address', row(bold('IPv4'), right(chooser, show)),
      node('code', ip), block('address-values', metric(t('Location','位置','所在地'),place),
        metric(t('Provider','运营商','プロバイダー'),'Example Network'), metric('ASN',asn),
        metric(t('IP type','IP 类型','IP の種類'),'IDC'), metric(risk,t('No known flags','未见风险记录','該当記録なし')), metric(nativeIP,nativeIP)),
      small(sample + ' · ' + date(29) + ' ' + localTime(measurements[state.reading])))
    const proof = block('card cp-proof', bold(evidenceTitle), evidence(state))
    body.append(block('ip', block('body', address, proof), websiteBoard(ui,state,redraw)), latency(ui,state,redraw))
  }

  const vpsSamples = [
    [[65.3,28.3,91.4,34], [78.6,32.1,68.9,40], [69.5,29,74.4,36.8]],
    [[117.5,50.9,164.6,61.1], [112.3,48,155.9,62], [118.1,52.3,139.5,61.8]]
  ]
  const vpsTimes = ['11:41','10:10','09:42']
  const lossAt = (vps,i) => (vps.index % 2 ? [0,4,0] : [4,0,8])[i]
  function diagram(ui, vps) {
    const link = (icon, label) => block('endpoint', icon, text(label))
    const routes = block('ports', line('VLESS',small('443')), line('AnyTLS',small('8443')))
    const endpoints = vps.index % 2 ? [link(symbol('Antigravity'),'Antigravity')] :
      [link(siteIcon(5),'ChatGPT'),link(siteIcon(3),'GitHub')]
    const svg = document.createElementNS('http://www.w3.org/2000/svg','svg')
    svg.setAttribute('viewBox','0 0 100 100')
    svg.setAttribute('preserveAspectRatio','none')
    svg.setAttribute('aria-hidden','true')
    for (const y of [24,76]) {
      const path = document.createElementNS(svg.namespaceURI,'path')
      path.setAttribute('d','M10 50 C26 50 20 ' + y + ' 34 ' + y + ' H49 C58 ' + y + ' 55 50 67 50')
      svg.append(path)
    }
    const spread = document.createElementNS(svg.namespaceURI,'path')
    spread.setAttribute('d',endpoints.length === 1 ? 'M67 50H90' : 'M67 50C78 50 79 24 90 24 M67 50C78 50 79 76 90 76')
    spread.setAttribute('stroke-dasharray','3 4')
    svg.append(spread)
    return block('diagram', svg, link(glyph('laptop'),'Concertino'), routes, link(glyph('server'),'VPS'), block('outlets',...endpoints))
  }
  function vpsReadings(vps, i) {
    const values = vpsSamples[vps.index % 2][i]
    const label = (name, port) => line(text(name),dim(':' + port))
    const metric = j => text(values[j] + ' Mbps')
    return block('speed-table', dim(routeLabel), dim('↓ ' + downLabel), dim('↑ ' + upLabel),
      label('VLESS',443), metric(0), metric(1), label('AnyTLS',8443), metric(2), metric(3))
  }
  function vpsHistory(ui, vps, redraw) {
    const title = t('Recent tests','最近测速','最近の測定結果')
    const content = block('stack', small(vps.name + ' · ' + sample))
    vpsTimes.forEach((time,i) => {
      const display = pill(t('Show','查看','表示'), () => {
        vps.reading = i
        vps.loss = lossAt(vps,i)
        ui.closePopup()
        redraw()
      })
      display.setAttribute('aria-pressed', vps.reading === i)
      content.append(block('run', row(bold(localTime(time)), small(pingLoss + ' ' + lossAt(vps,i) + '%'), display), vpsReadings(vps,i)))
    })
    sheet(ui,title,content,484,544)
  }
  function vpsPage(ui, state, body, redraw) {
    const list = block('two cp-servers')
    if (!state.servers.length) {
      body.append(card(row(dim(t('No servers','暂无服务器','サーバーがありません')),
        pill(addVPS, () => editExample(ui, state.servers, null, true, redraw)))))
      return
    }
    for (const vps of state.servers) {
      const edit = () => editExample(ui, state.servers, vps, true, redraw)
      const del = () => confirmLocal(ui, t('Remove VPS and its test history?','移除这台 VPS 和它的测试记录？','この VPS とテスト履歴を削除しますか？'),
        vps.name + '\n' + demoNote, remove, () => { state.servers.splice(state.servers.indexOf(vps),1); redraw() })
      const options = serverOptions(ui, t('Server options','服务器选项','サーバーのオプション'), edit, del)
      const samples = samplePicker(ui, vps.name, vps.reading, i => {
        vps.reading = i
        vps.loss = lossAt(vps,i)
        redraw()
      }, vpsTimes)
      const replies = (25 - vps.loss / 4) + '/25 ' + t('replies','次回应','応答')
      const status = row(line(dim(pingLoss), text(vps.loss + '%'), small(replies)),
        pill(t('History','历史','履歴'), () => vpsHistory(ui,vps,redraw)))
      const values = vpsSamples[vps.index % 2][vps.reading]
      const weight = [1,0,2][vps.focus]
      const best = values[0] * (2-weight) + values[1] * weight > values[2] * (2-weight) + values[3] * weight ? 'VLESS:443' : 'AnyTLS:8443'
      const focus = menu(ui, routeLabel, [t('Balanced','均衡','バランス'), downLabel, upLabel], vps.focus, i => { vps.focus = i; redraw() }, 'cp-sample')
      list.append(block('card cp-vps', row(bold(vps.name), right(samples,options)), diagram(ui,vps), status,
        vpsReadings(vps,vps.reading), line(focus, small(t('Faster route','更快路线','より速い経路') + ' · ' + best))))
    }
    body.append(list)
  }

  function renderNetwork(ui, tab) {
    const state = networkState(ui)
    if (Number.isInteger(tab) && networkTabs[tab]) state.tab = tab
    page(ui, state, network, 'globe', networkTabs, [0,1,2], (body, redraw, change) => {
      const options = {refresh:null}
      switch (state.tab) {
        case 0:
          proxy(ui,state,body,redraw,change)
          break
        case 1:
          options.refresh = () => {
            state.reading = (state.reading + 1) % measurements.length
            state.issues = false
            redraw()
          }
          ipPage(ui,state,body,redraw)
          break
        case 2: {
          const toolbar = line()
          if (state.servers.length > 1) {
            toolbar.append(samplePicker(ui, networkTabs[2], state.servers.every(v => v.reading === state.servers[0].reading) ? state.servers[0].reading : -1,
              i => {
                for (const vps of state.servers) {
                  vps.reading = i
                  vps.loss = lossAt(vps,i)
                }
                redraw()
              }, vpsTimes))
          }
          toolbar.append(iconButton(ui,'plus',addVPS, () => editExample(ui,state.servers,null,true,redraw)))
          toolbar.classList.add('cp-toolbar')
          options.accessory = toolbar
          vpsPage(ui,state,body,redraw)
          break
        }
        case 3:
          options.accessory = iconButton(ui, 'plus', addProfile, () => editExample(ui,state.profiles,null,false,redraw))
          profiles(ui,state,body,redraw)
          break
        case 4:
          rules(ui,state,body)
          break
      }
      ui.setHeader(options)
    })
  }

  Object.assign(window, {renderInsights, renderNetwork, desktopTimeSummary, desktopNetworkSummary})
})()
