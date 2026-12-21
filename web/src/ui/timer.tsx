import { createContext } from 'preact';
import { useContext, useEffect, useRef, useState } from 'preact/hooks';
import { hhmm, isoDate, timeText, toLocalInput, fromLocalInput } from '../core/dates';
import { short, clock } from '../core/format';
import { impactText, progressText } from '../core/goals';
import type { SessionDetails, StartRequest } from '../core/timer';
import { AppError, MAX_NOTE_LENGTH, type Category, type ID, type Session } from '../core/types';
import { attempt, Chip, Dialog, Ring, Sheet, useCtx, useNow } from './kit';

/** Lets any screen open the start sheet. */
export const TimerCtx = createContext<{ openStart: (categoryId: ID) => void; openComplete: (sessionId: ID) => void }>(null as never);
export const useTimer = () => useContext(TimerCtx);

type Notify = (title: string, body: string) => boolean;

/**
 * Everything around the running timer that can pop up on any tab: the start sheet, "Stop and start?", the
 * session-complete sheet, check-ins, and the "ended at a check-in" banner.
 */
export function TimerLayer(props: { notify: Notify; children: preact.ComponentChildren }) {
  const { app, user } = useCtx();
  const now = useNow(app, 1000);
  const [startFor, setStartFor] = useState<ID | null>(null);
  const [switching, setSwitching] = useState<{ req: StartRequest; current: Session } | null>(null);
  const [completing, setCompleting] = useState<ID | null>(null);
  const [autoEnded, setAutoEnded] = useState<Session[]>([]);
  const [editEnd, setEditEnd] = useState<ID | null>(null);
  const [stoppedEarlier, setStoppedEarlier] = useState<ID | null>(null);
  const [error, setError] = useState<string | null>(null);

  // Apply the unanswered rule on every tick (cheap: nothing is written unless a session ends).
  useEffect(() => {
    const ended = app.timer.reconcileAll().filter((s) => s.userId === user.id);
    if (ended.length) setAutoEnded((list) => [...list, ...ended]);
  }, [now, user.id]);

  const running = app.timer.running(user.id);
  const state = running ? app.timer.checkInState(running, now) : null;
  const prompt = state && state.kind !== 'none' && running ? { ...state, session: running } : null;

  // Record that the check-in is in front of the user, and notify if the page is in the background.
  useEffect(() => {
    if (!prompt || prompt.session.checkInsShown >= prompt.number) return;
    if (document.visibilityState === 'visible') {
      app.timer.markShown(prompt.session.id, prompt.number);
    } else {
      const d = app.timer.details(prompt.session);
      if (props.notify(checkInTitle(d.categoryName), `${d.title}: ${short(now - prompt.session.startAt)} so far.`)) {
        app.timer.markShown(prompt.session.id, prompt.number);
      }
    }
  }, [prompt?.session.id, prompt?.number, now]);

  const start = (req: StartRequest) => {
    try {
      app.timer.start(user.id, req);
      setStartFor(null);
      setError(null);
    } catch (e) {
      if (e instanceof AppError && e.code === 'sessionAlreadyRunning') {
        setSwitching({ req, current: app.timer.running(user.id)! });
      } else setError(e instanceof AppError ? e.message : 'Something went wrong.');
    }
  };

  const confirmSwitch = () => {
    if (!switching) return;
    const r = attempt(() => app.timer.stopAndStart(user.id, switching.req), setError);
    setSwitching(null);
    if (r) {
      setStartFor(null);
      if (r.stopped) setCompleting(r.stopped.id);
    }
  };

  const ctxValue = { openStart: (id: ID) => { setError(null); setStartFor(id); }, openComplete: setCompleting };

  return (
    <TimerCtx.Provider value={ctxValue}>
      {autoEnded.filter((s) => s.endReason === 'unanswered_check_in').slice(-1).map((s) => (
        <AutoEndBanner key={s.id} details={app.timer.details(s)} onEdit={() => setEditEnd(s.id)} onDone={() => setAutoEnded([])} />
      ))}
      {props.children}
      {startFor && (
        <StartSheet categoryId={startFor} error={error} onStart={start} onClose={() => setStartFor(null)} />
      )}
      {switching && (
        <Dialog title="Switch timers?" buttons={<>
          <button class="btn primary" onClick={confirmSwitch}>Stop and start</button>
          <button class="btn" onClick={() => setSwitching(null)}>Cancel</button>
        </>}>
          Stop <b>{app.timer.details(switching.current).title}</b> (running {short(now - switching.current.startAt)}) and
          start <b>{describe(app, user.id, switching.req)}</b>?
        </Dialog>
      )}
      {completing && <CompleteSheet sessionId={completing} onClose={() => setCompleting(null)} />}
      {prompt && !switching && !completing && !stoppedEarlier && (
        <CheckInPrompt
          details={app.timer.details(prompt.session)} missed={prompt.kind === 'missed'} dueAt={prompt.dueAt} now={now}
          onStillGoing={() => app.timer.answerCheckIn(prompt.session.id)}
          onStop={() => { const s = app.timer.stopSession(prompt.session.id); if (s) setCompleting(s.id); }}
          onStoppedEarlier={() => setStoppedEarlier(prompt.session.id)}
        />
      )}
      {stoppedEarlier && (
        <EndTimeSheet title="When did you stop?" sessionId={stoppedEarlier} running onClose={(saved) => {
          setStoppedEarlier(null);
          if (saved) setCompleting(saved);
        }} />
      )}
      {editEnd && <EndTimeSheet title="Edit end time" sessionId={editEnd} onClose={() => { setEditEnd(null); setAutoEnded([]); }} />}
    </TimerCtx.Provider>
  );
}

export function checkInTitle(category: string) {
  const c = category.toLowerCase();
  return c === 'study' ? 'Still studying?' : c === 'workout' ? 'Still working out?' : `Still on ${category}?`;
}

function describe(app: ReturnType<typeof useCtx>['app'], userId: ID, req: StartRequest) {
  const l = app.categories.lookup(userId);
  return [l.categories.get(req.categoryId)?.name, req.subjectId && l.subs.get(req.subjectId)?.name, req.activityId && l.subs.get(req.activityId)?.name]
    .filter(Boolean).join(' · ');
}

export function StartSheet(props: { categoryId: ID; error: string | null; onStart: (r: StartRequest) => void; onClose: () => void }) {
  const { app, user } = useCtx();
  const cat = app.categories.lookup(user.id).categories.get(props.categoryId) as Category;
  const last = useRef(app.timer.lastChoices(user.id, props.categoryId)).current;
  const [subjectId, setSubject] = useState<ID | null>(last.subjectId ?? null);
  const [activityId, setActivity] = useState<ID | null>(last.activityId ?? null);
  const [adding, setAdding] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const subjects = app.categories.subcategories(user.id, props.categoryId, 'subject');
  const activities = app.categories.subcategories(user.id, props.categoryId, 'activity');
  const isStudy = cat.name.toLowerCase() === 'study';
  const goals = app.goals.impacts(user.id, { categoryId: props.categoryId, subjectId, activityId });
  const minutes = Math.round((user.settings.checkInMinutes ?? 30));

  const addSubject = () => {
    const s = attempt(() => app.categories.addSubcategory(user.id, props.categoryId, 'subject', adding ?? ''), setError);
    if (s) { setSubject(s.id); setAdding(null); }
  };

  return (
    <Sheet title={`${cat.icon ?? ''} ${cat.name}`.trim()} label={`Start ${cat.name}`} onClose={props.onClose}>
      {(subjects.length > 0 || isStudy) && <>
        <span class="label">Subject</span>
        <div class="chips">
          {subjects.map((s) => <Chip key={s.id} text={s.name} color={cat.color} on={subjectId === s.id} onClick={() => setSubject(subjectId === s.id ? null : s.id)} />)}
          {adding === null && <button class="chip" onClick={() => setAdding('')}>+ Add subject</button>}
        </div>
        {adding !== null && (
          <form class="row" style={{ marginTop: 8 }} onSubmit={(e) => { e.preventDefault(); addSubject(); }}>
            <input type="text" aria-label="New subject name" placeholder="e.g. Calculus" value={adding} autoFocus onInput={(e) => setAdding(e.currentTarget.value)} />
            <button class="btn" type="submit">Add</button>
            <button class="btn link" type="button" onClick={() => setAdding(null)}>Cancel</button>
          </form>
        )}
      </>}
      {activities.length > 0 && <>
        <span class="label">Activity</span>
        <div class="tiles">
          {activities.map((a) => <Chip key={a.id} tile text={a.name} color={cat.color} on={activityId === a.id} onClick={() => setActivity(activityId === a.id ? null : a.id)} />)}
        </div>
      </>}
      {goals.length > 0 && <>
        <span class="label">Counts toward</span>
        <div class="list">
          {goals.map((g) => (
            <div class="item" key={g.goal.seriesId}>
              <Ring fraction={g.progress.fraction} color={g.color} size={32} />
              <div class="grow"><div class="bold ellipsis">{g.title}</div><div class="small muted">{progressText(g.progress)}</div></div>
            </div>
          ))}
        </div>
      </>}
      <p class="small muted">A check-in will ask if you are still going every {minutes} minutes while DayLog is open.</p>
      {(error || props.error) && <div class="error" role="alert">{error || props.error}</div>}
      <div class="btn-col">
        <button class="btn primary" style={{ background: cat.color }} onClick={() => props.onStart({ categoryId: props.categoryId, subjectId, activityId })}>▶ Start timer</button>
        <button class="btn" onClick={() => props.onStart({ categoryId: props.categoryId })}>Start without details</button>
      </div>
    </Sheet>
  );
}

export function RunningCard(props: { session: Session; now: number }) {
  const { app } = useCtx();
  const { openComplete } = useTimer();
  const d = app.timer.details(props.session);
  const stop = () => { const s = app.timer.stopSession(props.session.id); if (s) openComplete(s.id); };
  return (
    <section class="running" style={{ background: d.color }} aria-label="Running timer">
      <div class="row between">
        <div class="bold">{d.icon} {d.categoryName}</div>
        <span class="badge" style={{ background: 'rgba(255,255,255,.25)', color: '#fff' }}>Running</span>
      </div>
      {(d.subjectName || d.activityName) && <div style={{ opacity: .9 }}>{[d.subjectName, d.activityName].filter(Boolean).join(' · ')}</div>}
      <div class="clock" role="timer" aria-label={`Elapsed ${short(props.now - props.session.startAt)}`}>{clock(props.now - props.session.startAt)}</div>
      <div style={{ opacity: .9 }} class="small">Started {timeText(props.session.startAt)}</div>
      <button class="btn stop" onClick={stop}>■ Stop session</button>
    </section>
  );
}

export function CompleteSheet(props: { sessionId: ID; onClose: () => void }) {
  const { app, user, toast } = useCtx();
  const [d] = useState<SessionDetails>(() => app.editor.session(user.id, props.sessionId));
  const [note, setNote] = useState(d.session.note ?? '');
  const [error, setError] = useState<string | null>(null);
  const [discarding, setDiscarding] = useState(false);
  const goals = app.goals.impacts(user.id, d.session, d.session);
  const save = () => { if (attempt(() => app.timer.setNote(user.id, d.session.id, note), setError)) props.onClose(); };
  const s = d.session;
  return (
    <Sheet title="Session complete" onClose={props.onClose} action={<button class="btn link bold" onClick={save}>Save</button>}>
      <div class="center">
        <div class="sub">{d.title}</div>
        <div style={{ font: '700 44px var(--display)' }}>{short((s.endAt ?? s.startAt) - s.startAt)}</div>
        <div class="small muted">{timeText(s.startAt)} – {timeText(s.endAt ?? s.startAt)}</div>
      </div>
      {goals.length > 0 && <>
        <span class="label">Goal progress</span>
        <div class="list">
          {goals.map((g) => (
            <div class="item" key={g.goal.seriesId}>
              <Ring fraction={g.progress.fraction} color={g.color} size={32} />
              <div class="grow"><div class="bold ellipsis">{g.title}</div><div class="small muted">{impactText(g)}</div></div>
            </div>
          ))}
        </div>
      </>}
      <label class="label" for="note">Notes (optional)</label>
      <textarea id="note" maxLength={MAX_NOTE_LENGTH} placeholder="What did you do?" value={note} onInput={(e) => setNote(e.currentTarget.value)} />
      {error && <div class="error" role="alert">{error}</div>}
      <div class="btn-col">
        <button class="btn primary" onClick={save}>Save session</button>
        <button class="btn danger" onClick={() => setDiscarding(true)}>Discard</button>
      </div>
      {discarding && (
        <Dialog title="Discard session?" buttons={<>
          <button class="btn primary" style={{ background: 'var(--danger)' }} onClick={() => {
            app.editor.remove(user.id, s.id);
            props.onClose();
            toast(`Discarded ${d.title}`, () => app.editor.restore(user.id, s.id));
          }}>Discard session</button>
          <button class="btn" onClick={() => setDiscarding(false)}>Keep it</button>
        </>}>It won't count toward your totals.</Dialog>
      )}
    </Sheet>
  );
}

export function CheckInPrompt(props: {
  details: SessionDetails; missed: boolean; dueAt: number; now: number;
  onStillGoing: () => void; onStop: () => void; onStoppedEarlier: () => void;
}) {
  const s = props.details.session;
  return (
    <Dialog title={checkInTitle(props.details.categoryName)} buttons={<>
      <button class="btn primary" onClick={props.onStillGoing}>Still going</button>
      <button class="btn" onClick={props.onStop}>Stop now</button>
      {props.missed && <button class="btn link" onClick={props.onStoppedEarlier}>I stopped earlier…</button>}
    </>}>
      {props.missed
        ? <>Your <b>{props.details.title}</b> timer has been running since {timeText(s.startAt)} ({short(props.now - s.startAt)}). Are you still going?</>
        : <><b>{props.details.title}</b>: {short(props.now - s.startAt)} so far. If nobody answers by {timeText(Math.max(props.dueAt, s.checkInShownAt ?? props.dueAt) + s.checkInInterval)}, the session ends at {timeText(props.dueAt)}.</>}
    </Dialog>
  );
}

export function AutoEndBanner(props: { details: SessionDetails; onEdit: () => void; onDone: () => void }) {
  return (
    <div class="banner" role="status">
      <div class="bold">🔕 Timer stopped</div>
      <div>Your {props.details.title} session ended at {timeText(props.details.session.endAt!)} because a check-in wasn't answered.</div>
      <div class="row" style={{ marginTop: 10 }}>
        <button class="btn small" onClick={props.onEdit}>Edit end time</button>
        <button class="btn small link" onClick={props.onDone}>Done</button>
      </div>
    </div>
  );
}

/** Picks an end time: for a finished session (fix it) or a running one ("I stopped earlier"). */
export function EndTimeSheet(props: { title: string; sessionId: ID; running?: boolean; onClose: (savedId?: ID) => void }) {
  const { app, user } = useCtx();
  const d = app.editor.session(user.id, props.sessionId);
  const s = d.session;
  const initial = s.endAt ?? Math.min(app.now(), s.startAt + s.checkInInterval * Math.max(1, s.checkInsAnswered + 1));
  const [value, setValue] = useState(toLocalInput(initial));
  const [error, setError] = useState<string | null>(null);
  const save = () => {
    // The input has minute precision: an untouched value keeps the exact seconds.
    const t = value === toLocalInput(initial) ? initial : fromLocalInput(value);
    if (t === null) { setError('Pick a date and time.'); return; }
    const r = attempt(() => (props.running ? app.timer.stopAt(user.id, s.id, t) : app.timer.setEndTime(user.id, s.id, t)), setError);
    if (r) props.onClose(r.id);
  };
  return (
    <Sheet title={props.title} onClose={() => props.onClose()} action={<button class="btn link bold" onClick={save}>Save</button>}>
      <p class="sub">{d.title}, started {isoDate(s.startAt) === isoDate(app.now()) ? '' : `${isoDate(s.startAt)} `}{hhmm(s.startAt)}.</p>
      <label class="label" for="endtime">When did you actually stop?</label>
      <input id="endtime" type="datetime-local" value={value} min={toLocalInput(s.startAt)} max={toLocalInput(app.now())} onInput={(e) => setValue(e.currentTarget.value)} />
      {error && <div class="error" role="alert">{error}</div>}
      <div class="btn-col"><button class="btn primary" onClick={save}>Save</button></div>
    </Sheet>
  );
}

export function SessionRow(props: { d: SessionDetails; now: number; onOpen?: () => void }) {
  const s = props.d.session;
  const body = (
    <>
      <div class="icon-tile" style={{ background: `${props.d.color}22`, color: props.d.color }}>{props.d.icon ?? '•'}</div>
      <div class="grow">
        <div class="row" style={{ gap: 6 }}>
          <span class="bold ellipsis">{props.d.title}</span>
          {s.endReason === 'unanswered_check_in' && <span class="badge warn" title="Ended at an unanswered check-in">Auto-ended</span>}
          {s.endAt === null && <span class="badge live">Running</span>}
        </div>
        <div class="small muted">{timeText(s.startAt)}{s.endAt !== null ? ` – ${timeText(s.endAt)}` : ''}</div>
        {s.note && <div class="small ellipsis" aria-label="Note">📝 {s.note}</div>}
      </div>
      <div class="bold">{short((s.endAt ?? props.now) - s.startAt)}</div>
    </>
  );
  return props.onOpen ? <button class="item" onClick={props.onOpen}>{body}</button> : <div class="item">{body}</div>;
}
