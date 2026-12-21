import { useState } from 'preact/hooks';
import { dayRange, dayStart, fromLocalInput, longDate, shortDate, toLocalInput, weekdayShort } from '../core/dates';
import { short } from '../core/format';
import type { SessionDetails } from '../core/timer';
import { MAX_NOTE_LENGTH, weekStartOf, type ID } from '../core/types';
import type { SessionEdit } from '../core/editor';
import { attempt, Dialog, Segment, Sheet, useCtx, useNow } from './kit';
import { SessionRow } from './timer';

export function HistoryScreen(props: { openSession: (id: ID) => void }) {
  const { app, user } = useCtx();
  const now = useNow(app, 15000);
  const [mode, setMode] = useState<'week' | 'day'>('week');
  const [anchor, setAnchor] = useState(now);
  const [query, setQuery] = useState('');
  const [adding, setAdding] = useState(false);
  const ws = weekStartOf(user.settings);
  const week = app.summary.week(user.id, anchor, ws);
  const max = Math.max(3600, ...week.days.map((d) => d.total));
  const today = dayRange(now).start;
  const isCurrentWeek = week.end > now;
  const day = mode === 'day' ? app.summary.day(user.id, anchor) : null;
  const results = query.trim() ? app.editor.search(user.id, query) : null;
  const shift = (weeks: number) => setAnchor((a) => Math.min(dayStart(weeks * 7, a), now));

  return (
    <div class="page">
      <h1>History</h1>
      <input type="search" aria-label="Search notes" placeholder="Search notes" value={query} onInput={(e) => setQuery(e.currentTarget.value)} />
      {results ? (
        <section style={{ marginTop: 12 }}>
          <span class="label">Notes matching “{query.trim()}”</span>
          {results.length ? <div class="list">{results.map((d) => <SessionRow key={d.session.id} d={withDate(d)} now={now} onOpen={() => props.openSession(d.session.id)} />)}</div>
            : <div class="empty">No notes match.</div>}
        </section>
      ) : <>
        <div style={{ margin: '12px 0' }}><Segment label="View" value={mode} options={[['week', 'Week'], ['day', 'Day']]} onChange={setMode} /></div>
        <div class="card">
          <div class="row between" style={{ marginBottom: 8 }}>
            <button class="icon-btn" aria-label="Previous week" onClick={() => shift(-1)}>‹</button>
            <div class="center"><div class="bold">{shortDate(week.start)} – {shortDate(week.end - 1)}</div><div class="small muted">{short(week.total)} total</div></div>
            <button class="icon-btn" aria-label="Next week" disabled={isCurrentWeek} onClick={() => shift(1)}>›</button>
          </div>
          <div class="strip">
            {week.days.map((d) => {
              const future = d.start > today;
              const on = mode === 'day' && d.start === dayRange(anchor).start;
              return (
                <button key={d.start} class={on ? 'on' : ''} disabled={future} aria-label={`${longDate(d.start)}, ${short(d.total)}`}
                  onClick={() => { setAnchor(d.start + 1); setMode('day'); }}>
                  <div class="col" style={{ height: 70 }}>
                    {d.categories.map((c) => <span key={c.categoryId} style={{ height: `${(c.seconds / max) * 100}%`, background: c.color, display: 'block' }} />)}
                  </div>
                  <span>{weekdayShort(d.start).slice(0, 2)}</span>
                  <span class="bold">{new Date(d.start * 1000).getDate()}</span>
                </button>
              );
            })}
          </div>
        </div>
        {mode === 'week' ? (
          <div class="list">
            {[...week.days].reverse().filter((d) => d.start <= today).map((d) => (
              <button key={d.start} class="item" onClick={() => { setAnchor(d.start + 1); setMode('day'); }}>
                <div class="grow"><div class="bold">{longDate(d.start)}</div>
                  <div class="small muted ellipsis">{d.categories.map((c) => `${c.name} ${short(c.seconds)}`).join(' · ') || 'Nothing logged'}</div></div>
                <div class="bold">{short(d.total)}</div>
              </button>
            ))}
          </div>
        ) : day && <>
          <div class="row between"><h2 style={{ margin: '8px 0' }}>{longDate(day.start)}</h2><span class="bold">{short(day.total)}</span></div>
          {day.sessions.length ? <div class="list">{day.sessions.map((d) => <SessionRow key={d.session.id} d={d} now={now} onOpen={() => props.openSession(d.session.id)} />)}</div>
            : <div class="empty">Nothing logged this day.</div>}
          <button class="btn" style={{ width: '100%' }} onClick={() => setAdding(true)}>+ Add a manual entry</button>
        </>}
      </>}
      {adding && day && <SessionForm dayStart={day.start} onClose={() => setAdding(false)} />}
    </div>
  );
}

function withDate(d: SessionDetails): SessionDetails {
  return { ...d, title: `${shortDate(d.session.startAt)} · ${d.title}` };
}

/** Session Detail (edit) when `sessionId` is set, else a manual entry on `dayStart`. */
export function SessionForm(props: { sessionId?: ID; dayStart?: number; onClose: () => void }) {
  const { app, user, toast } = useCtx();
  const existing = props.sessionId ? app.editor.session(user.id, props.sessionId) : null;
  const s = existing?.session;
  const now = app.now();
  const defaultStart = Math.min(dayStart(0, props.dayStart ?? now) + 9 * 3600, now - 3600);
  const [startAt, setStart] = useState(toLocalInput(s?.startAt ?? defaultStart));
  const [endAt, setEnd] = useState(s ? (s.endAt !== null ? toLocalInput(s.endAt) : '') : toLocalInput(defaultStart + 3600));
  const [categoryId, setCategory] = useState<ID>(s?.categoryId ?? app.categories.categories(user.id)[0]?.id ?? '');
  const [subjectId, setSubject] = useState<ID | null>(s?.subjectId ?? null);
  const [activityId, setActivity] = useState<ID | null>(s?.activityId ?? null);
  const [note, setNote] = useState(s?.note ?? '');
  const [error, setError] = useState<string | null>(null);
  const [overlap, setOverlap] = useState<SessionDetails[] | null>(null);
  const [deleting, setDeleting] = useState(false);
  const running = !!s && s.endAt === null;

  const cats = app.categories.categories(user.id);
  const l = app.categories.lookup(user.id);
  if (s && !cats.some((c) => c.id === s.categoryId) && l.categories.get(s.categoryId)) cats.push(l.categories.get(s.categoryId)!);
  const choices = (kind: 'subject' | 'activity') => {
    const list = app.categories.subcategories(user.id, categoryId, kind);
    const own = kind === 'subject' ? s?.subjectId : s?.activityId;
    if (own && s?.categoryId === categoryId && !list.some((x) => x.id === own) && l.subs.get(own)) list.push(l.subs.get(own)!);
    return list;
  };

  const edit = (): SessionEdit | null => {
    // The inputs have minute precision: untouched values keep their exact seconds.
    const exact = (v: string, original: number | null | undefined) => (original != null && v === toLocalInput(original) ? original : fromLocalInput(v));
    const st = exact(startAt, s?.startAt);
    const en = running ? null : exact(endAt, s?.endAt);
    if (st === null || (!running && en === null)) { setError('Pick a start and end time.'); return null; }
    return { startAt: st, endAt: en, categoryId, subjectId, activityId, note };
  };

  const save = (confirm = false) => {
    const e = edit();
    if (!e) return;
    // Warn about overlaps only when the times are new or changed (not for a note edit).
    const timesChanged = !s || e.startAt !== s.startAt || e.endAt !== s.endAt;
    if (!confirm && timesChanged) {
      const o = app.editor.overlaps(user.id, e.startAt, e.endAt, s?.id);
      if (o.length) { setOverlap(o); return; }
    }
    setOverlap(null);
    const ok = attempt(() => (s ? app.editor.save(user.id, s.id, e) : app.editor.addManual(user.id, e)), setError);
    if (ok) props.onClose();
  };

  const remove = () => {
    if (!s) return;
    app.editor.remove(user.id, s.id);
    props.onClose();
    toast(`Deleted ${existing!.title}`, () => app.editor.restore(user.id, s.id));
  };

  return (
    <Sheet title={existing ? existing.title : 'Manual entry'} label={existing ? 'Session detail' : 'Manual entry'} onClose={props.onClose}
      action={<button class="btn link bold" onClick={() => save()}>{existing ? 'Save' : 'Add'}</button>}>
      {s?.endReason === 'unanswered_check_in' && (
        <div class="banner small">This session ended at a check-in that wasn't answered. Fix the end time if you kept going.</div>
      )}
      <div class="field"><label class="label" for="f-start">Start</label>
        <input id="f-start" type="datetime-local" value={startAt} max={toLocalInput(now)} onInput={(e) => setStart(e.currentTarget.value)} /></div>
      {running ? <p class="small muted">Still running. Stop it to set an end time.</p> : (
        <div class="field"><label class="label" for="f-end">End</label>
          <input id="f-end" type="datetime-local" value={endAt} max={toLocalInput(now)} onInput={(e) => setEnd(e.currentTarget.value)} /></div>
      )}
      <div class="field"><label class="label" for="f-cat">Category</label>
        <select id="f-cat" value={categoryId} onChange={(e) => { setCategory(e.currentTarget.value); setSubject(null); setActivity(null); }}>
          {cats.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
        </select></div>
      {(['subject', 'activity'] as const).map((kind) => {
        const list = choices(kind);
        if (!list.length) return null;
        const value = kind === 'subject' ? subjectId : activityId;
        const set = kind === 'subject' ? setSubject : setActivity;
        return (
          <div class="field" key={kind}><label class="label" for={`f-${kind}`}>{kind === 'subject' ? 'Subject' : 'Activity'}</label>
            <select id={`f-${kind}`} value={value ?? ''} onChange={(e) => set(e.currentTarget.value || null)}>
              <option value="">None</option>
              {list.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
            </select></div>
        );
      })}
      <div class="field"><label class="label" for="f-note">Note</label>
        <textarea id="f-note" maxLength={MAX_NOTE_LENGTH} value={note} onInput={(e) => setNote(e.currentTarget.value)} /></div>
      {error && <div class="error" role="alert">{error}</div>}
      <div class="btn-col">
        <button class="btn primary" onClick={() => save()}>{existing ? 'Save changes' : 'Add session'}</button>
        {existing && <button class="btn danger" onClick={() => setDeleting(true)}>Delete session</button>}
      </div>
      {overlap && (
        <Dialog title="Overlaps other sessions" buttons={<>
          <button class="btn primary" onClick={() => save(true)}>{existing ? 'Save anyway' : 'Add anyway'}</button>
          <button class="btn" onClick={() => setOverlap(null)}>Cancel</button>
        </>}>This overlaps {overlap.map((o) => o.title).join(', ')}. Time would be counted twice.</Dialog>
      )}
      {deleting && (
        <Dialog title="Delete this session?" buttons={<>
          <button class="btn primary" style={{ background: 'var(--danger)' }} onClick={remove}>Delete</button>
          <button class="btn" onClick={() => setDeleting(false)}>Cancel</button>
        </>}>You can undo this right after.</Dialog>
      )}
    </Sheet>
  );
}
