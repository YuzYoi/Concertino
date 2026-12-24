'use strict'

// Segmented controls and value menus are shared by the Mac-style sheets.
function segments(ui, name, values, selected, change) {
  const group = ui.box('ds-segments')
  group.style.setProperty('--ds-count', values.length)
  group.setAttribute('role', 'group')
  group.setAttribute('aria-label', name)
  function select(index) {
    group.style.setProperty('--ds-index', index)
    for (const [i, el] of [...group.children].entries()) el.setAttribute('aria-pressed', String(i === index))
  }
  values.forEach((value, i) => {
    group.append(ui.button('ds-segment', () => {
      if (selected === i) return
      selected = i
      select(i)
      change(i)
    }, value))
  })
  select(selected)
  return group
}

function valueMenu(ui, name, entries, selected, change) {
  const field = node('select')
  field.setAttribute('aria-label', name)
  for (const [value, label] of entries) {
    const option = node('option', label)
    option.value = value
    field.append(option)
  }
  field.value = selected
  const value = node('span', field.selectedOptions[0]?.textContent)
  const menu = ui.box('ds-menu', value, ui.icon('down'), field)
  field.addEventListener('change', () => {
    value.textContent = field.selectedOptions[0].textContent
    change(field.value)
  })
  return menu
}

function showMessageSearch(ui, initial = '', inProject = '') {
  const { button, box, icon, tool, names } = ui
  const input = node('input')
  input.placeholder = tr('Search chat text, filenames or paths', '搜索对话正文、文件名或路径', '会話の本文、ファイル名、パスを検索')
  input.setAttribute('aria-label', names.search)
  input.value = initial || ''
  input.autocomplete = 'off'
  input.spellcheck = false
  const clear = tool('cross', tr('Clear', '清除', '消去'), () => {
    input.value = ''
    update()
    input.focus({ preventScroll: true })
  }, 'desk-clear')
  const search = box('ds-field', icon('magnifier'), input, clear)
  const list = box('ds-matches')
  const footer = box('ds-summary')
  footer.setAttribute('role', 'status')
  const criteria = { project: inProject || '', agent: '', role: '', days: '' }
  const you = tr('You', '你', 'あなた')
  const people = quotas.map(q => q.agent)
  const filters = box('ds-filters')
  function filter(key, label, choices) {
    return valueMenu(ui, label, choices, criteria[key], value => {
      criteria[key] = value
      update()
    })
  }
  filters.append(filter('project', tr('Project', '项目', 'プロジェクト'), [
    ['', tr('All projects', '全部项目', 'すべてのプロジェクト')],
    ...[ui.standalone, ...ui.projects].map(name => [name, name])
  ]), box('desk-spacer'))
  if (people.length > 1) filters.append(filter('agent', 'Agent', [
    ['', tr('All agents', '全部智能体', 'すべてのエージェント')], ...people.map(name => [name, name])
  ]))
  filters.append(filter('role', tr('Author', '作者', '投稿者'), [
    ['', tr('All authors', '全部作者', 'すべての投稿者')], ['question', you], ['reply', tr('Assistant', '助手', 'アシスタント')]
  ]), filter('days', tr('Date', '日期', '期間'), [
    ['', tr('All time', '全部时间', '全期間')], ['1', tr('Today', '今天', '今日')],
    ['7', tr('Last 7 Days', '最近 7 天', '過去7日間')], ['30', tr('Last 30 Days', '最近 30 天', '過去30日間')]
  ]))
  function row({ chat, turn, role }, term) {
    const header = box('ds-result-top', symbol(chat.agent), node('strong', chat.title), node('small', ui.timestamp(chat, true)))
    const detail = box('ds-excerpt', highlight(chat.turns[turn][role], term))
    const context = node('small', (role === 'question' ? you : chat.client) + ' · ' + chat.project)
    return button('ds-result', () => ui.openChat(chat, { term, turn, role }), header, detail, context)
  }
  const allSessions = chats.filter(c => people.includes(c.agent))
    .sort((a, b) => a.days - b.days || b.time.localeCompare(a.time))
  function update() {
    clear.hidden = !input.value
    list.replaceChildren()
    list.scrollTop = 0
    footer.textContent = ''
    const term = input.value.trim()
    if (!term || [...term].length > 256) {
      const label = !term ? tr('Search local questions and replies across enabled sources.',
        '在已启用的来源中搜索本机的提问和回复。', '有効なデータソースの質問と回答をこの Mac で検索します。')
        : tr('Use up to 256 characters.', '最多可以输入 256 个字符。', '256文字以内で入力してください。')
      list.append(box('ds-no-results', label))
      return
    }
    const words = term.toLowerCase().split(/\s+/)
    const selected = allSessions.filter(chat => (!criteria.project || criteria.project === chat.project) &&
      (!criteria.agent || criteria.agent === chat.agent) && (!criteria.days || chat.days < Number(criteria.days)))
    const matches = []
    for (const chat of selected) {
      for (let turn = chat.turns.length - 1; turn >= 0; --turn) {
        for (const role of ['reply', 'question']) {
          if (criteria.role && criteria.role !== role) continue
          const message = chat.turns[turn][role].toLowerCase()
          if (words.every(word => message.includes(word))) matches.push({ chat, turn, role })
        }
      }
    }
    function appendPage(start) {
      const end = Math.min(matches.length, start + 100)
      const batch = document.createDocumentFragment()
      for (let i = start; i < end; i++) batch.append(row(matches[i], term))
      if (end < matches.length) {
        const more = button('ds-pill ds-more', () => { more.remove(); appendPage(end) },
          tr('Show more', '显示更多', 'さらに表示'))
        batch.append(more)
      }
      list.append(batch)
    }
    if (matches.length) appendPage(0)
    else list.append(box('ds-no-results', tr('No matching results', '没有匹配的结果', '一致する結果がありません')))
    const n = matches.length, m = selected.length
    footer.textContent = tr(n + (n === 1 ? ' match' : ' matches') + ' · ' + m + (m === 1 ? ' session searched' : ' sessions searched'),
      n + ' 条匹配 · 已搜索 ' + m + ' 个会话', n + ' 件一致 · ' + m + ' セッションを検索')
  }
  input.addEventListener('input', e => { if (!e.isComposing) update() })
  input.addEventListener('compositionend', update)
  function arrows(e) {
    if (e.isComposing) return
    const rows = [...list.querySelectorAll('.ds-result')]
    if (!rows.length) return
    if (e.target === input && e.key === 'Enter') rows[0].click()
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return
    e.preventDefault()
    const i = rows.indexOf(e.target) + (e.key === 'ArrowDown' ? 1 : -1)
    if (i < 0) input.focus()
    else rows[Math.min(i, rows.length - 1)].focus()
  }
  list.addEventListener('keydown', arrows)
  input.addEventListener('keydown', arrows)
  const body = box('ds-finder', search, filters, list, footer)
  ui.dialog(names.search, body, { width: 620, height: 474 })
  update()
  input.focus({ preventScroll: true })
  input.select()
}
