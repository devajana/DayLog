import { useEffect, useState } from 'preact/hooks';
import { CurrentUser, type DayLog } from '../core/app';
import type { ID, User } from '../core/types';
import { ChartsScreen } from './charts';
import { GoalsScreen } from './goals';
import { HistoryScreen, SessionForm } from './history';
import { AppCtx, attempt, Dialog, Toast, useStoreVersion } from './kit';
import { SettingsScreen } from './settings';
import { TimerLayer } from './timer';
import { TodayScreen } from './today';

type Tab = 'today' | 'history' | 'goals' | 'charts' | 'settings';
const TABS: [Tab, string, string][] = [['today', 'Today', '◷'], ['history', 'History', '☰'], ['goals', 'Goals', '◎'], ['charts', 'Charts', '▥'], ['settings', 'Settings', '⚙︎']];

export function App(props: { app: DayLog; storage?: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'> }) {
  const { app } = props;
  useStoreVersion(app);
  const [current] = useState(() => new CurrentUser(props.storage ?? localStorage, app));
  const [userId, setUserId] = useState<ID | null>(() => current.resolve()?.id ?? null);
  const user = app.users.find(userId);
  if (!user) return <ProfilePicker app={app} onPick={(u) => { current.select(u.id); setUserId(u.id); }} />;
  return <Main key={user.id} app={app} user={user} switchUser={() => { current.clear(); setUserId(null); }} />;
}

function Main(props: { app: DayLog; user: User; switchUser: () => void }) {
  const [tab, setTab] = useState<Tab>('today');
  const [session, setSession] = useState<ID | null>(null);
  const [toast, setToast] = useState<{ text: string; undo?: () => void; id: number } | null>(null);
  const [permission, setPermission] = useState(typeof Notification === 'undefined' ? 'unsupported' : Notification.permission);
  useEffect(() => { window.scrollTo(0, 0); }, [tab]);

  const notify = (title: string, body: string) => {
    if (typeof Notification === 'undefined' || Notification.permission !== 'granted') return false;
    navigator.serviceWorker?.getRegistration().then((reg) => {
      if (reg) reg.showNotification(title, { body, tag: 'daylog-checkin', icon: 'icons/icon-192.png' });
      else new Notification(title, { body, tag: 'daylog-checkin' });
    }).catch(() => new Notification(title, { body }));
    return true;
  };
  const ctx = {
    app: props.app, user: props.user, switchUser: props.switchUser,
    toast: (text: string, undo?: () => void) => setToast({ text, undo, id: Date.now() }),
  };
  return (
    <AppCtx.Provider value={ctx}>
      <TimerLayer notify={notify}>
        <main>
          {tab === 'today' && <TodayScreen openSession={setSession} openGoals={() => setTab('goals')} />}
          {tab === 'history' && <HistoryScreen openSession={setSession} />}
          {tab === 'goals' && <GoalsScreen />}
          {tab === 'charts' && <ChartsScreen />}
          {tab === 'settings' && <SettingsScreen notifications={{
            state: permission,
            request: () => Notification.requestPermission().then(setPermission),
          }} />}
        </main>
        {session && <SessionForm sessionId={session} onClose={() => setSession(null)} />}
      </TimerLayer>
      <div class="tabbar"><nav aria-label="Tabs">
        {TABS.map(([id, label, icon]) => (
          <button key={id} class={tab === id ? 'on' : ''} aria-current={tab === id ? 'page' : undefined} onClick={() => setTab(id)}>
            <span class="ti" aria-hidden="true">{icon}</span>{label}
          </button>
        ))}
      </nav></div>
      {toast && <Toast key={toast.id} text={toast.text} undo={toast.undo} onDone={() => setToast(null)} />}
    </AppCtx.Provider>
  );
}

function ProfilePicker(props: { app: DayLog; onPick: (u: User) => void }) {
  const { app } = props;
  const users = app.users.list();
  const [name, setName] = useState<string | null>(users.length ? null : '');
  const [error, setError] = useState<string | null>(null);
  const [deleting, setDeleting] = useState<User | null>(null);
  const create = () => { const u = attempt(() => app.users.create(name ?? ''), setError); if (u) props.onPick(u); };
  return (
    <div class="page">
      <h1>DayLog</h1>
      <p class="sub">Who's logging?</p>
      {users.length > 0 ? (
        <div class="list">
          {users.map((u) => (
            <div key={u.id} class="item">
              <button class="row grow" style={{ background: 'none', border: 0, padding: 0, textAlign: 'left' }} onClick={() => props.onPick(u)}>
                <div class="icon-tile" style={{ background: 'var(--accent-tint)', color: 'var(--accent-text)' }}>{u.name.slice(0, 1).toUpperCase()}</div>
                <span class="bold grow">{u.name}</span>
              </button>
              <button class="btn small danger" aria-label={`Delete ${u.name}`} onClick={() => setDeleting(u)}>Delete</button>
            </div>
          ))}
        </div>
      ) : <div class="empty">No profiles yet. Create one to start logging.</div>}
      {name === null ? <button class="btn" style={{ width: '100%' }} onClick={() => setName('')}>+ New profile</button> : (
        <form class="card" onSubmit={(e) => { e.preventDefault(); create(); }}>
          <label class="label" for="p-name" style={{ marginTop: 0 }}>Your name</label>
          <input id="p-name" type="text" value={name} autoFocus placeholder="e.g. Prak" onInput={(e) => setName(e.currentTarget.value)} />
          {error && <div class="error" role="alert">{error}</div>}
          <div class="btn-col"><button class="btn primary" type="submit">Create profile</button></div>
        </form>
      )}
      <p class="small muted center" style={{ marginTop: 24 }}>Everything stays on this device. Nothing is sent anywhere.</p>
      {deleting && (
        <Dialog title={`Delete ${deleting.name}?`} buttons={<>
          <button class="btn primary" style={{ background: 'var(--danger)' }} onClick={() => { app.users.remove(deleting.id); setDeleting(null); }}>Delete profile</button>
          <button class="btn" onClick={() => setDeleting(null)}>Cancel</button>
        </>}>All of {deleting.name}'s sessions, categories and goals will be removed from this device.</Dialog>
      )}
    </div>
  );
}
