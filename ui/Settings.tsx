import React, { useCallback, useEffect, useId, useLayoutEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { createRoot } from 'react-dom/client'

type Options = Record<string, any>
type Message = {
  options: Options
  defaults: Options
  accounts: Record<string, string>
  summary: Options
  locked: boolean
  busy: boolean
  status: Record<string, string>
  version: string
}
declare global {
  interface Window {
    ipc: { postMessage: (s: string) => void }
    receive: (v: any) => void
  }
}
const send = (action: string, payload: Options = {}) =>
  window.ipc.postMessage(JSON.stringify({ action, ...payload }))
const pages = [
  ['Обзор', 'space_dashboard'],
  ['Статус-бар', 'top_panel_open'],
  ['Внешний вид', 'palette'],
  ['Задачи', 'checklist'],
  ['Pull requests', 'merge'],
  ['Агенты', 'smart_toy'],
  ['Уведомления', 'notifications'],
  ['Подключения', 'link'],
]
const services = {
  jira: ['Jira', 'task_alt'],
  bitbucket: ['Bitbucket', 'account_tree'],
  jenkins: ['Jenkins', 'deployed_code'],
}
const names = {
  codex: 'Codex Desktop',
  'codex-cli': 'Codex CLI',
  antigravity: 'Antigravity',
  hermes: 'Hermes',
  zai: 'Z.ai',
  opencode: 'OpenCode',
  claude: 'Claude Code',
  gemini: 'Gemini CLI',
  copilot: 'Copilot CLI',
  other: 'Другие',
}
const states = {
  waiting: 'Ждут ответа',
  running: 'Работают',
  ready: 'Готовы к разбору',
  unread: 'Непрочитанные',
  failed: 'Ошибки',
  read: 'Просмотренные',
  unknown: 'Без статуса',
  archived: 'В архиве',
}
const events = {
  notifyBuildFailure: 'Сборка упала',
  notifyBuildSuccess: 'Сборка прошла',
  notifyReview: 'Изменилось ревью',
  notifyApprovalReached: 'Набраны одобрения PR',
  notifyAgentWaiting: 'Агент ждёт ответа',
  notifyAgentDone: 'Агент закончил работу',
}
const limitSources = {
  codex: 'Codex',
  antigravity: 'Antigravity',
}
const channels = { bar: 'В панели', desktop: 'В системе', history: 'История' }
const keys = [
  ['refreshMinutes'],
  [
    'barStyle',
    'barIssues',
    'barIssueMode',
    'barPrs',
    'barPrMode',
    'barAgents',
    'barAgentMode',
    'barAttention',
  ],
  ['density', 'animateTabs', 'rememberTab', 'prioritize'],
  ['groupMode', 'showTodo', 'showActive', 'showReview', 'showBlocked', 'showDone'],
  ['showDrafts', 'approvalMode', 'approvalTarget'],
  [
    'showAgents',
    'showNested',
    'showOrchestrated',
    'showUnlinked',
    'hiddenProviders',
    'hiddenStates',
    'showNames',
    'showModel',
    'showAgentState',
    'showActivity',
    'showProject',
    'showBranch',
    'limitProviders',
  ],
  ['delivery', 'noticeSeconds'],
  [],
]
const Icon = ({ name }: { name: string }) => <i aria-hidden="true">{name}</i>
function SprintMark({ compact = false }) {
  const size = compact ? 16 : 31
  const ice = useId()
  return (
    <svg viewBox="256 256 512 512" width={size} height={size} aria-hidden="true">
      <defs>
        <linearGradient id={ice} x1=".35" y1="0" x2=".68" y2="1">
          <stop offset="0" stopColor="#d9edff" />
          <stop offset=".44" stopColor="#71baff" />
          <stop offset="1" stopColor="#317ed3" />
        </linearGradient>
      </defs>
      {[0, 45, 90, 135, 180, 225, 270, 315].map((angle) => (
        <path
          key={angle}
          transform={`rotate(${angle} 512 512)`}
          fill={compact ? 'var(--accent)' : angle === 0 ? `url(#${ice})` : 'var(--fg)'}
          opacity={compact && angle !== 0 ? 0.7 : 1}
          d="M619.04 310.69 Q625.61 298.33 637.78 305.25 A242 242 0 0 1 718.75 386.22 Q725.67 398.39 713.31 404.96 L676.23 424.68 Q663.87 431.25 656.8 419.17 A172 172 0 0 0 604.83 367.2 Q592.75 360.13 599.32 347.77Z"
        />
      ))}
    </svg>
  )
}
function Preview({ o, s }: { o: Options; s: Options }) {
  const detail = o.barStyle === 'detail',
    only = o.barStyle === 'attention'
  const metrics = only
    ? [['error_outline', 'К разбору', s.needsAttention]]
    : [
        o.barIssues && ['sprint', 'Задачи', s.jira?.synced ? s.barIssues : '–'],
        o.barPrs && [
          o.barPrMode === 'failed' ? 'build' : 'merge',
          'PR',
          s.bitbucket?.synced ? s.barPrs : '–',
        ],
        o.barAgents && o.showAgents && ['smart_toy', 'AI', s.barAgents],
        o.barAttention && ['error_outline', '', s.needsAttention],
      ].filter(Boolean)
  return (
    <div className="preview" aria-label="Предпросмотр статус-бара">
      <div className="bar">
        <span className="mark">
          <Icon name="layers" />
        </span>
        <span className="desks">1　2　3</span>
        <span className="metrics">
          {metrics.length ? (
            metrics.map(([icon, name, value]) => (
              <span key={icon} className={icon === 'error_outline' && value ? 'warn' : ''}>
                {icon === 'sprint' ? <SprintMark compact /> : <Icon name={icon} />}
                {(only || detail) && name} {value}
              </span>
            ))
          ) : (
            <SprintMark compact />
          )}
        </span>
        <span className="tray">
          <Icon name="wifi" />
          <Icon name="volume_up" />
          <Icon name="battery_full" />
        </span>
      </div>
    </div>
  )
}
function NumberInput({ value, label, min, max, save }) {
  const [v, set] = useState(String(value))
  useEffect(() => set(String(value)), [value])
  function commit() {
    const parsed = Number(v)
    const n = v.trim() && Number.isFinite(parsed) ? Math.min(max, Math.max(min, Math.round(parsed))) : value
    set(String(n))
    if (n !== value) save(n)
  }
  return (
    <input
      aria-label={label}
      type="number"
      value={v}
      min={min}
      max={max}
      onChange={(e) => {
        const next = e.target.value
        set(next)
        if (next.trim() !== '' && +next >= min && +next <= max && Number.isInteger(+next)) save(+next)
      }}
      onBlur={commit}
      onKeyDown={(e) => {
        if (e.key === 'Enter' || e.key === 'Escape') e.currentTarget.blur()
      }}
    />
  )
}
type MenuPos = {
  left: number
  top?: number
  bottom?: number
  minWidth: number
  maxWidth: number
  maxHeight: number
  placement: 'below' | 'above'
}
type SelectProps = {
  label: string
  description?: string
  value: string
  choices: Record<string, string>
  disabled?: boolean
  animate?: boolean
  onChange: (value: string) => void
}
function Select({
  label,
  description = '',
  value,
  choices,
  disabled = false,
  animate = true,
  onChange,
}: SelectProps) {
  const entries = Object.entries(choices)
  const selectedIndex = Math.max(
    0,
    entries.findIndex(([v]) => v === value),
  )
  const currentLabel = choices[value] ?? entries[0]?.[1] ?? ''
  const [open, setOpen] = useState(false)
  const [activeIndex, setActiveIndex] = useState(selectedIndex)
  const [pos, setPos] = useState<MenuPos | null>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const labelRef = useRef<HTMLLabelElement>(null)
  const menuRef = useRef<HTMLDivElement>(null)
  const baseId = useId()
  const labelId = baseId + '-label'
  const triggerId = baseId + '-trigger'
  const valueId = baseId + '-value'
  const menuId = baseId + '-menu'

  useEffect(() => {
    if (disabled) setOpen(false)
  }, [disabled])

  const updatePosition = useCallback(() => {
    const trigger = triggerRef.current
    const menu = menuRef.current
    if (!trigger || !menu) return
    const rect = trigger.getBoundingClientRect()
    const scroller = trigger.closest('.scroll')
    if (scroller) {
      const sRect = scroller.getBoundingClientRect()
      if (rect.bottom <= sRect.top || rect.top >= sRect.bottom) {
        setOpen(false)
        return
      }
    }
    const gap = 6
    const margin = 10
    const vw = window.innerWidth
    const vh = window.innerHeight
    const spaceBelow = Math.max(0, vh - rect.bottom - gap - margin)
    const spaceAbove = Math.max(0, rect.top - gap - margin)
    const naturalHeight = Math.min(menu.scrollHeight + 2, 280)
    const placement: 'below' | 'above' =
      spaceBelow >= naturalHeight || spaceBelow >= spaceAbove ? 'below' : 'above'
    const maxHeight = Math.max(44, Math.min(280, placement === 'below' ? spaceBelow : spaceAbove))
    const maxWidth = Math.max(120, vw - margin * 2)
    const minWidth = Math.min(maxWidth, Math.max(rect.width, 166))
    const measuredWidth = Math.min(maxWidth, Math.max(minWidth, menu.scrollWidth + 2))
    let left = rect.right - measuredWidth
    if (left < margin) left = margin
    if (left + measuredWidth > vw - margin) left = Math.max(margin, vw - margin - measuredWidth)
    setPos(
      placement === 'below'
        ? {
            left,
            top: Math.max(margin, rect.bottom + gap),
            minWidth,
            maxWidth,
            maxHeight,
            placement,
          }
        : {
            left,
            bottom: Math.max(margin, vh - rect.top + gap),
            minWidth,
            maxWidth,
            maxHeight,
            placement,
          },
    )
  }, [])

  useLayoutEffect(() => {
    if (!open) {
      setPos(null)
      return
    }
    updatePosition()
  }, [open, updatePosition])

  useEffect(() => {
    if (!open) return
    const onOutside = (e: MouseEvent) => {
      const target = e.target as Node | null
      if (
        !target ||
        triggerRef.current?.contains(target) ||
        menuRef.current?.contains(target) ||
        labelRef.current?.contains(target)
      ) {
        return
      }
      setOpen(false)
    }
    const onWindowKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault()
        e.stopPropagation()
        setOpen(false)
        triggerRef.current?.focus()
      }
    }
    const onScroll = (e: Event) => {
      if (menuRef.current && e.target instanceof Node && menuRef.current.contains(e.target)) return
      updatePosition()
    }
    const onBlur = () => setOpen(false)
    window.addEventListener('mousedown', onOutside, true)
    window.addEventListener('keydown', onWindowKey, true)
    window.addEventListener('scroll', onScroll, true)
    window.addEventListener('resize', updatePosition)
    window.addEventListener('blur', onBlur)
    return () => {
      window.removeEventListener('mousedown', onOutside, true)
      window.removeEventListener('keydown', onWindowKey, true)
      window.removeEventListener('scroll', onScroll, true)
      window.removeEventListener('resize', updatePosition)
      window.removeEventListener('blur', onBlur)
    }
  }, [open, updatePosition])

  useEffect(() => {
    if (!open) return
    menuRef.current
      ?.querySelector<HTMLElement>(`[data-index="${activeIndex}"]`)
      ?.scrollIntoView({ block: 'nearest' })
  }, [open, activeIndex])

  function openMenu(index = selectedIndex) {
    if (disabled || !entries.length) return
    setActiveIndex(Math.min(entries.length - 1, Math.max(0, index)))
    setOpen(true)
  }

  function commit(next: string) {
    if (next !== value) onChange(next)
    setOpen(false)
    triggerRef.current?.focus()
  }

  function onKeyDown(e: React.KeyboardEvent<HTMLElement>) {
    if (disabled || !entries.length) return
    if (!open) {
      if (e.key === 'ArrowDown' || e.key === 'Enter' || e.key === ' ') {
        e.preventDefault()
        openMenu(selectedIndex)
      } else if (e.key === 'ArrowUp') {
        e.preventDefault()
        openMenu(selectedIndex)
      } else if (e.key === 'Home') {
        e.preventDefault()
        openMenu(0)
      } else if (e.key === 'End') {
        e.preventDefault()
        openMenu(entries.length - 1)
      }
      return
    }
    if (e.key === 'ArrowDown') {
      e.preventDefault()
      setActiveIndex((i) => Math.min(entries.length - 1, i + 1))
    } else if (e.key === 'ArrowUp') {
      e.preventDefault()
      setActiveIndex((i) => Math.max(0, i - 1))
    } else if (e.key === 'Home' || e.key === 'PageUp') {
      e.preventDefault()
      setActiveIndex(0)
    } else if (e.key === 'End' || e.key === 'PageDown') {
      e.preventDefault()
      setActiveIndex(entries.length - 1)
    } else if (e.key === 'Enter' || e.key === ' ') {
      e.preventDefault()
      const entry = entries[activeIndex]
      if (entry) commit(entry[0])
    } else if (e.key === 'Escape') {
      e.preventDefault()
      e.stopPropagation()
      setOpen(false)
      triggerRef.current?.focus()
    } else if (e.key === 'Tab') {
      setOpen(false)
    } else if (e.key.length === 1 && !e.ctrlKey && !e.metaKey && !e.altKey) {
      const needle = e.key.toLocaleLowerCase()
      for (let step = 1; step <= entries.length; step++) {
        const idx = (activeIndex + step) % entries.length
        if (entries[idx][1].toLocaleLowerCase().startsWith(needle)) {
          e.preventDefault()
          setActiveIndex(idx)
          break
        }
      }
    }
  }

  function handleBlur(e: React.FocusEvent<HTMLElement>) {
    const next = e.relatedTarget as Node | null
    if (!next || (!menuRef.current?.contains(next) && !triggerRef.current?.contains(next))) {
      setOpen(false)
    }
  }

  return (
    <div className="line selectLine">
      <label
        id={labelId}
        htmlFor={triggerId}
        ref={labelRef}
        onMouseDown={(e) => {
          if (open) e.preventDefault()
        }}
      >
        <span>
          {label}
          {description && <small>{description}</small>}
        </span>
      </label>
      <button
        type="button"
        id={triggerId}
        ref={triggerRef}
        className={'selectTrigger' + (open ? ' open' : '')}
        disabled={disabled}
        role="combobox"
        aria-haspopup="listbox"
        aria-expanded={open}
        aria-controls={open ? menuId : undefined}
        aria-labelledby={`${labelId} ${valueId}`}
        aria-activedescendant={open && entries[activeIndex] ? `${menuId}-${activeIndex}` : undefined}
        onClick={() => (open ? setOpen(false) : openMenu(selectedIndex))}
        onKeyDown={onKeyDown}
        onBlur={handleBlur}
      >
        <span id={valueId} className="selectValue">
          {currentLabel}
        </span>
        <Icon name="expand_more" />
      </button>
      {open &&
        createPortal(
          <div
            id={menuId}
            ref={menuRef}
            role="listbox"
            aria-labelledby={labelId}
            tabIndex={-1}
            className={'selectMenu ' + (pos?.placement ?? 'below') + (animate ? '' : ' still')}
            onKeyDown={onKeyDown}
            onBlur={handleBlur}
            style={
              pos
                ? {
                    left: pos.left,
                    top: pos.top,
                    bottom: pos.bottom,
                    minWidth: pos.minWidth,
                    maxWidth: pos.maxWidth,
                    maxHeight: pos.maxHeight,
                  }
                : { left: 0, top: 0, visibility: 'hidden' }
            }
          >
            {entries.map(([v, text], i) => {
              const selected = v === value
              return (
                <div
                  key={v}
                  id={`${menuId}-${i}`}
                  role="option"
                  data-index={i}
                  aria-selected={selected}
                  className={'selectOption' + (i === activeIndex ? ' active' : '')}
                  onMouseEnter={() => setActiveIndex(i)}
                  onMouseDown={(e) => e.preventDefault()}
                  onClick={() => commit(v)}
                >
                  <span className="selectOptionText">{text}</span>
                  <span className="selectCheck" aria-hidden="true">
                    {selected ? <Icon name="check" /> : null}
                  </span>
                </div>
              )
            })}
          </div>,
          document.body,
        )}
    </div>
  )
}
function revealEditor(el: HTMLDivElement | null) {
  // A new connection can land below the fold on a laptop.
  el?.scrollIntoView({ block: 'nearest' })
  el?.querySelector('input')?.focus({ preventScroll: true })
}
function App() {
  const [data, setData] = useState<Message>()
  const [page, go] = useState(0)
  const [edit, editService] = useState('')
  const [address, changeAddress] = useState('')
  const [forget, confirm] = useState(false)
  const [toast, setToast] = useState<{ text: string; undo?: Options }>()
  const timer = useRef<number>(0)
  function show(text: string, undo?: Options) {
    clearTimeout(timer.current)
    setToast({ text, undo })
    timer.current = window.setTimeout(() => setToast(undefined), undo ? 7000 : 4000)
  }
  useEffect(() => {
    window.receive = (v) => {
      if (v.init) {
        for (const [k, val] of Object.entries(v.palette))
          document.documentElement.style.setProperty('--' + k, String(val))
        const fg = v.palette.fg
        document.documentElement.dataset.light = parseInt(fg.slice(1, 3), 16) < 128 ? 'yes' : 'no'
        setData({ ...v, status: {}, busy: false })
        return
      }
      if (v.notice) show(v.notice)
      if (v.clearStatus) {
        editService('')
        changeAddress('')
        confirm(false)
      }
      setData((d) => {
        if (!d) return d
        const status = v.clearStatus ? {} : { ...d.status }
        if (v.synced && status[v.synced] !== 'Проверка…') delete status[v.synced]
        if (v.service) status[v.service] = v.status
        return { ...d, ...v, status }
      })
    }
    send('ready')
  }, [])
  useEffect(() => {
    if (data?.locked) editService('')
  }, [data?.locked])
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (e.defaultPrevented) return
      if (e.key === 'Escape') {
        if (forget) confirm(false)
        else if (edit) editService('')
        else send('close')
      }
    }
    window.addEventListener('keydown', key)
    return () => window.removeEventListener('keydown', key)
  }, [edit, forget])
  if (!data) return null
  const { options: o, defaults, summary: s, accounts, status, locked, busy } = data
  function patch(values: Options) {
    setData((d) => d && { ...d, options: { ...d.options, ...values } })
    send('patch', { values })
  }
  function reset() {
    const changed = keys[page].filter(
      (k) => k in defaults && JSON.stringify(o[k]) !== JSON.stringify(defaults[k]),
    )
    const subset = (obj: Options) => Object.fromEntries(changed.map((k) => [k, obj[k]]))
    patch(subset(defaults))
    show('Настройки раздела сброшены', subset(o))
  }
  const dirty = keys[page].some(
    (k) => k in defaults && JSON.stringify(o[k]) !== JSON.stringify(defaults[k]),
  )
  const toggle = (k: string, label: string, description = '', disabled = false) => (
    <label key={k} className="line">
      <span>
        {label}
        {description && <small>{description}</small>}
      </span>
      <input
        type="checkbox"
        className="switch"
        role="switch"
        disabled={disabled}
        checked={o[k]}
        onChange={() => patch({ [k]: !o[k] })}
      />
    </label>
  )
  const select = (
    k: string,
    label: string,
    choices: Record<string, string>,
    disabled = false,
    description = '',
  ) => (
    <Select
      key={k}
      label={label}
      description={description}
      value={o[k] ?? defaults[k] ?? Object.keys(choices)[0]}
      choices={choices}
      disabled={disabled}
      animate={o.animateTabs}
      onChange={(v) => patch({ [k]: v })}
    />
  )
  const number = (k: string, label: string, min: number, max: number, fallback = min) => (
    <label className="line">
      {label}
      <NumberInput
        value={typeof o[k] === 'number' ? o[k] : fallback}
        label={label}
        min={min}
        max={max}
        save={(v) => patch({ [k]: v })}
      />
    </label>
  )
  const multi = (k: string, labels: Record<string, string>) => (
    <div className="multi">
      {Object.entries(labels).map(([id, name]) => {
        const include = !o[k].includes(id)
        return (
          <label key={id}>
            <input
              type="checkbox"
              checked={include}
              onChange={() => patch({ [k]: include ? [...o[k], id] : o[k].filter((x) => x !== id) })}
            />
            {name}
          </label>
        )
      })}
    </div>
  )
  const segment = (k: string, choices: Record<string, string>) => (
    <div className="segments">
      {Object.entries(choices).map(([id, name]) => (
        <button key={id} aria-pressed={o[k] === id} onClick={() => patch({ [k]: id })}>
          {name}
        </button>
      ))}
    </div>
  )
  const online = Object.values(accounts).filter(Boolean).length
  function connections(full = false) {
    return (
      <>
        {Object.entries(services).map(([id, [label, icon]]) => {
          const source = accounts[id],
            info = s[id],
            check = status[id]
          const bad = check ? !['Проверка…', 'Подключено'].includes(check) : !!info?.error
          const time = info?.synced
            ? new Date(info.synced * 1000).toLocaleTimeString('ru', { hour: '2-digit', minute: '2-digit' })
            : ''
          const msg =
            check ||
            (bad
              ? 'Ошибка синхронизации'
              : source
                ? time
                  ? 'Обновлено в ' + time
                  : 'Сохранено'
                : 'Нет подключения')
          const serviceName = (
            <span className="name">
              <span className={'provider ' + id}>
                <Icon name={icon} />
              </span>
              <span>
                {label}
                <small className={bad ? 'bad' : source ? 'connected' : ''}>
                  {source && !bad ? '●  ' : ''}
                  {msg}
                  {source ? ' · ' + source : ''}
                </small>
              </span>
            </span>
          )
          if (!full)
            return (
              <button
                key={id}
                type="button"
                className="line go providerLink"
                onClick={() => {
                  changeAddress('')
                  editService(locked || busy ? '' : id)
                  go(7)
                }}
              >
                {serviceName}
                <Icon name="chevron_right" />
              </button>
            )
          const editorOpen = edit === id && !locked
          return (
            <div key={id} className="service">
              <div className="line">
                {serviceName}
                <div className="actions">
                  {source && (
                    <button
                      type="button"
                      disabled={busy || locked || check === 'Проверка…'}
                      onClick={() => send('check', { service: id })}
                    >
                      Проверить
                    </button>
                  )}
                  <button
                    type="button"
                    disabled={busy || locked}
                    aria-expanded={editorOpen}
                    onClick={() => {
                      if (busy || locked) return
                      editService(editorOpen ? '' : id)
                      changeAddress('')
                    }}
                  >
                    {editorOpen ? 'Свернуть' : source ? 'Изменить' : 'Подключить'}
                  </button>
                </div>
              </div>
              {editorOpen && (
                <div className="edit" ref={revealEditor}>
                  <label>
                    Адрес сервиса <small>Если в MCP нет адреса или он изменился</small>
                    <input
                      value={address}
                      disabled={busy || locked}
                      autoComplete="off"
                      placeholder="https://"
                      onChange={(e) => changeAddress(e.target.value)}
                    />
                  </label>
                  <div className="actions">
                    <button
                      type="button"
                      className="primary"
                      disabled={busy || locked}
                      onClick={() => send('mcp', { service: id, address })}
                    >
                      Найти в MCP
                    </button>
                    <button
                      type="button"
                      disabled={busy || locked}
                      onClick={() => send('manual', { service: id, address })}
                    >
                      Ввести вручную
                    </button>
                  </div>
                </div>
              )}
            </div>
          )
        })}
      </>
    )
  }
  function section() {
    switch (page) {
      case 0:
        return (
          <>
            <button className="previewLink" onClick={() => go(1)} aria-label="Настроить статус-бар">
              <Preview o={o} s={s} />
            </button>
            <div className="heading">
              <h2>Подключения</h2>
              <button className="quiet" onClick={() => go(7)}>
                Настроить <Icon name="arrow_forward" />
              </button>
            </div>
            {connections()}
            <h2>Синхронизация</h2>
            {number('refreshMinutes', 'Интервал обновления, мин', 1, 30)}
            <button className="line go" onClick={() => go(5)}>
              <span>
                Агенты
                <small>
                  {o.showAgents
                    ? 'Основных сессий — ' + s.sessionCount + ' · К разбору — ' + s.readyCount
                    : 'Сбор данных выключен'}
                </small>
              </span>
              <Icon name="chevron_right" />
            </button>
          </>
        )
      case 1:
        return (
          <>
            <Preview o={o} s={s} />
            {segment('barStyle', {
              compact: 'Компактно',
              detail: 'С подписями',
              attention: 'Только важное',
            })}
            {o.barStyle === 'attention' ? (
              <p>
                Счётчик объединяет проблемные PR и сессии по задачам. Ожидание само по себе не
                требует внимания.
              </p>
            ) : (
              <>
                <h2>Показатели</h2>
                {toggle('barIssues', 'Задачи')}
                {o.barIssues &&
                  select('barIssueMode', 'Считать задачи', {
                    remaining: 'Оставшиеся',
                    active: 'В работе',
                    review: 'На ревью',
                  })}
                {toggle('barPrs', 'Pull requests')}
                {o.barPrs &&
                  select('barPrMode', 'Считать PR', {
                    open: 'Открытые',
                    attention: 'Требуют внимания',
                    running: 'Идёт сборка',
                    failed: 'Ошибка сборки',
                  })}
                {toggle(
                  'barAgents',
                  'Агенты',
                  o.showAgents ? '' : 'Сначала включите агентов',
                  !o.showAgents,
                )}
                {o.barAgents &&
                  o.showAgents &&
                  select('barAgentMode', 'Считать сессии', {
                    active: 'Активные',
                    attention: 'Требуют внимания',
                    all: 'Все основные',
                  })}
                {toggle('barAttention', 'Требуют внимания', 'Связанные события считаются один раз')}
              </>
            )}
          </>
        )
      case 2:
        return (
          <>
            <h2>Плотность списка</h2>
            {segment('density', { comfort: 'Обычная', compact: 'Компактная' })}
            <div className={'sample ' + o.density}>
              <div className="name">
                <Icon name="error_outline" />
                <span>
                  Уведомления о встречах<small>Сборка упала · 3 замечания</small>
                </span>
              </div>
              <div className="name">
                <Icon name="pending" />
                <span>
                  Быстрый поиск по проектам<small>В работе · Codex</small>
                </span>
              </div>
            </div>
            <h2>Поведение панели</h2>
            {toggle(
              'prioritize',
              'Сначала важное',
              'Поднимать ошибки сборки, запросы правок и вопросы агентов',
            )}
            {toggle('rememberTab', 'Запоминать последнюю вкладку')}
            {toggle('animateTabs', 'Плавные переходы')}
          </>
        )
      case 3:
        return (
          <>
            {select('groupMode', 'Подзадачи', {
              thread: 'Под родителем',
              merge: 'В одной строке',
              separate: 'Отдельно',
            })}
            <p>Прогресс спринта учитывает и скрытые статусы. Фильтры меняют список и счётчик в панели.</p>
            <h2>Показывать мои задачи</h2>
            {toggle('showActive', 'В работе')}
            {toggle('showBlocked', 'Заблокированы')}
            {toggle('showReview', 'На ревью')}
            {toggle('showTodo', 'В очереди')}
            {toggle('showDone', 'Завершённые')}
          </>
        )
      case 4: {
        const approvalMode = o.approvalMode ?? defaults.approvalMode ?? 'all'
        return (
          <>
            {toggle('showDrafts', 'Показывать черновики', 'В списке PR, в задачах и счётчиках')}
            <h2>Одобрение PR</h2>
            {select(
              'approvalMode',
              'Считать одобренным',
              {
                all: 'Все ревьюеры',
                fixed: 'Заданное количество',
              },
              false,
              'Определяет, когда PR считается одобренным и срабатывает уведомление',
            )}
            {approvalMode === 'fixed' &&
              number('approvalTarget', 'Нужно одобрений', 1, 50, defaults.approvalTarget ?? 2)}
            <h2>Связанные сборки</h2>
            <p>
              Статус сборки виден в PR и в связанной задаче. Для подробностей раскройте строку и выберите
              Jenkins.
            </p>
            <button type="button" className="line go" onClick={() => go(6)}>
              Уведомления о сборках и ревью
              <Icon name="chevron_right" />
            </button>
            <button type="button" className="line go" onClick={() => go(7)}>
              Подключения Bitbucket и Jenkins
              <Icon name="chevron_right" />
            </button>
          </>
        )
      }
      case 5: {
        const activeLimits: string[] = Array.isArray(o.limitProviders)
          ? o.limitProviders
          : Array.isArray(defaults.limitProviders)
            ? defaults.limitProviders
            : []
        return (
          <>
            {toggle(
              'showAgents',
              'Показывать агентов',
              'Основные сессии участвуют в счётчиках и уведомлениях',
            )}
            {o.showAgents && (
              <>
                {toggle('showNested', 'Вложенные сессии', 'Отдельно от основных сессий и их счётчиков')}
                {o.showNested &&
                  toggle(
                    'showOrchestrated',
                    'Исполнители оркестрации',
                    'Включать подагентов, вызванных через Agent Routes',
                  )}
                {toggle('showUnlinked', 'Без привязки к задаче', 'Включая исследования без номера Jira')}
                <h2>Состояния</h2>
                {multi('hiddenStates', states)}
                <details>
                  <summary>
                    Источники{' '}
                    <small>
                      {Object.keys(names).length - o.hiddenProviders.length} из {Object.keys(names).length}
                    </small>
                  </summary>
                  {multi('hiddenProviders', names)}
                </details>
                <details>
                  <summary>Детали сессий</summary>
                  {toggle('showNames', 'Название')}
                  {toggle('showAgentState', 'Подпись статуса')}
                  {toggle('showActivity', 'Активность и токены')}
                  {toggle('showProject', 'Проект')}
                  {toggle('showBranch', 'Ветка')}
                  {toggle('showModel', 'Модель')}
                </details>
              </>
            )}
            <h2>Лимиты</h2>
            <p>
              Остаток и время сброса во вкладке «Агенты». Sprint запрашивает данные у выбранных клиентов раз
              в пять минут. После отключения агентов опрос останавливается.
            </p>
            {Object.entries(limitSources).map(([id, label]) => {
              const checked = activeLimits.includes(id)
              return (
                <label key={id} className="line">
                  <span>{label}</span>
                  <input
                    type="checkbox"
                    className="switch"
                    role="switch"
                    checked={checked}
                    disabled={!o.showAgents}
                    onChange={() => {
                      const next = checked
                        ? activeLimits.filter((x) => x !== id)
                        : Object.keys(limitSources).filter((x) => x === id || activeLimits.includes(x))
                      patch({ limitProviders: next })
                    }}
                  />
                </label>
              )
            })}
          </>
        )
      }
      case 6:
        return (
          <>
            <div className="matrix">
              <strong>Событие</strong>
              {Object.values(channels).map((name) => (
                <strong key={name}>{name}</strong>
              ))}
              {Object.entries(events).map(([id, name]) => (
                <React.Fragment key={id}>
                  <span>{name}</span>
                  {Object.entries(channels).map(([ch, title]) => (
                    <label key={ch}>
                      <input
                        type="checkbox"
                        aria-label={name + ' · ' + title}
                        checked={Boolean(o.delivery?.[id]?.[ch])}
                        onChange={(e) =>
                          patch({
                            delivery: {
                              ...o.delivery,
                              [id]: { ...(o.delivery?.[id] ?? {}), [ch]: e.target.checked },
                            },
                          })
                        }
                      />
                    </label>
                  ))}
                </React.Fragment>
              ))}
            </div>
            {number('noticeSeconds', 'Показывать в панели, с', 5, 120)}
            <p>
              История хранится в памяти до перезапуска виджета. Уведомления агентов приходят только для
              основных сессий, даже если завершённые скрыты из списка.
            </p>
          </>
        )
      case 7:
        return (
          <>
            <p>
              Выберите подключение из MCP или введите токен вручную. Sprint проверит доступ до сохранения.
            </p>
            {locked && <p className="bad">Разблокируйте связку ключей и заново откройте настройки.</p>}
            {connections(true)}
            <p className="privacy">
              <Icon name="lock" />
              Адреса и токены хранятся в системной связке ключей. Данные для входа обрабатывает системный
              диалог.
            </p>
            {!!online && (
              <div className="actions space">
                {forget ? (
                  <>
                    <b>Удалить все подключения?</b>
                    <button type="button" onClick={() => confirm(false)}>
                      Отмена
                    </button>
                    <button
                      type="button"
                      className="bad"
                      disabled={locked || busy}
                      onClick={() => send('forget', { confirmed: true })}
                    >
                      Удалить
                    </button>
                  </>
                ) : (
                  <>
                    <button type="button" disabled={locked || busy} onClick={() => send('checkAll')}>
                      Проверить все
                    </button>
                    <button
                      type="button"
                      className="quiet bad"
                      disabled={locked || busy}
                      onClick={() => confirm(true)}
                    >
                      Забыть подключения
                    </button>
                  </>
                )}
              </div>
            )}
          </>
        )
    }
  }
  return (
    <div className={'layout' + (o.animateTabs ? '' : ' still')}>
      <aside>
        <div
          className="brand"
          onMouseDown={(e) => {
            if (!e.button) send('drag')
          }}
        >
          <SprintMark />
          <span>Sprint</span>
        </div>
        <nav>
          {pages.map(([name, icon], i) => (
            <button
              key={name}
              aria-label={name}
              aria-current={page === i ? 'page' : undefined}
              onClick={() => {
                go(i)
                editService('')
                confirm(false)
              }}
            >
              <Icon name={icon} />
              <span>{name}</span>
            </button>
          ))}
        </nav>
        <footer>
          <span>Sprint {data.version}</span>
        </footer>
      </aside>
      <div className="body">
        <header
          onMouseDown={(e) => {
            if (!e.button && !(e.target as HTMLElement).closest('button')) send('drag')
          }}
        >
          <h1>{pages[page][0]}</h1>
          {dirty && (
            <button className="quiet" onClick={reset}>
              <Icon name="restart_alt" />
              Сбросить раздел
            </button>
          )}
          <button
            aria-keyshortcuts="Escape"
            aria-label="Закрыть"
            className="quiet close"
            onClick={() => send('close')}
          >
            <Icon name="close" />
          </button>
        </header>
        <div className="scroll" key={page}>
          <section>{section()}</section>
        </div>
        {toast && (
          <div className="toast" role="status">
            {toast.text}
            {toast.undo && (
              <button
                className="quiet"
                onClick={() => {
                  patch(
                    Object.fromEntries(
                      Object.entries(toast.undo!).filter(
                        ([k]) => JSON.stringify(o[k]) === JSON.stringify(defaults[k]),
                      ),
                    ),
                  )
                  setToast(undefined)
                }}
              >
                Отменить
              </button>
            )}
          </div>
        )}
      </div>
    </div>
  )
}
createRoot(document.getElementById('app')!).render(<App />)
