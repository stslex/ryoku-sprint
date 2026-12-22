import React, { useEffect, useRef, useState } from 'react'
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
  copilot: 'Copilot',
  routes: 'Agent Routes',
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
  notifyAgentWaiting: 'Агент ждёт ответа',
  notifyAgentDone: 'Агент закончил работу',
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
  ['showDrafts'],
  [
    'showAgents',
    'showNested',
    'showUnlinked',
    'hiddenProviders',
    'hiddenStates',
    'showNames',
    'showModel',
    'showAgentState',
    'showActivity',
    'showProject',
    'showBranch',
  ],
  ['delivery', 'noticeSeconds'],
  [],
]
const Icon = ({ name }: { name: string }) => <i aria-hidden="true">{name}</i>
function Preview({ o, s }: { o: Options; s: Options }) {
  const detail = o.barStyle === 'detail',
    only = o.barStyle === 'attention'
  const metrics = only
    ? [['error_outline', 'К разбору', s.needsAttention]]
    : [
        o.barIssues && ['checklist', 'Задачи', s.jira?.synced ? s.barIssues : '–'],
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
                <Icon name={icon} />
                {(only || detail) && name} {value}
              </span>
            ))
          ) : (
            <Icon name="checklist" />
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
    const n = v.trim() ? Math.min(max, Math.max(min, Math.round(Number(v)))) : value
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
        if (+next >= min && +next <= max && Number.isInteger(+next)) save(+next)
      }}
      onBlur={commit}
      onKeyDown={(e) => {
        if (e.key === 'Enter' || e.key === 'Escape') e.currentTarget.blur()
      }}
    />
  )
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
    const key = (e: KeyboardEvent) => {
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
    const changed = keys[page].filter((k) => JSON.stringify(o[k]) !== JSON.stringify(defaults[k]))
    const subset = (obj) => Object.fromEntries(changed.map((k) => [k, obj[k]]))
    patch(subset(defaults))
    show('Настройки раздела сброшены', subset(o))
  }
  const dirty = keys[page].some((k) => JSON.stringify(o[k]) !== JSON.stringify(defaults[k]))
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
  const select = (k: string, label: string, choices: Record<string, string>, disabled = false) => (
    <label className="line">
      <span>{label}</span>
      <select disabled={disabled} value={o[k]} onChange={(e) => patch({ [k]: e.target.value })}>
        {Object.entries(choices).map(([v, n]) => (
          <option key={v} value={v}>
            {n}
          </option>
        ))}
      </select>
    </label>
  )
  const number = (k: string, label: string, min: number, max: number) => (
    <label className="line">
      {label}
      <NumberInput value={o[k]} label={label} min={min} max={max} save={(v) => patch({ [k]: v })} />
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
          return (
            <div key={id} className="service">
              <div className="line">
                <div className="name">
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
                </div>
                {!full ? (
                  <button className="quiet" aria-label={'Настроить ' + label} onClick={() => go(7)}>
                    <Icon name="chevron_right" />
                  </button>
                ) : (
                  <div className="actions">
                    {source && (
                      <button
                        disabled={busy || locked || check === 'Проверка…'}
                        onClick={() => send('check', { service: id })}
                      >
                        Проверить
                      </button>
                    )}
                    <button
                      disabled={busy || locked}
                      aria-expanded={edit === id}
                      onClick={() => {
                        editService(edit === id ? '' : id)
                        changeAddress('')
                      }}
                    >
                      {edit === id ? 'Свернуть' : source ? 'Изменить' : 'Подключить'}
                    </button>
                  </div>
                )}
              </div>
              {full && edit === id && (
                <div className="edit">
                  <label>
                    Адрес сервиса <small>Если в MCP нет адреса или он изменился</small>
                    <input
                      value={address}
                      autoComplete="off"
                      placeholder="https://"
                      onChange={(e) => changeAddress(e.target.value)}
                    />
                  </label>
                  <div className="actions">
                    <button
                      className="primary"
                      disabled={busy}
                      onClick={() => send('mcp', { service: id, address })}
                    >
                      Найти в MCP
                    </button>
                    <button disabled={busy} onClick={() => send('manual', { service: id, address })}>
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
                Один счётчик объединяет заблокированные задачи, проблемные PR и сессии, которые требуют
                внимания.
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
              'Поднимать блокировки, ошибки сборки и запросы агентов',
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
      case 4:
        return (
          <>
            {toggle('showDrafts', 'Показывать черновики', 'В списке PR, в задачах и счётчиках')}
            <h2>Связанные сборки</h2>
            <p>
              Статус сборки виден в PR и в связанной задаче. Для подробностей раскройте строку и выберите
              Jenkins.
            </p>
            <button className="line go" onClick={() => go(6)}>
              Уведомления о сборках и ревью
              <Icon name="chevron_right" />
            </button>
            <button className="line go" onClick={() => go(7)}>
              Подключения Bitbucket и Jenkins
              <Icon name="chevron_right" />
            </button>
          </>
        )
      case 5:
        return (
          <>
            {toggle(
              'showAgents',
              'Показывать агентов',
              'Основные сессии участвуют в счётчиках и уведомлениях',
            )}
            {o.showAgents && (
              <>
                {toggle('showNested', 'Подагенты и исполнители MCP')}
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
          </>
        )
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
                        checked={o.delivery[id][ch]}
                        onChange={(e) =>
                          patch({
                            delivery: {
                              ...o.delivery,
                              [id]: { ...o.delivery[id], [ch]: e.target.checked },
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
                    <button onClick={() => confirm(false)}>Отмена</button>
                    <button className="bad" onClick={() => send('forget', { confirmed: true })}>
                      Удалить
                    </button>
                  </>
                ) : (
                  <>
                    <button disabled={locked || busy} onClick={() => send('checkAll')}>
                      Проверить все
                    </button>
                    <button className="quiet bad" disabled={locked || busy} onClick={() => confirm(true)}>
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
          <svg viewBox="0 0 32 32" width="31" height="31" aria-hidden="true">
            <path
              fill="currentColor"
              d="M3 16 11 4h7L10 16l8 12h-7zM14 16l8-12h7l-8 12 8 12h-7z"
              transform="rotate(180 16 16)"
            />
          </svg>
          <span>Sprint</span>
        </div>
        <nav>
          {pages.map(([name, icon], i) => (
            <button
              key={name}
              title={name}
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
            title="Закрыть · Esc"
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
