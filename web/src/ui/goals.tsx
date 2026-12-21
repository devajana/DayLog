import { useState } from 'preact/hooks';
import { dayStart, fromDateInput, isoDate } from '../core/dates';
import * as G from '../core/goals';
import { weekStartOf, type Goal, type GoalMetric, type GoalPeriod, type ID } from '../core/types';
import { attempt, Dialog, Ring, Segment, Sheet, useCtx, useNow } from './kit';

export function GoalsScreen() {
  const { app, user } = useCtx();
  const now = useNow(app, 15000);
  const [editing, setEditing] = useState<Goal | 'new' | null>(null);
  const [deleting, setDeleting] = useState<Goal | null>(null);
  const ws = weekStartOf(user.settings);
  const goals = app.goals.list(user.id);
  const groups: [string, Goal[]][] = [
    ['Active', goals.filter((g) => g.status === 'active')],
    ['Paused', goals.filter((g) => g.status === 'paused')],
    ['Archived', goals.filter((g) => g.status === 'archived')],
  ];
  return (
    <div class="page">
      <div class="row between"><h1>Goals</h1><button class="icon-btn" aria-label="New goal" onClick={() => setEditing('new')}>＋</button></div>
      {goals.length === 0 && (
        <div class="card center">
          <p class="sub">Set a target, like 10 hours of Study a week or 3 runs a week, and DayLog tracks it for you.</p>
          <button class="btn primary" onClick={() => setEditing('new')}>New goal</button>
        </div>
      )}
      {groups.filter(([, list]) => list.length).map(([name, list]) => (
        <section key={name}>
          <span class="label">{name}</span>
          <div class="list">
            {list.map((g) => {
              const p = app.goals.progress(g);
              const n = app.goals.name(g);
              const history = app.goals.history(g);
              return (
                <div key={g.seriesId} class="item" style={{ alignItems: 'flex-start' }}>
                  <Ring fraction={p.fraction} color={n.color} size={48} label={`${Math.round(p.fraction * 100)}%`} />
                  <div class="grow">
                    <div class="bold">{G.title(g, n.name)}</div>
                    <div class="small">{G.progressText(p)}{p.isMet ? ' ✓' : ''}</div>
                    <div class="small muted">{G.schedule(g)} · {G.footnote(g, history, now, ws)}</div>
                    <div class="row wrap" style={{ gap: 4, marginTop: 6 }}>
                      <button class="btn small" onClick={() => setEditing(g)}>Edit</button>
                      {g.status === 'active' && <button class="btn small" onClick={() => app.goals.setStatus(user.id, g.seriesId, 'paused')}>Pause</button>}
                      {g.status !== 'active' && <button class="btn small" onClick={() => app.goals.setStatus(user.id, g.seriesId, 'active')}>{g.status === 'paused' ? 'Resume' : 'Restore'}</button>}
                      {g.status !== 'archived' && <button class="btn small" onClick={() => app.goals.setStatus(user.id, g.seriesId, 'archived')}>Archive</button>}
                      <button class="btn small danger" onClick={() => setDeleting(g)}>Delete</button>
                    </div>
                  </div>
                </div>
              );
            })}
          </div>
        </section>
      ))}
      {editing && <GoalForm goal={editing === 'new' ? null : editing} onClose={() => setEditing(null)} />}
      {deleting && (
        <Dialog title="Delete goal?" buttons={<>
          <button class="btn primary" style={{ background: 'var(--danger)' }} onClick={() => { app.goals.remove(user.id, deleting.seriesId); setDeleting(null); }}>Delete goal</button>
          <button class="btn" onClick={() => setDeleting(null)}>Cancel</button>
        </>}>{G.title(deleting, app.goals.name(deleting).name)} and its history will be removed. Your sessions stay.</Dialog>
      )}
    </div>
  );
}

const STEP: Record<GoalMetric, number> = { minutes: 30, sessions: 1 };

export function GoalForm(props: { goal: Goal | null; onClose: () => void }) {
  const { app, user } = useCtx();
  const cats = app.categories.categories(user.id);
  const g = props.goal;
  const [d, setD] = useState<G.GoalDraft>(g ? {
    categoryId: g.categoryId, activityId: g.activityId, subjectId: g.subjectId, metric: g.metric, target: g.target, period: g.period, repeats: g.repeats, endAt: g.endAt,
  } : { categoryId: cats[0]?.id ?? '', activityId: null, subjectId: null, metric: 'minutes', target: 600, period: 'weekly', repeats: true, endAt: null });
  const [error, setError] = useState<string | null>(null);
  const set = (patch: Partial<G.GoalDraft>) => setD((x) => {
    const next = { ...x, ...patch };
    next.target = Math.min(next.target, G.maxTarget(next));
    return next;
  });
  if (!cats.length) {
    return <Sheet title="New goal" onClose={props.onClose}><p class="sub">Add a category in Settings first.</p></Sheet>;
  }
  const subs = [...app.categories.subcategories(user.id, d.categoryId, 'subject'), ...app.categories.subcategories(user.id, d.categoryId, 'activity')];
  const subValue = d.subjectId ?? d.activityId ?? '';
  const name = (() => { const l = app.categories.lookup(user.id); return (subValue && l.subs.get(subValue)?.name) || l.categories.get(d.categoryId)?.name || ''; })();
  const save = () => {
    const ok = attempt(() => (g ? app.goals.update(user.id, g.seriesId, d) : app.goals.create(user.id, d)), setError);
    if (ok) props.onClose();
  };
  const step = (dir: number) => set({ target: Math.max(1, Math.min(G.maxTarget(d), d.target + dir * (d.metric === 'minutes' && d.target < 60 ? 5 : STEP[d.metric]))) });
  return (
    <Sheet title={g ? 'Edit goal' : 'New goal'} onClose={props.onClose} action={<button class="btn link bold" onClick={save}>Save</button>}>
      <label class="label" for="g-cat">Activity</label>
      <select id="g-cat" value={d.categoryId} onChange={(e) => set({ categoryId: e.currentTarget.value, subjectId: null, activityId: null })}>
        {cats.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
      </select>
      {subs.length > 0 && <>
        <label class="label" for="g-sub">Sub-category (optional)</label>
        <select id="g-sub" value={subValue} onChange={(e) => {
          const id: ID = e.currentTarget.value;
          const sub = subs.find((s) => s.id === id);
          set({ subjectId: sub?.kind === 'subject' ? id : null, activityId: sub?.kind === 'activity' ? id : null });
        }}>
          <option value="">Any</option>
          {subs.map((s) => <option key={s.id} value={s.id}>{s.name} ({s.kind})</option>)}
        </select>
      </>}
      <span class="label">Measure</span>
      <Segment label="Measure" value={d.metric} options={[['minutes', 'Time spent'], ['sessions', 'Sessions']]}
        onChange={(m) => set({ metric: m, target: m === 'sessions' ? 3 : 600 })} />
      <span class="label">Target</span>
      <div class="stepper">
        <button class="icon-btn" aria-label="Less" onClick={() => step(-1)}>−</button>
        <div class="val" aria-live="polite">{d.metric === 'minutes' ? G.shortTarget(d.target) : G.amount('sessions', d.target)}</div>
        <button class="icon-btn" aria-label="More" onClick={() => step(1)}>+</button>
      </div>
      <span class="label">Every</span>
      <Segment label="Period" value={d.period} options={[['daily', 'Day'], ['weekly', 'Week'], ['monthly', 'Month']] as [GoalPeriod, string][]} onChange={(p) => set({ period: p })} />
      {d.period === 'weekly' && <p class="small muted">{G.weekNote(weekStartOf(user.settings))}</p>}
      <label class="row" style={{ marginTop: 16 }}>
        <input type="checkbox" checked={d.repeats} onChange={(e) => set({ repeats: e.currentTarget.checked })} /> Renew every {G.PERIOD_NOUN[d.period]}
      </label>
      {!d.repeats && <>
        <label class="label" for="g-until">Until (last day)</label>
        <input id="g-until" type="date" value={d.endAt ? isoDate(d.endAt - 1) : ''} onInput={(e) => {
          const t = fromDateInput(e.currentTarget.value);
          set({ endAt: t === null ? null : dayStart(1, t) });
        }} />
      </>}
      <p class="hint">{G.sentence(name, d)}</p>
      {error && <div class="error" role="alert">{error}</div>}
      <div class="btn-col"><button class="btn primary" onClick={save}>{g ? 'Save goal' : 'Create goal'}</button></div>
    </Sheet>
  );
}
