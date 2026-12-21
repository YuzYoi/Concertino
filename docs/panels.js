;(() => {
  'use strict'

  let insights, net
  function resetPanels() {
    insights = { tab: 0, range: 2, bar: null, project: 0 }
    net = { tab: 0, mode: 0, system: true, tun: false, selected: 0, sample: 0 }
  }
  resetPanels()

  function box(cls, ...children) {
    const el = node('div', '', 'cp-' + cls)
    el.append(...children)
    return el
  }
  function button(label, action) {
    const el = node('button', label)
    el.type = 'button'
    el.addEventListener('click', action)
    return el
  }
  function picker(name, items, active, pick, cls = 'tabs') {
    const group = box(cls)
    group.setAttribute('role', 'group')
    group.setAttribute('aria-label', name)
    items.forEach((label, i) => {
      const item = button(label, () => {
        for (const child of group.children) child.setAttribute('aria-pressed', child === item)
        pick(i)
      })
      item.setAttribute('aria-pressed', active === i)
      group.append(item)
    })
    return group
  }
  function panel(root, title, tabs, state, render) {
    const body = box('body')
    const icon = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    const use = document.createElementNS(icon.namespaceURI, 'use')
    use.setAttribute('href', state === insights ? '#history' : '#globe')
    icon.setAttribute('aria-hidden', 'true')
    icon.append(use)
    const heading = node('h3')
    heading.append(icon, title)
    const header = box('header', heading, picker(title, tabs, state.tab, i => {
      state.tab = i
      draw()
    }))
    function draw() {
      body.replaceChildren()
      render(body)
    }
    root.replaceChildren(box('panel', header, body))
    draw()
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
  const clock = i => (7 + Math.floor(i / 6)) + ':' + (i % 6) + '0'

  function stats(body) {
    const plot = box('plot'), metrics = box('metrics'), detail = box('card')
    const periods = [tr('Last 5 Hours','最近 5 小时','過去5時間'), tr('Last 7 Days','最近 7 天','過去7日間'), tr('Last 30 Days','最近 30 天','過去30日間')]
    const range = picker(tr('Period','时间范围','期間'), [tr('5 hours','5 小时','5時間'), tr('7 days','7 天','7日'), tr('30 days','30 天','30日')], insights.range, i => {
      insights.range = i
      insights.bar = null
      draw()
    }, 'range')
    body.append(box('card', box('row', metrics, range), plot), detail)
    function draw() {
      const hours = insights.range === 0
      const rows = hours ? intervals : days.slice(insights.range === 1 ? -7 : 0)
      const label = hours ? clock : i => date(30 - rows.length + i)
      const whole = sum(rows), max = hours ? 10 : 360
      const metric = (text, value) => box('metric', node('small', text), node('strong', duration(value)))
      metrics.replaceChildren(metric(tr('Today','今天','今日'), total(days[29])), metric(periods[insights.range], total(whole)))
      const bars = box('bars')
      const scale = box('scale', ...[max, max / 2, 0].map(n => node('span', !n ? '0' : hours ? n + tr('m','分','分') : n / 60 + tr('h','时','時'))))
      const ticks = hours ? [0, 6, 12, 18, 24, 30] : rows.length === 7 ? [0, 2, 4, 6] : [0, 7, 15, 22, 29]
      plot.replaceChildren(bars, scale, box('ticks', ...ticks.map(i => node('span', label(i)))))
      function breakdown(i) {
        const selected = i !== null
        const values = selected ? rows[i] : whole
        const period = selected ? label(i) + (hours ? ' – ' + clock(i + 1) : '') : label(0) + ' – ' + label(hours ? rows.length : rows.length - 1)
        const head = box('row', node('span', period), node('span', (selected ? duration(total(values)) + ' · ' : '') + switches(total(values.slice(3)))))
        if (insights.bar !== null) {
          const back = button('×', () => { bars.children[i].focus({ preventScroll: true }); select(null) })
          back.setAttribute('aria-label', tr('Show full period','查看整个时段','期間全体を表示'))
          head.firstChild.append(back)
        }
        detail.replaceChildren(head)
        ;['ChatGPT', 'Antigravity', 'Gemini'].forEach((name, j) => {
          const percent = total(values) ? Math.round(100 * values[j] / total(values)) : 0
          const track = box('track', node('i'))
          track.firstChild.style.width = percent + '%'
          const count = rows.filter(row => row[j]).length
          const daysLabel = tr(count + ' active days', '活跃 ' + count + ' 天', '利用 ' + count + ' 日')
          const caption = (selected || hours ? '' : daysLabel + ' · ') + switches(values[j+3])
          const row = box('app', box('name', name, node('small', caption)), node('span', duration(values[j])), track, node('small', percent + '%'))
          row.style.setProperty('--cp-app', 'var(--cp-' + j + ')')
          detail.append(row)
        })
      }
      function select(i) {
        insights.bar = i
        Array.from(bars.children).forEach((bar, j) => bar.setAttribute('aria-pressed', i === j))
        breakdown(i)
      }
      rows.forEach((row, i) => {
        const bar = button('', () => select(insights.bar === i ? null : i))
        bar.title = label(i) + ' · ' + duration(total(row))
        bar.setAttribute('aria-label', bar.title)
        bar.tabIndex = i === (insights.bar ?? 0) ? 0 : -1
        bar.addEventListener('focus', () => {
          for (const item of bars.children) item.tabIndex = item === bar ? 0 : -1
          if (insights.bar === null) breakdown(i)
        })
        bar.addEventListener('mouseenter', () => { if (insights.bar === null) breakdown(i) })
        bar.addEventListener('keydown', e => {
          if (e.key === 'Escape') select(null)
          if (!['ArrowLeft','ArrowRight'].includes(e.key)) return
          e.preventDefault()
          const next = (i + (e.key === 'ArrowLeft' ? -1 : 1) + rows.length) % rows.length
          bars.children[next].focus()
          if (insights.bar !== null) select(next)
        })
        row.slice(0,3).forEach(v => {
          const segment = node('i')
          segment.style.height = 100 * v / max + '%'
          bar.append(segment)
        })
        bars.append(bar)
      })
      bars.addEventListener('mouseleave', () => { if (insights.bar === null) breakdown(null) })
      bars.addEventListener('focusout', e => { if (!bars.contains(e.relatedTarget) && insights.bar === null) breakdown(null) })
      select(insights.bar)
    }
    draw()
  }

  function history(body, openChat) {
    const weekly = insights.tab === 2
    const projects = [tr('All projects','所有项目','すべてのプロジェクト'), 'Atlas', 'Field Notes']
    const events = [
      [1, 'Codex', '09:12', tr('Kept the saved map until every new tile passed verification.', '新版图块全部校验通过后，才替换已保存的地图。', 'すべての新しいタイルを検証してから保存済みの地図を置き換えるようにしました。')],
      [1, 'Antigravity', '10:34', tr('Confirmed the old map still opens offline after an interrupted download.', '验证了下载中断后，仍可离线打开旧地图。', 'ダウンロードが中断しても以前の地図をオフラインで開けることを確認しました。')],
      [2, 'Codex', '11:25', tr('Queued offline observations and synced them on reconnect.', '离线时先保存观察记录，联网后自动同步。', 'オフラインで観察記録を保存し、再接続時に同期するようにしました。')]
    ]
    const filter = node('select')
    filter.setAttribute('aria-label', projects[0])
    projects.forEach(name => filter.append(node('option', name)))
    filter.selectedIndex = insights.project
    const list = box('events')
    body.append(box('card', box('row', node('strong', weekly ? tr('Completed work','本周成果','今週の成果') : tr('Today','今天','今日')), filter), list))
    function draw() {
      list.replaceChildren()
      let previous
      const order = weekly ? [0,1,2] : [2,1,0]
      for (const i of order) {
        const [project, agent, time, text] = events[i]
        if (insights.project && project !== insights.project) continue
        if (weekly && project !== previous) list.append(node('h4', projects[project]))
        previous = project
        const entry = button('', () => openChat(i))
        entry.append(box('byline', symbol(agent), agent + (weekly ? '' : ' · ' + projects[project] + ' · ' + time)), node('span', text))
        list.append(entry)
      }
    }
    filter.addEventListener('change', () => { insights.project = filter.selectedIndex; draw() })
    draw()
  }
  function renderInsights(root, openChat, tab) {
    if (tab !== undefined) {
      insights.tab = tab
      insights.project = 0
    }
    panel(root, tr('Insights','洞察','インサイト'), [
      tr('Statistics','统计数据','統計'), tr('Timeline','时间线','タイムライン'), tr('Weekly review','周报','週間レポート')
    ], insights, body => insights.tab === 0 ? stats(body) : history(body, openChat))
  }

  function renderNetwork(root) {
    const modes = [tr('Rule','规则','ルール'), tr('Global','全局','グローバル'), tr('Direct','直连','直接')]
    const cities = ['Tokyo', 'Seoul', 'Singapore', 'Frankfurt']
    const samples = [[32, 47, 79, 185], [29, 52, 81, 178], [35, 44, 74, 191]]
    const latency = i => samples[net.sample][i] + ' ms'
    const route = () => net.mode === 2 || !(net.system || net.tun) ? modes[2] : cities[net.selected]
    panel(root, tr('Network','网络','ネットワーク'), [tr('Proxy','代理','プロキシ'), tr('Connections','连接','接続')], net, body => {
      if (net.tab === 1) {
        const list = box('card', node('h4', tr('Network diagnostics','网络诊断','ネットワーク診断')))
        for (const [app, amount] of [['Codex','7.4 MB'], ['Antigravity','3.6 MB'], ['Atlas','1.2 MB']]) {
          const path = app === 'Atlas' && net.mode === 0 ? modes[2] : route()
          list.append(box('connection', node('span', app), node('small', amount), node('span', path)))
        }
        body.append(list)
        return
      }
      const status = node('strong')
      status.setAttribute('role', 'status')
      const modeTitle = tr('Routing mode','分流模式','ルーティング')
      const mode = picker(modeTitle, modes, net.mode, i => { net.mode = i; refresh() })
      function toggle(key, label) {
        const control = button('', () => {
          net[key] = !net[key]
          control.setAttribute('aria-checked', net[key])
          refresh()
        })
        control.setAttribute('role', 'switch')
        control.setAttribute('aria-label', label)
        control.setAttribute('aria-checked', net[key])
        return box('row', label, control)
      }
      const profile = box('card', box('ring', '72%'), node('strong', 'Atlas'), node('small', tr('72 GB remaining','剩余 72 GB','残り 72 GB')))
      const routing = box('card', box('row', modeTitle, mode), toggle('system', tr('System proxy','系统代理','システムプロキシ')), toggle('tun', 'TUN'))
      const test = button(tr('Test all nodes','批量测延迟','遅延を一括測定'), () => {
        net.sample = (net.sample + 1) % samples.length
        refresh()
      })
      const nodes = cities.map((name, i) => {
        const item = button('', () => { net.selected = i; refresh() })
        item.append(node('span', name), node('small'))
        return item
      })
      function refresh() {
        const active = net.system || net.tun
        const via = [net.system && tr('System proxy','系统代理','システムプロキシ'), net.tun && 'TUN'].filter(Boolean).join(' + ')
        status.textContent = (active ? via : 'Mihomo') + ' → ' + route()
        nodes.forEach((item, i) => {
          item.setAttribute('aria-pressed', net.selected === i)
          item.lastChild.textContent = latency(i)
        })
      }
      const list = box('nodes', ...nodes)
      list.setAttribute('aria-live', 'polite')
      body.append(box('network', profile, routing), box('card', box('row', node('h4', tr('Nodes','节点','ノード')), test), list), box('status', status))
      refresh()
    })
  }

  Object.assign(window, { renderInsights, renderNetwork, resetPanels })
})()
