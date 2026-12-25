'use strict'

// All edits in the tour stay in this page's sample library.
function renderProject(ui, chat) {
  const { box, button, icon, tool, named, names, main, session } = ui
  const standalone = chat.project === ui.standalone
  const paired = c => session.pairs.get(c) || new Set()
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)')
  const svgNS = 'http://www.w3.org/2000/svg'

  function miniIcon(kind) {
    const svg = document.createElementNS(svgNS, 'svg')
    svg.setAttribute('viewBox', '0 0 16 16')
    svg.setAttribute('fill', 'none')
    svg.setAttribute('stroke', 'currentColor')
    svg.setAttribute('stroke-width', '1.4')
    svg.setAttribute('stroke-linecap', 'round')
    svg.setAttribute('stroke-linejoin', 'round')
    svg.setAttribute('aria-hidden', 'true')
    const add = (tag, attrs) => {
      const el = document.createElementNS(svgNS, tag)
      for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v)
      svg.append(el)
    }
    if (kind === 'file') {
      add('path', { d: 'M4 2h5.2L12.5 5.3V13a1 1 0 0 1-1 1h-7.5a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1Z' })
      add('path', { d: 'M9 2v3.5h3.5' })
    } else if (kind === 'commit') {
      add('circle', { cx: '8', cy: '8', r: '2.4' })
      add('path', { d: 'M2 8h3.6M10.4 8H14' })
    } else if (kind === 'quote') {
      add('path', { d: 'M3.5 6.8h3v3h-3zM9.5 6.8h3v3h-3zM5 6.8c0-1.6.7-2.6 2-3M11 6.8c0-1.6.7-2.6 2-3' })
    } else if (kind === 'stop') {
      add('rect', { x: '4.5', y: '4.5', width: '7', height: '7', rx: '1.5', fill: 'currentColor', stroke: 'none' })
    } else if (kind === 'replay') {
      add('path', { d: 'M3 8a5 5 0 1 0 1.4-3.5L3 5.9' })
      add('path', { d: 'M3 2.8v3.1h3.1' })
    } else if (kind === 'subagents') {
      add('circle', { cx: '6', cy: '5.5', r: '2' })
      add('path', { d: 'M2.5 12.2c.4-1.8 1.8-2.8 3.5-2.8s3.1 1 3.5 2.8' })
      add('circle', { cx: '11', cy: '6.2', r: '1.6' })
      add('path', { d: 'M10.8 9.6c1.2.2 2.2 1 2.7 2.4' })
    } else if (kind === 'sparkle') {
      add('path', { d: 'M8 2.2 9.4 6.6 13.8 8 9.4 9.4 8 13.8 6.6 9.4 2.2 8 6.6 6.6Z' })
    } else if (kind === 'test') {
      add('circle', { cx: '8', cy: '8', r: '5.5' })
      add('path', { d: 'm5.5 8.1 1.7 1.7 3.4-3.6' })
    } else if (kind === 'diff') {
      add('path', { d: 'M5 3v6M5 9c0-2.5 6-1.5 6-4' })
      add('circle', { cx: '5', cy: '11.8', r: '1.5' })
      add('circle', { cx: '11', cy: '3.8', r: '1.5' })
    } else if (kind === 'up') {
      add('path', { d: 'm4 9.8 4-4 4 4' })
    } else if (kind === 'down') {
      add('path', { d: 'm4 6.2 4 4 4-4' })
    } else if (kind === 'down-arrow') {
      add('path', { d: 'M8 3v10m-4-4 4 4 4-4' })
    } else if (kind === 'chevron') {
      add('path', { d: 'm6 4.2 3.8 3.8L6 11.8' })
    } else if (kind === 'parent') {
      add('path', { d: 'M11.5 11.5V7a2 2 0 0 0-2-2H4m0 0 2.5-2.5M4 5l2.5 2.5' })
    } else if (kind === 'think') {
      add('path', { d: 'M8 2.6a4.1 4.1 0 0 0-2.6 7.3c.4.4.7 1 .7 1.6h3.8c0-.6.3-1.2.7-1.6A4.1 4.1 0 0 0 8 2.6ZM6.3 13.5h3.4' })
    }
    return svg
  }

  // ---- Anchored Popovers (linked sessions, subagents, annotations) ----
  const page = box('pj-reader')
  page.dataset.agent = chat.agent
  let activePopover = null
  let activePopoverOwner = null

  function closeLocalPopover(returnFocus = false) {
    if (!activePopover) return
    const owner = activePopoverOwner
    activePopover.remove()
    owner?.setAttribute('aria-expanded', 'false')
    activePopover = null
    activePopoverOwner = null
    if (returnFocus && owner?.isConnected) owner.focus({ preventScroll: true })
  }

  function openLocalPopover(owner, content, { width = 340, align = 'left' } = {}) {
    if (activePopover && activePopoverOwner === owner) {
      closeLocalPopover()
      return
    }
    closeLocalPopover()
    const pop = box('pj-popover', content)
    pop.style.width = width + 'px'
    pop.setAttribute('role', 'dialog')
    activePopover = pop
    activePopoverOwner = owner
    owner.setAttribute('aria-expanded', 'true')
    page.append(pop)

    const scale = ui.scale || 1
    const frame = page.getBoundingClientRect()
    const rect = owner.getBoundingClientRect()
    const popW = pop.offsetWidth || width
    const popH = pop.offsetHeight || 160
    let x = align === 'right'
      ? (rect.right - frame.left) / scale - popW
      : (rect.left - frame.left) / scale
    x = Math.max(8, Math.min(x, page.clientWidth - popW - 8))
    let y = (rect.bottom - frame.top) / scale + 6
    if (y + popH > page.clientHeight - 8) {
      y = Math.max(8, (rect.top - frame.top) / scale - popH - 6)
    }
    pop.style.left = x + 'px'
    pop.style.top = y + 'px'
    if (ui.enter) ui.enter(pop, 0, -3)
    pop.querySelector('button')?.focus({ preventScroll: true })
  }

  const onDocPointer = e => {
    if (activePopover && !activePopover.contains(e.target) && !activePopoverOwner?.contains(e.target)) {
      closeLocalPopover()
    }
  }
  const onDocKey = e => {
    if (e.key === 'Escape') {
      if (activePopover) {
        e.stopPropagation()
        closeLocalPopover(true)
      } else if (searchBar && !searchBar.hidden) {
        e.stopPropagation()
        closeSearch()
      }
    }
  }
  document.addEventListener('pointerdown', onDocPointer)
  page.addEventListener('keydown', onDocKey)

  // ---- Helper: Rich Diff Dialog ----
  function openDiffDialog(diff) {
    if (!diff) return
    const stats = box('pj-line pj-diff-stats',
      node('span', '+' + (diff.additions ?? diff.lines.filter(l => l.startsWith('+')).length), 'pj-add'),
      node('span', '-' + (diff.deletions ?? diff.lines.filter(l => l.startsWith('-')).length), 'pj-del'))
    const header = box('pj-line pj-diff-head',
      miniIcon('file'),
      node('span', diff.file, 'pj-diff-file'),
      box('desk-spacer'),
      stats,
      tool('copy-icon', tr('Copy diff', '复制差异', '差分をコピー'), () => ui.copy(diff.lines.join('\n'))))
    const code = box('pj-diff-body')
    for (const line of diff.lines) {
      const cls = line.startsWith('@@') ? 'hunk' : line.startsWith('+') ? 'add' : line.startsWith('-') ? 'del' : 'ctx'
      code.append(node('div', line || ' ', 'pj-diff-line ' + cls))
    }
    ui.dialog('Git · ' + chat.project, box('pj-picker pj-diff-modal', header, code), { width: 540, height: 340 })
  }

  function changes() {
    const turnDiff = [...chat.turns].reverse().find(t => t.diff)?.diff
    if (turnDiff) return openDiffDialog(turnDiff)
    const entries = {
      'Atlas': {
        file: 'Atlas/Storage/MapCache.swift',
        additions: 3, deletions: 1,
        lines: [
          '@@ -41,4 +41,6 @@ func install(region: Region) async throws {',
          '- let tiles = try await download(region)',
          '+ let tiles = try await download(region, into: staging)',
          '+ try verify(tiles)',
          '+ try replaceMap(with: tiles)'
        ]
      },
      'Orbit': {
        file: 'Orbit/Views/Departures.swift',
        additions: 2, deletions: 1,
        lines: [
          '@@ -18,3 +18,4 @@ func loadDepartures() async throws {',
          '- return try await timetable.load()',
          '+ let departures = try await timetable.load()',
          '+ return departures.sorted(by: pinnedFirst)'
        ]
      }
    }
    openDiffDialog(entries[chat.project])
  }

  // ---- Safe DOM-only Rich Markdown / Code / Table / Math Renderer ----
  function formatMathText(raw) {
    return raw
      .replace(/\\text\{([^}]*)\}/g, '$1')
      .replace(/\\approx/g, '≈')
      .replace(/\\cdot/g, '·')
      .replace(/\\times/g, '×')
      .replace(/\\Delta/g, 'Δ')
      .replace(/\\le/g, '≤')
      .replace(/\\ge/g, '≥')
      .replace(/\\neq/g, '≠')
      .replace(/\\pm/g, '±')
      .replace(/\\sum/g, '∑')
      .replace(/\\infty/g, '∞')
      .replace(/\\alpha/g, 'α')
      .replace(/\\beta/g, 'β')
      .replace(/\\rightarrow|\\to/g, '→')
      .replace(/\\([a-zA-Z]+)/g, '$1')
      .replace(/\\\s/g, ' ')
  }

  function renderMathSpan(raw, display = false) {
    const cleaned = formatMathText(raw.trim())
    const el = node(display ? 'div' : 'span', '', display ? 'pj-math-block' : 'pj-math-inline')
    // Render subscripts _{...} and superscripts ^{...} safely via DOM nodes
    const tokenRe = /([_^])(?:\{([^}]*)\}|([a-zA-Z0-9]))/g
    let last = 0, m
    while ((m = tokenRe.exec(cleaned))) {
      if (m.index > last) el.append(document.createTextNode(cleaned.slice(last, m.index)))
      el.append(node(m[1] === '_' ? 'sub' : 'sup', m[2] ?? m[3]))
      last = tokenRe.lastIndex
    }
    if (last < cleaned.length) el.append(document.createTextNode(cleaned.slice(last)))
    el.title = raw.trim()
    return el
  }

  function renderInline(parent, text, terms) {
    // Handles **bold**, *italic*, `code`, $inline math$
    const pattern = /(\*\*[^*]+\*\*|\*[^*\n]+\*|`[^`\n]+`|\$(?!\s)[^$\n]+?(?<!\s)\$)/g
    let last = 0, m
    const appendPlain = s => {
      if (!s) return
      if (terms && terms.length) parent.append(highlight(s, terms[0]))
      else parent.append(document.createTextNode(s))
    }
    while ((m = pattern.exec(text))) {
      if (m.index > last) appendPlain(text.slice(last, m.index))
      const tok = m[0]
      if (tok.startsWith('**') && tok.endsWith('**')) {
        const inner = tok.slice(2, -2)
        const strong = node('strong')
        if (terms && terms.length) strong.append(highlight(inner, terms[0]))
        else strong.textContent = inner
        parent.append(strong)
      } else if (tok.startsWith('*') && tok.endsWith('*')) {
        parent.append(node('em', tok.slice(1, -1)))
      } else if (tok.startsWith('`') && tok.endsWith('`')) {
        parent.append(node('code', tok.slice(1, -1), 'pj-inline-code'))
      } else if (tok.startsWith('$') && tok.endsWith('$')) {
        parent.append(renderMathSpan(tok.slice(1, -1), false))
      }
      last = pattern.lastIndex
    }
    if (last < text.length) appendPlain(text.slice(last))
  }

  function appendHighlightedCodeLine(container, line, lang) {
    if (lang === 'diff') {
      const cls = line.startsWith('@@') ? 'hunk' : line.startsWith('+') ? 'add' : line.startsWith('-') ? 'del' : 'ctx'
      container.append(node('div', line || ' ', 'pj-code-line pj-diff-line ' + cls))
      return
    }
    const row = node('div', '', 'pj-code-line')
    if (!line) {
      row.textContent = ' '
      container.append(row)
      return
    }
    if (lang === 'swift' || lang === 'js' || lang === 'ts') {
      const re = /(\/\/.*$|"[^"]*"|\b(?:func|let|var|guard|else|if|try|await|async|throws|throw|return|struct|class|final|private|static|self|Self|nil|true|false|assert|const|import|for|in)\b|\b\d+(?:\.\d+)?\b)/g
      let last = 0, m
      while ((m = re.exec(line))) {
        if (m.index > last) row.append(document.createTextNode(line.slice(last, m.index)))
        const tok = m[0]
        let cls = 'tok-kw'
        if (tok.startsWith('//')) cls = 'tok-com'
        else if (tok.startsWith('"')) cls = 'tok-str'
        else if (/^\d/.test(tok)) cls = 'tok-num'
        row.append(node('span', tok, cls))
        last = re.lastIndex
      }
      if (last < line.length) row.append(document.createTextNode(line.slice(last)))
    } else {
      row.textContent = line
    }
    container.append(row)
  }

  function renderCodeBlock(lang, source) {
    const label = lang ? lang : 'text'
    const copyBtn = button('pj-code-copy', () => {
      ui.copy(source)
      copyBtn.classList.add('copied')
      const span = copyBtn.querySelector('span')
      if (span) span.textContent = tr('Copied', '已复制', 'コピー済')
      setTimeout(() => {
        if (!copyBtn.isConnected) return
        copyBtn.classList.remove('copied')
        if (span) span.textContent = tr('Copy', '复制', 'コピー')
      }, 1300)
    }, icon('copy-icon'), node('span', tr('Copy', '复制', 'コピー')))
    const head = box('pj-line pj-code-head',
      node('span', label, 'pj-code-lang'),
      box('desk-spacer'),
      copyBtn)
    const body = box('pj-code-body')
    for (const line of source.split('\n')) appendHighlightedCodeLine(body, line, lang.toLowerCase())
    return box('pj-code-card', head, body)
  }

  function renderTableBlock(rows, terms) {
    const wrap = box('pj-table-wrap')
    const table = node('table', '', 'pj-table')
    const thead = node('thead')
    const tbody = node('tbody')
    rows.forEach((cells, rIdx) => {
      const trEl = node('tr')
      cells.forEach(cellText => {
        const cell = node(rIdx === 0 ? 'th' : 'td')
        renderInline(cell, cellText.trim(), terms)
        trEl.append(cell)
      })
      if (rIdx === 0) thead.append(trEl)
      else tbody.append(trEl)
    })
    table.append(thead, tbody)
    wrap.append(table)
    return wrap
  }

  function renderRichBody(container, text, terms, streaming = false) {
    container.replaceChildren()
    const lines = text.split('\n')
    let i = 0
    while (i < lines.length) {
      const line = lines[i]
      if (!line.trim()) { i++; continue }

      // Fenced code block
      if (line.trim().startsWith('```')) {
        const lang = line.trim().slice(3).trim()
        const codeLines = []
        i++
        while (i < lines.length && !lines[i].trim().startsWith('```')) {
          codeLines.push(lines[i])
          i++
        }
        if (i < lines.length) i++
        container.append(renderCodeBlock(lang, codeLines.join('\n')))
        continue
      }

      // Display math block $$...$$
      if (line.trim().startsWith('$$')) {
        let mathContent = line.trim().slice(2)
        if (mathContent.endsWith('$$') && mathContent.length >= 2) {
          mathContent = mathContent.slice(0, -2)
          i++
        } else {
          i++
          while (i < lines.length && !lines[i].trim().endsWith('$$')) {
            mathContent += '\n' + lines[i]
            i++
          }
          if (i < lines.length) {
            mathContent += '\n' + lines[i].trim().slice(0, -2)
            i++
          }
        }
        const wrap = box('pj-math-wrap', renderMathSpan(mathContent, true))
        container.append(wrap)
        continue
      }

      // Table block
      if (line.includes('|') && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$/.test(lines[i + 1])) {
        const parseRow = r => r.trim().replace(/^\|/, '').replace(/\|$/, '').split('|')
        const rows = [parseRow(line)]
        i += 2
        while (i < lines.length && lines[i].includes('|') && lines[i].trim()) {
          rows.push(parseRow(lines[i]))
          i++
        }
        container.append(renderTableBlock(rows, terms))
        continue
      }

      // Heading
      const heading = line.match(/^(#{1,3})\s+(.+)$/)
      if (heading) {
        const h = node('div', '', 'pj-md-h pj-md-h' + heading[1].length)
        renderInline(h, heading[2], terms)
        container.append(h)
        i++
        continue
      }

      // Blockquote
      if (line.startsWith('> ')) {
        const bq = box('pj-blockquote')
        const quoteLines = []
        while (i < lines.length && lines[i].startsWith('> ')) {
          quoteLines.push(lines[i].slice(2))
          i++
        }
        renderInline(bq, quoteLines.join(' '), terms)
        container.append(bq)
        continue
      }

      // Unordered list
      if (/^\s*[-*]\s+/.test(line)) {
        const ul = node('ul', '', 'pj-list-md')
        while (i < lines.length && /^\s*[-*]\s+/.test(lines[i])) {
          const li = node('li')
          renderInline(li, lines[i].replace(/^\s*[-*]\s+/, ''), terms)
          ul.append(li)
          i++
        }
        container.append(ul)
        continue
      }

      // Paragraph
      const pLines = []
      while (
        i < lines.length &&
        lines[i].trim() &&
        !lines[i].trim().startsWith('```') &&
        !lines[i].trim().startsWith('$$') &&
        !/^(#{1,3})\s+/.test(lines[i]) &&
        !lines[i].startsWith('> ') &&
        !/^\s*[-*]\s+/.test(lines[i]) &&
        !(lines[i].includes('|') && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}:?/.test(lines[i + 1]))
      ) {
        pLines.push(lines[i])
        i++
      }
      const p = node('p', '', 'pj-md-p')
      renderInline(p, pLines.join('\n'), terms)
      container.append(p)
    }

    if (streaming) {
      const target = container.lastElementChild
      const caret = node('span', '', 'pj-stream-caret')
      caret.setAttribute('aria-hidden', 'true')
      if (target && (target.classList.contains('pj-md-p') || target.classList.contains('pj-blockquote'))) {
        target.append(caret)
      } else if (target && target.classList.contains('pj-list-md') && target.lastElementChild) {
        target.lastElementChild.append(caret)
      } else {
        container.append(caret)
      }
    }
  }

  // ---- Header & SessionToolbar ----
  const statusLabels = []
  if (chat.child) statusLabels.push(tr('Subagent', '子代理', 'サブエージェント'))
  if (chat.archived) statusLabels.push(tr('Archived', '已归档', 'アーカイブ済み'))
  const metaLeft = box('pj-line pj-caption-left',
    symbol(chat.agent),
    node('span', [chat.client, ...statusLabels].join(' · ')))
  const name = node('strong', chat.title, 'pj-title')
  name.title = chat.title
  const header = box('pj-header',
    box('pj-line pj-caption', metaLeft, box('desk-spacer'), node('span', ui.timestamp(chat, true), 'pj-time')),
    name)

  const linkLabel = tr('Link sessions', '关联会话', 'セッションを関連付ける')
  const moveLabel = tr('Move to project', '移到项目', 'プロジェクトに移動')
  const location = node('span', standalone ? ui.standalone : '/Projects/' + chat.project, 'pj-path')
  location.title = location.textContent

  function link(left, right, adding) {
    const peers = paired(left)
    if (adding) peers.add(right)
    else peers.delete(right)
    session.pairs.set(left, peers)
    if (peers.size) ui.links.set(left, peers.values().next().value)
    else ui.links.delete(left)
  }

  function choosePeer() {
    closeLocalPopover()
    const rank = c => paired(chat).has(c) ? 0 : c.project === chat.project ? 1 : 2
    const choices = ui.chats()
      .filter(c => c.agent !== chat.agent && (c.project !== ui.standalone || paired(chat).has(c)))
      .sort((a, b) => rank(a) - rank(b) || a.days - b.days || b.time.localeCompare(a.time))
    const rows = box('pj-list')
    const draw = (text = '') => {
      rows.replaceChildren()
      for (const other of choices) {
        if (!(other.title + ' ' + other.project).toLowerCase().includes(text.trim().toLowerCase())) continue
        const current = paired(chat).has(other)
        const row = button('pj-line pj-choice', () => {
          link(chat, other, !current)
          link(other, chat, !current)
          updateLinkState()
          ui.drawSidebar()
          draw(text)
          rows.querySelector('[data-key="' + other.id + '"]')?.focus({ preventScroll: true })
        }, symbol(other.agent), node('span', other.title), box('desk-spacer'), node('small', other.project))
        row.title = other.title + ' · ' + other.project
        row.setAttribute('aria-pressed', current)
        row.dataset.key = other.id
        if (current) row.append(icon('check'))
        rows.append(row)
      }
      if (!rows.childElementCount) rows.append(node('small', tr('No matching sessions', '没有匹配的会话', '一致するセッションはありません')))
    }
    const search = ui.searchField({ prompt: names.titles, history: false, change: draw, submit: () => rows.querySelector('button')?.focus() })
    draw()
    const intro = node('small', tr(
      'Linking keeps both conversations in place. Links across folders are for navigation only.',
      '关联会保留两条对话的原位置。跨项目关联仅用于快速跳转。',
      '関連付けても両方の会話は元の場所に残ります。フォルダ間のリンクは移動用です。'
    ))
    ui.dialog(linkLabel, box('pj-picker', intro, search.element, rows), { width: 434, height: 378 })
    search.input.focus({ preventScroll: true })
  }

  function chooseFolder() {
    closeLocalPopover()
    const rows = box('pj-list')
    for (const project of [...ui.projects, ui.standalone]) {
      const row = button('pj-line pj-choice', () => {
        chat.project = project
        ui.closePopup()
        ui.openChat(chat)
      }, icon(project === ui.standalone ? 'bubbles' : 'folder'), project, box('desk-spacer'))
      row.disabled = chat.project === project
      if (chat.project === project) row.append(icon('check'))
      rows.append(row)
    }
    const detail = tr('Only the example project changes. Your files stay untouched.', '只移动演示会话，不会更改你的文件。', '移動するのはサンプルの会話だけです。実際のファイルは変更されません。')
    ui.dialog(moveLabel, box('pj-picker', node('small', detail), rows), { width: 410, height: 406 })
  }

  // Linked Sessions Popover (matches SessionToolbar.swift linkedList)
  function openLinkedPopover() {
    const peersList = [...paired(chat)]
    if (!peersList.length) return choosePeer()
    const wrap = box('pj-pop-body')
    const head = box('pj-line pj-pop-head',
      node('strong', tr('Linked sessions', '已关联会话', '関連セッション')),
      box('desk-spacer'),
      button('pj-mini-pill', () => choosePeer(), tr('Link', '关联', 'リンク')))
    wrap.append(head)
    const list = box('pj-pop-list')
    for (const other of peersList) {
      const sameProject = other.project === chat.project
      const jump = button('pj-pop-row', () => {
        closeLocalPopover()
        ui.openChat(other)
      },
        symbol(other.agent),
        box('pj-pop-meta',
          node('strong', other.title),
          node('small', other.client + ' · ' + other.project)),
        node('small', ui.timestamp(other), 'pj-pop-time'))
      const unlink = tool('cross', tr('Unlink session', '取消关联', '関連付けを解除'), () => {
        link(chat, other, false)
        link(other, chat, false)
        updateLinkState()
        ui.drawSidebar()
        if (paired(chat).size) {
          closeLocalPopover()
          openLinkedPopover()
        } else closeLocalPopover(true)
      }, 'pj-unlink')
      const entry = box('pj-pop-entry', box('pj-line pj-pop-row-wrap', jump, unlink))
      const statusText = sameProject
        ? (other.cli ? tr('Codex to CLI only', '仅支持 Codex 调起 CLI', 'Codex から CLI のみ')
          : tr('MCP connected · Ready to hand off', 'MCP 已连接 · 可直接移交', 'MCP 接続済み · 引き継ぎ可能'))
        : tr('Navigation only', '仅用于跳转', '移動のみ')
      const dotCls = sameProject && !other.cli ? 'pj-status-dot ok' : 'pj-status-dot'
      entry.append(box('pj-line pj-pop-status', node('i', '', dotCls), node('small', statusText)))
      list.append(entry)
    }
    wrap.append(list)
    openLocalPopover(pairing, wrap, { width: 356, align: 'right' })
  }

  // Subagents Popover (matches SessionToolbar.swift childList)
  let subagentBtn = null
  function openSubagentsPopover() {
    if (!chat.subagents?.length || !subagentBtn) return
    const wrap = box('pj-pop-body')
    wrap.append(box('pj-line pj-pop-head',
      node('strong', tr('Subagents', '子代理', 'サブエージェント'))))
    const list = box('pj-pop-list')
    for (const sub of chat.subagents) {
      const card = box('pj-pop-entry pj-subagent-card',
        box('pj-line pj-subagent-top',
          node('strong', sub.title),
          box('desk-spacer'),
          node('small', sub.time, 'pj-pop-time')),
        node('small', sub.role, 'pj-subagent-role'),
        node('small', sub.summary, 'pj-subagent-summary'))
      list.append(card)
    }
    wrap.append(list)
    openLocalPopover(subagentBtn, wrap, { width: 344, align: 'left' })
  }

  // Inline Search Bar (matches MessageSearchPanel.swift)
  const messages = box('pj-messages')
  let searchHits = []
  let searchIndex = -1
  let searchQuery = ''
  const searchBar = box('pj-searchbar')
  searchBar.hidden = true
  const searchInput = node('input')
  searchInput.type = 'search'
  searchInput.placeholder = tr('Find in session', '在会话中查找', 'セッション内を検索')
  searchInput.setAttribute('aria-label', searchInput.placeholder)
  const searchCount = node('span', '', 'pj-search-count')
  const searchPrev = tool('up', tr('Previous match', '上一个匹配', '前の一致'), () => stepSearch(-1), 'pj-search-nav')
  const searchNext = tool('down', tr('Next match', '下一个匹配', '次の一致'), () => stepSearch(1), 'pj-search-nav')
  const searchClose = tool('cross', names.close, () => closeSearch(), 'pj-search-nav')
  searchBar.append(icon('magnifier'), searchInput, searchCount, searchPrev, searchNext, searchClose)

  function clearSearchHighlights() {
    searchHits = []
    searchIndex = -1
    messages.querySelectorAll('mark.pj-live-hit').forEach(mark => {
      mark.replaceWith(document.createTextNode(mark.textContent))
    })
    messages.normalize()
  }

  function runInSessionSearch(term) {
    searchQuery = term
    clearSearchHighlights()
    const q = term.trim()
    if (!q) {
      searchCount.textContent = ''
      searchPrev.disabled = searchNext.disabled = true
      return
    }
    const lower = q.toLowerCase()
    const walker = document.createTreeWalker(messages, NodeFilter.SHOW_TEXT)
    const nodes = []
    let n
    while ((n = walker.nextNode())) {
      if (n.parentElement?.closest('.pj-code-copy, .pj-copy, .pj-anno-btn, .pj-chip')) continue
      if (n.nodeValue.toLowerCase().includes(lower)) nodes.push(n)
    }
    for (const textNode of nodes) {
      const value = textNode.nodeValue
      const vLower = value.toLowerCase()
      const frag = document.createDocumentFragment()
      let start = 0, idx
      while ((idx = vLower.indexOf(lower, start)) !== -1) {
        if (idx > start) frag.append(document.createTextNode(value.slice(start, idx)))
        const mark = node('mark', value.slice(idx, idx + q.length), 'pj-live-hit')
        searchHits.push(mark)
        frag.append(mark)
        start = idx + q.length
      }
      if (start < value.length) frag.append(document.createTextNode(value.slice(start)))
      textNode.replaceWith(frag)
    }
    searchPrev.disabled = searchNext.disabled = searchHits.length === 0
    if (searchHits.length) {
      searchIndex = 0
      focusSearchHit()
    } else {
      searchCount.textContent = tr('0 matches', '无匹配', '0 件')
    }
  }

  function focusSearchHit() {
    searchHits.forEach((h, i) => h.classList.toggle('current', i === searchIndex))
    const hit = searchHits[searchIndex]
    if (!hit) return
    searchCount.textContent = (searchIndex + 1) + ' / ' + searchHits.length
    hit.scrollIntoView({ block: 'center', behavior: reducedMotion.matches ? 'instant' : 'smooth' })
  }

  function stepSearch(delta) {
    if (!searchHits.length) return
    searchIndex = (searchIndex + delta + searchHits.length) % searchHits.length
    focusSearchHit()
  }

  function openSearch() {
    closeLocalPopover()
    searchBar.hidden = false
    searchToggle.setAttribute('aria-pressed', 'true')
    searchInput.focus({ preventScroll: true })
    searchInput.select()
  }

  function closeSearch() {
    searchBar.hidden = true
    searchToggle.setAttribute('aria-pressed', 'false')
    clearSearchHighlights()
    searchInput.value = ''
    searchCount.textContent = ''
  }

  searchInput.addEventListener('input', () => runInSessionSearch(searchInput.value))
  searchInput.addEventListener('keydown', e => {
    if (e.key === 'Enter' && !e.isComposing) {
      e.preventDefault()
      stepSearch(e.shiftKey ? -1 : 1)
    }
  })

  const searchToggle = tool('magnifier', tr('Search in session', '在会话中搜索', 'セッション内を検索'), () => {
    if (searchBar.hidden) openSearch()
    else closeSearch()
  }, 'pj-search-toggle')
  searchToggle.setAttribute('aria-pressed', 'false')

  const tools = box('pj-line pj-tools', searchToggle, tool('move-chat', moveLabel, chooseFolder))
  if (['Atlas', 'Orbit'].includes(chat.project)) tools.append(tool('branch', tr('Git changes', 'Git 改动', 'Git の変更'), changes))
  const clientLabel = tr('Open in ', '在原客户端打开 · ', '元のアプリで開く · ') + chat.client
  tools.append(
    tool('open-window', clientLabel, () => ui.announce(tr('The Mac app opens this session in ', 'Mac 应用会在原客户端打开这条会话 · ', 'Mac 版でこの会話を開きます · ') + chat.client)),
    tool('copy-icon', tr('Copy session link', '复制会话链接', 'セッションリンクをコピー'), () => ui.copy(ui.chatURL(chat))))
  const pairing = tool('link', linkLabel, openLinkedPopover)
  pairing.setAttribute('aria-haspopup', 'dialog')
  pairing.setAttribute('aria-expanded', 'false')
  if (!chat.child && !chat.archived && !chat.cli) tools.append(pairing)

  function updateLinkState() {
    const count = paired(chat).size
    pairing.classList.toggle('linked', count > 0)
    const tip = count
      ? tr('Linked sessions', '已关联会话', '関連セッション') + ' · ' + count
      : linkLabel
    named(pairing, tip)
  }
  updateLinkState()

  header.append(box('pj-line pj-location', icon(standalone ? 'bubbles' : 'folder'), location, box('desk-spacer'), tools))

  // Relationships row (Subagents / Parent session)
  if (chat.subagents?.length || chat.child) {
    const rel = box('pj-line pj-relationships')
    if (chat.child) {
      const parentChat = ui.chats().find(c => c.project === chat.project && c.agent === chat.agent)
      if (parentChat) {
        rel.append(button('pj-rel-btn', () => ui.openChat(parentChat),
          miniIcon('parent'), node('span', tr('Parent session', '父会话', '親セッション'))))
      }
    }
    if (chat.subagents?.length) {
      subagentBtn = button('pj-rel-btn', openSubagentsPopover,
        miniIcon('subagents'),
        node('span', tr('Subagents', '子代理', 'サブエージェント') + ' · ' + chat.subagents.length))
      subagentBtn.setAttribute('aria-haspopup', 'dialog')
      subagentBtn.setAttribute('aria-expanded', 'false')
      rel.append(subagentBtn)
    }
    header.append(rel)
  }
  header.append(searchBar)

  // ---- Transcript Area & Jump-to-latest ----
  const messagesWrap = box('pj-messages-wrap', messages)
  const jumpLatest = tool('cross', tr('Jump to latest', '跳到最新', '最新へ移動'), () => {
    messages.scrollTo({ top: messages.scrollHeight, behavior: reducedMotion.matches ? 'instant' : 'smooth' })
  }, 'pj-jump-latest')
  jumpLatest.replaceChildren(miniIcon('down-arrow'))
  jumpLatest.hidden = true
  messagesWrap.append(jumpLatest)

  let stickToBottom = true
  let programmaticScroll = false
  messages.addEventListener('wheel', e => {
    if (e.deltaY < 0) stickToBottom = false
  }, { passive: true })
  messages.addEventListener('scroll', () => {
    const dist = messages.scrollHeight - messages.scrollTop - messages.clientHeight
    if (!programmaticScroll) {
      stickToBottom = dist < 44
    }
    jumpLatest.hidden = dist < 110
  })

  function scrollToBottom(force = false) {
    if (!force && !stickToBottom) return
    programmaticScroll = true
    messages.scrollTop = messages.scrollHeight
    jumpLatest.hidden = true
    requestAnimationFrame(() => {
      if (messages.isConnected && stickToBottom) {
        messages.scrollTop = messages.scrollHeight
      }
      programmaticScroll = false
    })
  }

  // ---- Thinking / Tool Trace Builder ----
  function buildTracePanel(steps, { open = false, running = false, duration = '' } = {}) {
    const wrap = box('pj-trace' + (running ? ' is-running' : ''))
    const list = box('pj-trace-list')
    list.hidden = !open
    const titleSpan = node('span', '')
    const chevron = miniIcon('chevron')
    chevron.classList.add('pj-trace-chevron')
    const spinner = node('i', '', 'pj-trace-spinner')
    const toggleBtn = button('pj-line pj-trace-toggle', () => {
      list.hidden = !list.hidden
      toggleBtn.setAttribute('aria-expanded', String(!list.hidden))
    }, spinner, titleSpan, chevron)
    toggleBtn.setAttribute('aria-expanded', String(open))
    wrap.append(toggleBtn, list)

    const updateSummary = (text) => { titleSpan.textContent = text }
    const setRunning = (flag, labelText) => {
      wrap.classList.toggle('is-running', flag)
      if (labelText) titleSpan.textContent = labelText
    }
    const setOpen = (flag) => {
      list.hidden = !flag
      toggleBtn.setAttribute('aria-expanded', String(flag))
    }
    const addStep = (step, done = true) => {
      const iconKind = step.kind === 'read' ? 'file' : step.kind === 'test' ? 'test' : step.kind === 'diff' ? 'diff' : step.kind === 'peer' ? 'commit' : 'think'
      const dot = box('pj-step-state', done ? icon('check') : node('i', '', 'pj-step-pulse'))
      const row = box('pj-line pj-trace-step' + (done ? ' is-done' : ' is-active'),
        dot,
        miniIcon(iconKind),
        node('span', step.label, 'pj-step-label'),
        node('code', step.target, 'pj-step-target'),
        box('desk-spacer'),
        node('small', done ? (step.duration || '') : '…', 'pj-step-dur'))
      list.append(row)
      return row
    }
    const markStepDone = (row, step) => {
      row.classList.remove('is-active')
      row.classList.add('is-done')
      row.querySelector('.pj-step-state')?.replaceChildren(icon('check'))
      const dur = row.querySelector('.pj-step-dur')
      if (dur) dur.textContent = step.duration || ''
    }

    if (steps && steps.length) {
      for (const s of steps) addStep(s, true)
      updateSummary(duration
        ? tr('Thought for ' + duration + ' · ' + steps.length + ' steps',
          '思考 ' + duration + ' · ' + steps.length + ' 个步骤',
          duration + ' 思考 · ' + steps.length + ' ステップ')
        : tr(steps.length + ' steps', steps.length + ' 个步骤', steps.length + ' ステップ'))
    }
    return { element: wrap, addStep, markStepDone, updateSummary, setRunning, setOpen }
  }

  // ---- Annotation Pill ----
  function buildAnnotationPill(annotations) {
    const nums = annotations.map(a => a.number).join(', ')
    const btn = button('pj-anno-btn', () => {
      const body = box('pj-pop-body pj-anno-pop')
      for (const a of annotations) {
        const quote = box('pj-anno-item',
          box('pj-anno-quote', annotations.length > 1 ? node('span', String(a.number), 'pj-anno-num') : '', node('span', a.text)))
        if (a.comment) quote.append(node('div', a.comment, 'pj-anno-comment'))
        body.append(quote)
      }
      openLocalPopover(btn, body, { width: 304, align: 'left' })
    }, miniIcon('quote'), node('span', nums))
    btn.title = tr('View annotations', '查看批注', '注釈を表示')
    btn.setAttribute('aria-haspopup', 'dialog')
    btn.setAttribute('aria-expanded', 'false')
    return btn
  }

  // ---- Message Builder ----
  let matchEl = null
  function renderChips(chips, diff) {
    const row = box('pj-line pj-chips')
    for (const c of chips) {
      const clickable = (c.kind === 'diff' && diff)
      const el = clickable
        ? button('pj-chip pj-chip-' + c.kind, () => openDiffDialog(diff), miniIcon(c.kind), node('span', c.label))
        : box('pj-chip pj-chip-' + c.kind, miniIcon(c.kind), node('span', c.label))
      row.append(el)
    }
    return row
  }

  function addMessage(role, value, turnIndex, extras = {}) {
    const question = role === 'question'
    const line = box('pj-message ' + (question ? 'pj-question' : 'pj-reply'))
    const headerRow = box('pj-line pj-msg-head')
    if (!question) {
      headerRow.append(node('small', chat.agent, 'pj-caption'))
      if (extras.annotations?.length) headerRow.append(buildAnnotationPill(extras.annotations))
      if (extras.time) headerRow.append(node('small', extras.time, 'pj-msg-time'))
      line.append(headerRow)
    }
    if (!question && extras.trace) line.append(extras.trace)

    const body = box('pj-text')
    const rawValue = extras.rich || value
    const isHit = turnIndex === ui.hit?.turn && role === ui.hit.role
    if (isHit) {
      matchEl = body
      body.textContent = ''
      body.append(highlight(value, ui.hit.term || ''))
      body.classList.add('pj-match')
    } else if (!question && extras.rich) {
      body.classList.add('pj-rich')
      renderRichBody(body, rawValue, null, !!extras.streaming)
    } else {
      body.textContent = value
    }

    const copyBtn = tool('copy-icon', tr('Copy message', '复制消息', 'メッセージをコピー'), () => ui.copy(value), 'pj-copy')
    line.append(body, copyBtn)

    let chipsRow = null
    if (!question && extras.chips?.length) {
      chipsRow = renderChips(extras.chips, extras.diff)
      line.append(chipsRow)
    }
    let actionsRow = null
    if (!question && extras.actions) {
      actionsRow = extras.actions
      line.append(actionsRow)
    }
    messages.append(line)
    return { line, body, headerRow, copyBtn, chipsRow, actionsRow }
  }

  // Render historical turns
  for (const [index, turn] of chat.turns.entries()) {
    if (turn.question) addMessage('question', turn.question, index)
    if (turn.reply) {
      const trace = turn.thinking ? buildTracePanel(turn.thinking.steps, { open: false, duration: turn.thinking.duration }).element : null
      addMessage('reply', turn.reply, index, {
        rich: turn.rich,
        trace,
        annotations: turn.annotations,
        chips: turn.chips,
        diff: turn.diff
      })
    }
  }

  page.append(header, messagesWrap)

  // ---- Composer & Cursor-style Live Interactive Session Demo ----
  const state = session.drafts.get(chat) || {
    model: chat.agent === 'Antigravity' ? '1-2' : '1-2',
    text: '',
    sent: [],
    extraTokens: 0
  }
  session.drafts.set(chat, state)

  // Replay previously sent demo turns stored on this session draft
  const baseTokens = chat.sessionTokens || { input: 6400, output: 1420, cached: 3100 }
  const totalTokens = () => baseTokens.input + baseTokens.output + (state.extraTokens || 0)
  const formatTokens = n => (n >= 1000 ? (n / 1000).toFixed(1) + 'k' : String(n))

  let demoTimers = []
  let demoRunning = false
  let demoCancelToken = 0
  let lastPresetIndex = 0
  let tokenReadout = null
  let replayPill = null
  let handoffPill = null
  let input = null
  let sendBtn = null
  let modelsMenu = null
  let presetStrip = null

  function schedule(fn, delay) {
    const id = setTimeout(() => {
      demoTimers = demoTimers.filter(t => t !== id)
      fn()
    }, delay)
    demoTimers.push(id)
    return id
  }

  function clearTimers() {
    demoCancelToken++
    for (const id of demoTimers) clearTimeout(id)
    demoTimers = []
  }

  function setStreamingUI(active) {
    demoRunning = active
    if (!sendBtn) return
    sendBtn.classList.toggle('is-streaming', active)
    if (active) {
      sendBtn.disabled = false
      sendBtn.replaceChildren(miniIcon('stop'))
      named(sendBtn, tr('Stop generating', '停止生成', '生成を停止'))
    } else {
      sendBtn.replaceChildren(icon('flight'))
      named(sendBtn, tr('Send to this session', '发送到当前会话', 'このセッションに送信'))
      syncComposer()
    }
    if (presetStrip) {
      presetStrip.querySelectorAll('.pj-preset').forEach(btn => { btn.disabled = active })
    }
  }

  function stopDemo() {
    if (!demoRunning && !demoTimers.length) return
    clearTimers()
    // Remove any active blinking caret in the transcript
    messages.querySelectorAll('.pj-stream-caret').forEach(c => c.remove())
    messages.querySelectorAll('.pj-trace.is-running').forEach(t => {
      t.classList.remove('is-running')
      const span = t.querySelector('.pj-trace-toggle span')
      if (span) span.textContent = tr('Stopped', '已停止', '停止しました')
    })
    setStreamingUI(false)
  }

  function animateTokenDelta(delta) {
    const start = totalTokens()
    state.extraTokens = (state.extraTokens || 0) + delta
    const end = totalTokens()
    if (!tokenReadout) return
    if (reducedMotion.matches) {
      tokenReadout.textContent = formatTokens(end) + ' ' + tr('ctx', '上下文', 'コンテキスト')
      return
    }
    const startTime = performance.now()
    const dur = 420
    const tick = now => {
      if (!tokenReadout.isConnected) return
      const p = Math.min(1, (now - startTime) / dur)
      const val = Math.round(start + (end - start) * (1 - Math.pow(1 - p, 3)))
      tokenReadout.textContent = formatTokens(val) + ' ' + tr('ctx', '上下文', 'コンテキスト')
      if (p < 1) requestAnimationFrame(tick)
    }
    requestAnimationFrame(tick)
  }

  function buildReplyActions(preset) {
    const row = box('pj-line pj-reply-actions')
    row.append(button('pj-action-link', () => ui.copy(preset.reply.replace(/```[\w]*\n?/g, '')),
      icon('copy-icon'), node('span', tr('Copy', '复制', 'コピー'))))
    if (preset.diff) {
      row.append(button('pj-action-link', () => openDiffDialog(preset.diff),
        miniIcon('diff'), node('span', tr('Inspect diff', '查看差异', '差分を表示'))))
    }
    const peer = paired(chat).values().next().value
    if (peer && (preset.handoff || true)) {
      row.append(button('pj-action-link pj-handoff-action', () => ui.openChat(peer),
        symbol(peer.agent), node('span', tr('Open linked ' + peer.agent, '打开关联的 ' + peer.agent, '関連 ' + peer.agent + ' を開く'))))
    }
    row.append(button('pj-action-link', () => replayLast(),
      miniIcon('replay'), node('span', tr('Replay', '重播', 'もう一度'))))
    return row
  }

  function renderStoredDemoTurn(entry) {
    addMessage('question', entry.prompt, -1)
    const trace = entry.steps?.length
      ? buildTracePanel(entry.steps, { open: false, duration: entry.duration || '1.1s' }).element
      : null
    addMessage('reply', entry.reply, -1, {
      rich: entry.reply,
      trace,
      chips: entry.chips,
      diff: entry.diff,
      annotations: entry.annotations,
      actions: buildReplyActions(entry)
    })
  }

  // Restore any already-sent live demo messages for this session
  for (const entry of state.sent) {
    if (typeof entry === 'string') addMessage('question', entry, -1)
    else renderStoredDemoTurn(entry)
  }

  function syncComposer() {
    if (!input || !sendBtn) return
    state.text = input.value
    if (!demoRunning) sendBtn.disabled = !input.value.trim()
  }

  function runPresetObject(preset, { animateTyping = true, isReplay = false } = {}) {
    stopDemo()
    const myToken = ++demoCancelToken
    const alive = () => myToken === demoCancelToken && page.isConnected
    const fast = reducedMotion.matches

    if (isReplay && presetStrip) {
      // Remove previous identical demo pair if replaying from bottom so transcript stays crisp
      const lastTwo = [...messages.querySelectorAll('.pj-message')].slice(-2)
      if (lastTwo.length === 2 && lastTwo[0].classList.contains('pj-question') && lastTwo[1].classList.contains('pj-reply')) {
        lastTwo.forEach(el => el.remove())
        if (state.sent.length && typeof state.sent.at(-1) === 'object') state.sent.pop()
      }
    }

    setStreamingUI(true)
    stickToBottom = true

    const startTurn = () => {
      if (!alive()) return
      input.value = ''
      syncComposer()
      addMessage('question', preset.prompt, -1)
      scrollToBottom(true)

      const trace = buildTracePanel([], { open: !fast, running: !fast })
      const replyNode = addMessage('reply', '', -1, {
        trace: trace.element,
        annotations: null
      })
      replyNode.body.classList.add('pj-rich')

      const totalSteps = preset.steps?.length || 0
      let totalDur = 0
      if (preset.steps) {
        for (const s of preset.steps) totalDur += parseFloat(s.duration || '0.35') || 0.35
      }
      const durText = totalDur.toFixed(1) + 's'

      const finishStream = () => {
        if (!alive()) return
        renderRichBody(replyNode.body, preset.reply, null, false)
        if (preset.annotations?.length) {
          replyNode.headerRow.insertBefore(buildAnnotationPill(preset.annotations), replyNode.headerRow.children[1] || null)
        }
        if (preset.chips?.length) {
          replyNode.line.append(renderChips(preset.chips, preset.diff))
        }
        replyNode.line.append(buildReplyActions(preset))
        trace.setRunning(false, tr(
          'Thought for ' + durText + ' · ' + totalSteps + ' steps',
          '思考 ' + durText + ' · ' + totalSteps + ' 个步骤',
          durText + ' 思考 · ' + totalSteps + ' ステップ'
        ))
        trace.setOpen(false)
        state.sent.push({ ...preset, duration: durText })
        animateTokenDelta((preset.tokens?.input || 400) + (preset.tokens?.output || 300))
        if (replayPill) replayPill.hidden = false
        if (handoffPill && paired(chat).size) handoffPill.hidden = false
        setStreamingUI(false)
        scrollToBottom()
      }

      const startStreamingText = () => {
        if (!alive()) return
        if (fast) {
          for (const s of (preset.steps || [])) trace.addStep(s, true)
          finishStream()
          return
        }
        trace.setRunning(true, tr('Writing reply…', '正在输出回复…', '回答を生成中…'))
        const full = preset.reply
        let pos = 0
        const chunk = () => {
          if (!alive()) return
          const stepSize = Math.max(5, Math.min(18, Math.ceil(full.length / 44)))
          pos = Math.min(full.length, pos + stepSize)
          renderRichBody(replyNode.body, full.slice(0, pos), null, pos < full.length)
          scrollToBottom()
          if (pos < full.length) {
            schedule(chunk, 24)
          } else {
            finishStream()
          }
        }
        chunk()
      }

      if (fast || !totalSteps) {
        startStreamingText()
      } else {
        trace.setRunning(true, tr('Thinking…', '思考中…', '思考中…'))
        let sIdx = 0
        const nextStep = () => {
          if (!alive()) return
          if (sIdx >= totalSteps) {
            schedule(startStreamingText, 120)
            return
          }
          const step = preset.steps[sIdx]
          trace.setRunning(true, step.label + ' ' + step.target + '…')
          const row = trace.addStep(step, false)
          scrollToBottom()
          schedule(() => {
            if (!alive()) return
            trace.markStepDone(row, step)
            sIdx++
            schedule(nextStep, 110)
          }, 340)
        }
        schedule(nextStep, 140)
      }
    }

    if (!animateTyping || fast) {
      startTurn()
    } else {
      const prompt = preset.prompt
      let i = 0
      input.value = ''
      input.focus({ preventScroll: true })
      const typeNext = () => {
        if (!alive()) return
        const inc = Math.max(2, Math.ceil(prompt.length / 26))
        i = Math.min(prompt.length, i + inc)
        input.value = prompt.slice(0, i)
        syncComposer()
        if (i < prompt.length) schedule(typeNext, 20)
        else schedule(startTurn, 180)
      }
      typeNext()
    }
  }

  let presets = []
  function runPreset(index = 0, isReplay = false) {
    if (!presets.length) return
    const safeIdx = Math.max(0, Math.min(presets.length - 1, index))
    lastPresetIndex = safeIdx
    runPresetObject(presets[safeIdx], { animateTyping: true, isReplay })
  }
  function replayLast() {
    runPreset(lastPresetIndex, true)
  }

  if (!chat.archived && !chat.child && !chat.cli) {
    presets = typeof getSessionDemoPresets === 'function' ? getSessionDemoPresets(chat, ui) : []
    const peer = paired(chat).values().next().value

    // Cursor-style preset prompt pills strip above the composer
    presetStrip = box('pj-line pj-presets')
    presetStrip.setAttribute('aria-label', tr('Try a sample prompt', '点击试用示例提问', 'サンプルプロンプトを試す'))
    presets.forEach((p, idx) => {
      const chip = button('pj-preset', () => runPreset(idx),
        miniIcon(p.handoff ? 'commit' : 'sparkle'),
        node('span', p.label))
      chip.title = p.prompt
      presetStrip.append(chip)
    })

    replayPill = button('pj-preset pj-preset-replay', () => replayLast(),
      miniIcon('replay'),
      node('span', tr('Replay', '重播', 'もう一度')))
    replayPill.hidden = !state.sent.length
    presetStrip.append(replayPill)

    if (peer) {
      handoffPill = button('pj-preset pj-preset-peer', () => ui.openChat(peer),
        symbol(peer.agent),
        node('span', peer.agent))
      handoffPill.title = tr('Jump to linked session: ', '跳转到关联会话：', '関連セッションへ移動：') + peer.title
      handoffPill.hidden = !state.sent.length
      presetStrip.append(handoffPill)
    }

    input = node('textarea')
    input.rows = 1
    input.maxLength = 800
    input.placeholder = tr('Reply in ', '回复到 ', '返信先 · ') + chat.client
    input.setAttribute('aria-label', input.placeholder)
    input.value = state.text

    const submit = () => {
      if (demoRunning) {
        stopDemo()
        return
      }
      const text = input.value.trim()
      if (!text) return
      const custom = typeof buildFreeTextDemoPreset === 'function'
        ? buildFreeTextDemoPreset(chat, text, ui)
        : {
          id: 'custom', prompt: text, tokens: { input: 240, output: 180 },
          steps: [{ kind: 'think', label: tr('Drafting', '构思中', '作成中'), target: chat.agent, duration: '0.3s' }],
          reply: tr('Demo only. Nothing was sent to ' + chat.client + '.', '仅演示，未实际发送到 ' + chat.client + '。', 'デモのため ' + chat.client + ' には送信されていません。')
        }
      runPresetObject(custom, { animateTyping: false })
    }

    sendBtn = tool('flight', tr('Send to this session', '发送到当前会话', 'このセッションに送信'), submit, 'pj-send')
    input.addEventListener('input', syncComposer)
    input.addEventListener('keydown', event => {
      if (event.key === 'Enter' && !event.shiftKey && !event.isComposing) {
        event.preventDefault()
        submit()
      }
    })

    tokenReadout = node('span', formatTokens(totalTokens()) + ' ' + tr('ctx', '上下文', 'コンテキスト'), 'pj-token-count')
    tokenReadout.title = tr('Estimated session context (demo)', '演示会话上下文估算', '推定セッションコンテキスト（デモ）')
    modelsMenu = ensembleModelMenu(ui, chat.agent, state)
    const composer = box('pj-composer',
      input,
      box('pj-line pj-controls',
        tokenReadout,
        node('span', tr('Demo only', '仅演示', 'デモのみ'), 'pj-demo-tag'),
        box('desk-spacer'),
        modelsMenu,
        sendBtn))
    syncComposer()

    page.append(box('pj-composer-area', presetStrip, composer))
  }

  ui.setHeader({ crumb: chat.project })
  main.append(page)

  // Expose cross-file live demo hooks (per @auditor contract)
  ui.cleanup = () => {
    stopDemo()
    closeLocalPopover()
    document.removeEventListener('pointerdown', onDocPointer)
  }
  ui.sessionDemo = {
    playPreset: (index = 0) => runPreset(index),
    replay: () => replayLast(),
    stop: stopDemo
  }

  requestAnimationFrame(() => {
    if (!page.isConnected) return
    if (matchEl) messages.scrollTop = matchEl.offsetTop - (messages.clientHeight - matchEl.offsetHeight) / 2
    else scrollToBottom(true)
  })
}
