'use strict'

// Segmented controls and value menus are shared by the Mac-style sheets.
function segments(ui, name, values, selected, change) {
  const group = ui.box('ds-segments')
  group.setAttribute('role', 'group')
  group.setAttribute('aria-label', name)
  function select(index) {
    for (const [i, el] of [...group.children].entries()) el.setAttribute('aria-pressed', String(i === index))
  }
  values.forEach((value, i) => {
    group.append(ui.button('ds-segment', () => {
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
  const people = quotas.map(q => q.agent).filter(a => ui.visible(a, 'source'))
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

function showHandoff(ui, chat) {
  const { box, button } = ui
  const other = chat.agent === 'Codex' ? 'Antigravity' : 'Codex'
  const connected = ui.connected.has(chat.project) && ui.visible(other, 'source')
  const peers = [...(ui.session.pairs.get(chat) || [])].filter(p => p.agent === other && p.project === chat.project)
  const tasks = [tr('Continue work', '继续工作', '作業を続ける'), tr('Independent review', '独立复核', '独立レビュー'),
    tr('Investigate', '排查问题', '調査')]
  const kinds = {
    decision: tr('Decision', '决定', '決定事項'), resolved: tr('Resolved', '已解决', '解決済み'), next: tr('To do', '待办', '未完了')
  }
  const caption = node('div', chat.client + ' · ' + chat.title, 'ds-context')
  const modes = segments(ui, tr('Task', '任务', 'タスク'), tasks, 1, plan)
  const stage = box('ds-plan-body')
  const task = node('textarea', '', 'ds-task')
  task.placeholder = tr('Describe the task', '描述任务', 'タスクの内容')
  task.setAttribute('aria-label', task.placeholder)
  task.rows = 1
  const chosen = new Set()
  const memory = tr('Project memory', '项目记忆', 'プロジェクトのメモ')
  const preview = box('ds-preview')
  preview.tabIndex = 0
  const copy = button('ds-pill', () => ui.copy(preview.textContent), tr('Copy draft', '复制草稿', '下書きをコピー'))
  const hint = node('small')
  const chooser = node('details', '', 'ds-notes')
  const label = node('summary')
  const notes = box('ds-note-list')
  chooser.append(label, notes)
  const panel = box('ds-plan', caption, modes, stage)
  panel.addEventListener('click', event => {
    if (!chooser.contains(event.target)) chooser.open = false
  })
  chooser.addEventListener('keydown', event => {
    if (event.key === 'Escape' && chooser.open) {
      event.preventDefault()
      chooser.open = false
      label.focus()
    }
  })
  let lead = ''
  function update() {
    const lines = [lead, task.value.trim()]
    if (chosen.size) {
      lines.push(tr('Project notes for reference only', '项目记录，仅供参考', 'プロジェクトのメモ（参考用）'))
      for (const item of chosen) lines.push('• ' + kinds[item.kind] + ' · ' + item.text)
    }
    preview.textContent = lines.join('\n')
    label.replaceChildren(memory + ' · ' + chosen.size, ui.icon('down'))
    task.style.height = 'auto'
    task.style.height = Math.min(task.scrollHeight + 2, 74) + 'px'
    const tooLong = new TextEncoder().encode(preview.textContent).length > 12000
    hint.textContent = tooLong ? tr('Shorten the task or include fewer notes.', '请缩短任务或减少笔记。', 'タスクを短くするか、メモを減らしてください。')
      : tr('Paste this into the original conversation to confirm.', '复制到原会话，确认后再发送。', '元の会話に貼り付けてから内容を確認してください。')
    copy.disabled = !task.value.trim() || tooLong
  }
  function plan(index) {
    const review = index === 1
    const peer = connected && index === 2 && peers.length === 1 ? peers[0] : null
    const target = review ? (connected ? other : null) : peer?.agent || chat.agent
    const who = box('ds-line', node('strong', target || tr('Hold off', '暂缓接力', '引き継ぎを保留')), box('desk-spacer'))
    for (const q of quotas) {
      if (!ui.visible(q.agent, 'source')) continue
      const name = q.agent === 'Antigravity' ? 'Gemini' : q.agent
      who.append(node('span', name + ' ' + Math.min(...q.remaining) + '%', 'ds-quota'))
    }
    const reason = !connected ? tr('Connect both desktop clients before handing off.', '接力前请先连接两个桌面客户端。', '両方のデスクトップアプリを接続してください。')
      : review ? tr('Use a fresh conversation for an independent read-only review.', '请另一位助手在新会话中进行独立复核（只读）。', '新しい会話で読み取り専用の独立レビューを依頼します。')
      : peer ? tr('Use the context from the linked conversation.', '沿用已关联会话中的上下文。', '関連付けた会話の文脈を活用します。')
      : tr('Keep the context of the current conversation.', '保留当前会话的上下文。', '現在の会話の文脈を維持します。')
    const advice = box('ds-reason', node('span', reason))
    if (review && connected) {
      advice.append(node('small', tr('Last used for this task in the project', '本项目同类任务上次使用的模型', 'このプロジェクトの同じタスクで前回使用') +
        ' · ' + (other === 'Antigravity' ? 'Gemini 4 Neon' : 'GPT-5.4')))
    }
    stage.replaceChildren(who, advice)
    chosen.clear()
    chooser.open = false
    if (!target) return
    lead = review ? tr('Ask ' + target + ' for an independent read-only review in a new chat. Report evidence and limitations.',
      '请让 ' + target + ' 在新会话中独立复核（只读），说明证据和局限。', target + ' に新しい会話で独立レビュー（読み取り専用）を依頼し、根拠と限界を示してください。')
      : peer ? tr('Continue with ' + target + ' in the linked conversation ', '请让 ' + target + ' 在关联会话中继续 ', target + ' と関連付けた会話で続けてください ') + ui.chatURL(peer)
      : tr('Continue in this conversation.', '在当前会话中继续。', 'この会話で続けてください。')
    const title = box('ds-line', node('strong', tr('Draft preview', '草稿预览', '下書きのプレビュー')), box('desk-spacer'))
    notes.replaceChildren()
    for (const item of ui.session.records) {
      if (item.chat.project !== chat.project || item.superseded || !item.recipients?.includes(target) || !ui.visible(item.chat.agent, 'source')) continue
      const row = node('label')
      const field = node('input')
      field.type = 'checkbox'
      field.addEventListener('change', () => {
        if (field.checked) chosen.add(item)
        else chosen.delete(item)
        update()
      })
      row.append(field, node('span', item.text))
      notes.append(row)
    }
    if (notes.childElementCount) title.append(chooser)
    stage.append(task, title, preview, box('ds-line', hint, box('desk-spacer'), copy))
    update()
  }
  task.addEventListener('input', update)
  ui.dialog(tr('Plan a handoff', '安排接力', '引き継ぎの準備'), panel, { width: 552, height: 460 })
  plan(1)
}

function showQuit(ui, hide) {
  const cancel = ui.button('ds-pill', ui.closePopup, tr('Cancel', '取消', 'キャンセル'))
  const quit = ui.button('ds-pill ds-default', hide, tr('Quit', '退出', '終了'))
  ui.dialog(tr('Quit Concertino?', '退出 Concertino？', 'Concertino を終了しますか？'),
    ui.box('ds-actions', cancel, quit), {width: 306, height: 124})
  cancel.focus({ preventScroll: true })
}

function showRelease(ui) {
  const link = node('a', tr('View latest release', '查看最新正式版', '最新リリースを表示'), 'ds-pill ds-default')
  link.href = 'https://github.com/YuzYoi/Concertino/releases/latest'
  link.target = '_blank'
  link.rel = 'noopener noreferrer'
  const actions = ui.box('ds-actions', ui.button('ds-pill', ui.closePopup, ui.names.close), link)
  ui.dialog(ui.names.update, ui.box('ds-release', node('strong', 'Concertino'), node('p',
    tr('Get the latest Mac app from GitHub Releases.', '前往 GitHub Releases 下载最新版 Mac 应用。', 'GitHub Releases から最新の Mac 版をダウンロードできます。')), actions),
  { width: 370, height: 202 })
}
