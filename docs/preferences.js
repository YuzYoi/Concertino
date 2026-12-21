'use strict'

// The preview keeps preferences in the same window as the sample library.
// Local preferences never inspect a visitor's computer or change its network.
function showPreferences(ui, initialTab = 'general') {
  const { names, box, button, toggle, icon, prefs } = ui
  const general = tr('General', '通用', '一般')
  const dataSources = tr('Data sources', '数据来源', 'データソース')
  const tabs = { general, layout: tr('Layout', '布局', 'レイアウト'), sources: dataSources, network: names.network }
  const options = Object.keys(tabs)
  const body = box('ds-pref-body')
  let dirty = false
  let current = options.includes(initialTab) ? initialTab : 'general'
  const bar = segments(ui, names.settings, Object.values(tabs), options.indexOf(current), index => {
    current = options[index]
    draw()
  })
  const shell = box('ds-settings', bar, body)
  const connected = tr('Connected', '已连接', '接続済み')
  const hidden = tr('Hidden', '隐藏', '非表示')
  const combined = tr('Combined activity', '合计活动', '合計アクティビティ')
  const providers = quotas.map(q => q.agent)
  const available = () => providers.filter(key => ui.visible(key, 'source'))
  function row(label, ...controls) {
    return box('ds-pref-row', typeof label === 'string' ? node('span', label) : label, box('desk-spacer'), ...controls)
  }
  function section(title, ...controls) {
    const el = box('ds-pref-section', row(node('strong', title), ...controls))
    body.append(el)
  }
  function nameWithIcon(key, label) {
    const graphic = providers.includes(key) ? symbol(key) : icon(ui.icons[key] || key)
    return box('ds-identity', graphic, node('span', label || names[key] || key))
  }
  function changed() {
    dirty = true
    ui.drawSidebar()
  }
  function field(label, value, update) {
    const el = node('input')
    el.setAttribute('aria-label', label)
    el.value = value
    el.autocomplete = 'off'
    el.addEventListener('change', () => { el.value = update(el.value) })
    el.addEventListener('keydown', e => { if (e.key === 'Enter' && !e.isComposing) el.blur() })
    return el
  }
  const presets = [
    ['#3566f0', tr('Blue', '蓝色', 'ブルー')], ['#6266ce', tr('Indigo', '靛蓝', 'インディゴ')],
    ['#03bb9f', tr('Green', '绿色', 'グリーン')], ['#ffcc39', tr('Yellow', '黄色', 'イエロー')],
    ['#fa70ab', tr('Pink', '粉色', 'ピンク')], ['#ff8066', tr('Orange', '橙色', 'オレンジ')],
    ['#a25bff', tr('Purple', '紫色', 'パープル')], ['#000000', tr('Black', '黑色', 'ブラック')],
    ['', tr('Custom', '自定义', 'カスタム')]
  ]
  function colorRow(name, index) {
    const picker = node('input')
    picker.type = 'color'
    picker.value = ui.colors[index]
    picker.setAttribute('aria-label', name)
    const chip = box('ds-chip', picker)
    const code = field(name + ' HEX', picker.value.toUpperCase(), raw => {
      const color = raw.trim().replace(/^#/, '')
      if (/^[a-f0-9]{6}$/i.test(color)) set('#' + color.toLowerCase())
      return picker.value.toUpperCase()
    })
    code.maxLength = 7
    code.spellcheck = false
    const palette = box('ds-palette')
    const title = nameWithIcon(index ? name : 'overview', name)
    function sync() {
      const value = presets.some(p => p[0] === picker.value) ? picker.value : ''
      chip.style.backgroundColor = picker.value
      palette.replaceChildren(valueMenu(ui, name, presets, value, color => {
        if (color) set(color)
        else { code.focus(); code.select() }
      }))
    }
    function set(color) {
      picker.value = ui.colors[index] = color
      code.value = color.toUpperCase()
      sync()
      ui.appearance()
    }
    picker.addEventListener('input', () => set(picker.value))
    sync()
    return row(title, palette, box('ds-color', chip, code))
  }
  function drawGeneral() {
    const modeKeys = ['light', 'dark', 'system']
    const modeLabels = [tr('Light', '浅色', 'ライト'), tr('Dark', '深色', 'ダーク'), tr('System', '跟随系统', 'システム')]
    const appearance = tr('Appearance', '外观', '外観')
    const themes = segments(ui, appearance, ['sun', 'moon', 'monitor'].map(icon), modeKeys.indexOf(prefs.theme), i => {
      prefs.theme = modeKeys[i]
      ui.appearance()
    })
    ;[...themes.children].forEach((item, i) => ui.named(item, modeLabels[i]))
    const language = tr('Language', '语言', '言語')
    const check = tr('Check for updates daily', '每天检查更新', 'アップデートを毎日確認')
    const languages = [['en', 'English'], ['zh', '简体中文'], ['ja', '日本語']]
    const select = valueMenu(ui, language, languages, locale, selected => {
      const address = new URL(location.href)
      address.searchParams.set('lang', selected)
      address.hash = 'product'
      location.assign(address.href)
    })
    const daily = toggle(check, prefs.updates, enabled => {
      prefs.updates = enabled
      ui.drawSidebar()
    })
    body.append(row(appearance, themes), row(language, select), row(check, daily,
      button('ds-pill', () => { ui.closePopup(); showRelease(ui) }, tr('Check Now', '立即检查', '今すぐ確認'))))
    section(tr('Colors', '颜色', 'カラー'))
    body.append(colorRow(combined, 0))
    providers.forEach((name, i) => { if (ui.visible(name, 'source')) body.append(colorRow(name, i + 1)) })
    section('Concertino MCP')
    for (const name of available()) {
      const state = box('ds-connection', node('i'), node('span', connected))
      const projects = [...ui.connected]
      const details = node('p', projects.join(' · ') || tr('No connected projects', '暂无已连接的项目', '接続中のプロジェクトはありません'), 'ds-explain')
      details.hidden = true
      const info = ui.named(button('ds-info', () => {
        details.hidden = !details.hidden
        info.setAttribute('aria-expanded', String(!details.hidden))
      }, 'i'), names.projects + ' · ' + name)
      info.setAttribute('aria-expanded', 'false')
      body.append(row(nameWithIcon(name), state, info), details)
    }
  }
  function drawLayout() {
    const places = {
      sidebar: tr('Sidebar', '侧边栏', 'サイドバー'), overview: names.overview, menu: tr('Menu bar', '菜单栏', 'メニューバー')
    }
    const show = tr('Show in', '显示位置', '表示場所')
    section(tr('Section', '栏目', 'セクション'), node('strong', show))
    const both = ['sidebar', 'overview']
    const agents = available()
    const time = Object.values(prefs.time).some(Boolean)
    const items = agents.map(a => [a, both])
    if (agents.length) items.push(['projects', both], ['chats', ['sidebar']])
    if (agents.length > 1) items.push(['handoffs', ['overview']], ['links', ['overview']])
    if (agents.length) items.push(['tokens', ['overview']])
    if (time || agents.length) items.push(['insights', time ? both : ['sidebar']])
    items.push(['network', [...both, 'menu']])
    for (const [key, surfaces] of items) {
      const label = names[key]
      const details = node('details', '', 'ds-placements')
      const summary = node('summary', '', 'ds-pref-row')
      const value = node('span')
      function result() {
        value.textContent = surfaces.filter(s => prefs[s][key] !== false).map(s => places[s]).join(' · ') || hidden
      }
      const location = box('ds-location', value, icon('down'))
      summary.append(nameWithIcon(key), box('desk-spacer'), location)
      details.append(summary)
      const extra = box('ds-choices')
      for (const surface of surfaces) {
        const item = node('label')
        const field = node('input')
        field.type = 'checkbox'
        field.checked = prefs[surface][key] !== false
        field.addEventListener('change', () => {
          prefs[surface][key] = field.checked
          if (key === 'network' && surface === 'overview') ip.disabled = !field.checked
          result()
          changed()
        })
        item.append(field, places[surface])
        extra.append(item)
      }
      let ip
      if (key === 'network') {
        ip = node('input')
        ip.type = 'checkbox'
        ip.checked = prefs.overview.ip !== false
        ip.disabled = prefs.overview.network === false
        ip.addEventListener('change', () => { prefs.overview.ip = ip.checked; changed() })
        const check = node('label')
        check.append(ip, tr('Check exit IP on Overview', '在总览中检查出口 IP', '概要で出口 IP を確認'))
        const hide = button('ds-pill', () => {
          for (const surface of surfaces) prefs[surface][key] = false
          changed()
          draw()
        }, tr('Hide Network', '隐藏网络', 'ネットワークを非表示'))
        extra.append(check, hide)
      }
      result()
      details.append(extra)
      body.append(details)
    }
    const reset = button('ds-pill', () => {
      prefs.sidebar = {}
      prefs.overview = {}
      prefs.menu = {}
      changed()
      draw()
    }, tr('Reset layout', '重置布局', 'レイアウトをリセット'))
    body.append(box('ds-actions', reset))
  }
  function drawSources() {
    section(tr('Sessions', '会话', 'セッション'))
    for (const key of providers) {
      const enabled = prefs.source[key]
      const status = node('span', '', 'ds-pref-muted')
      const update = value => {
        status.textContent = value ? String(ui.chats().filter(c => c.agent === key).length) : hidden
      }
      update(enabled)
      body.append(row(nameWithIcon(key), status, toggle(key, enabled, value => {
        prefs.source[key] = value
        update(value)
        changed()
      })))
    }
    section(tr('Time', '使用时间', '利用時間'))
    for (const app of Object.keys(prefs.time)) {
      const status = node('span', '', 'ds-pref-muted')
      function update(value) { status.textContent = value ? tr('Recording', '记录中', '記録中') : '' }
      update(prefs.time[app])
      body.append(row(app, status, toggle(app, prefs.time[app], value => {
        prefs.time[app] = value
        update(value)
        changed()
      })))
    }
    if (ui.visible('network', 'layout')) {
      section(names.network)
      const keep = tr('Keep network events for 7 days', '保留最近 7 天的网络事件', 'ネットワークイベントを7日間保存')
      body.append(row(keep, toggle(keep, prefs.keepEvents !== false, value => {
        prefs.keepEvents = value
        if (!value && ui.insights.filter === 3) ui.insights.filter = 0
        changed()
      })))
    }
  }
  function drawNetwork() {
    const state = ui.network
    const network = desktopNetworkSummary(ui)
    section(tr('App traffic', '应用流量', 'アプリの通信量'))
    const source = tr('Source', '来源', 'ソース')
    const sources = [['auto', tr('Automatic', '自动', '自動')], ['system', tr('System only', '仅系统', 'システムのみ')], ['core', 'Mihomo']]
    body.append(row(source, valueMenu(ui, source, sources, prefs.traffic || 'auto', key => {
      prefs.traffic = key
      changed()
    })))
    section('Mihomo')
    const proxy = tr('System proxy', '系统代理', 'システムプロキシ')
    const service = node('span', network.proxy, 'ds-pref-muted')
    const start = tr('Start core', '启动内核', 'コアを起動')
    const core = toggle(start, state.core, active => {
      state.core = active
      status()
    })
    function status() {
      core.disabled = state.system || state.tun || !state.profiles.length
      core.setAttribute('aria-checked', String(state.core))
      service.textContent = desktopNetworkSummary(ui).proxy
      dirty = true
    }
    core.disabled = state.system || state.tun || !state.profiles.length
    body.append(row(start, service, core))
    for (const [key, label] of [['system', proxy], ['tun', 'TUN']]) {
      const control = toggle(label, !!state[key], active => {
        state[key] = active
        state.core = state.system || state.tun
        if (active) state.diagnostic = true
        else if (!state.core) state.auto = false
        status()
      })
      control.disabled = !state.profiles.length
      body.append(row(label, control))
    }
    const profiles = tr('Profiles', '配置', 'プロファイル')
    const rules = tr('Rules', '规则', 'ルール')
    section(names.network)
    for (const [label, tab] of [[profiles, 3], [rules, 4]]) {
      body.append(button('ds-pref-row ds-route', () => {
        ui.closePopup()
        ui.navigate('network', null, tab)
      }, label, box('desk-spacer'), icon('next')))
    }
  }
  function draw() {
    body.replaceChildren()
    ;({ general: drawGeneral, layout: drawLayout, sources: drawSources, network: drawNetwork })[current]()
    body.scrollTop = 0
  }
  draw()
  ui.dialog(names.settings, shell, {width: 476, height: 562, onClose: () => { if (dirty) ui.redraw() }})
}
