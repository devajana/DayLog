import { useState } from 'preact/hooks';
import { longDate } from '../core/dates';
import { short } from '../core/format';
import { progressText } from '../core/goals';
import { attempt, Ring, useCtx, useNow } from './kit';
import { RunningCard, SessionRow, useTimer } from './timer';
import type { ID } from '../core/types';

export function TodayScreen(props: { openSession: (id: ID) => void; openGoals: () => void }) {
  const { app, user } = useCtx();
  const now = useNow(app, 1000);
  const { openStart } = useTimer();
  const running = app.timer.running(user.id);
  const day = app.summary.day(user.id, now);
  const categories = app.categories.categories(user.id);
  const goals = app.goals.list(user.id).filter((g) => g.status === 'active').map((g) => ({ g, p: app.goals.progress(g), n: app.goals.name(g) }));
  const promptCat = !user.settings.firstSubjectPromptDismissed ? app.categories.firstSubjectPromptCategory(user.id) : undefined;
  const [subject, setSubject] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  return (
    <div class="page">
      <div class="sub">{longDate(now)}</div>
      <h1>Today</h1>

      {running && <RunningCard session={running} now={now} />}

      {promptCat && (
        <div class="card">
          <div class="bold">🎓 Add your first subject</div>
          <p class="sub" style={{ margin: '6px 0 10px' }}>When you start studying you'll pick a subject, like Algorithms or Databases, so you can see time per subject.</p>
          {subject === null ? (
            <div class="row">
              <button class="btn small" onClick={() => setSubject('')}>Add subject</button>
              <button class="btn small link" onClick={() => app.users.updateSettings(user.id, { firstSubjectPromptDismissed: true })}>Not now</button>
            </div>
          ) : (
            <form class="row" onSubmit={(e) => { e.preventDefault(); if (attempt(() => app.categories.addSubcategory(user.id, promptCat.id, 'subject', subject), setError)) setSubject(null); }}>
              <input type="text" aria-label="Subject name" placeholder="e.g. Calculus" value={subject} autoFocus onInput={(e) => setSubject(e.currentTarget.value)} />
              <button class="btn" type="submit">Add</button>
            </form>
          )}
          {error && <div class="error" role="alert">{error}</div>}
        </div>
      )}

      <section class="card" aria-label="Logged today">
        <div class="row between"><span class="label" style={{ margin: 0 }}>Logged today</span><span class="bold" style={{ font: '700 22px var(--display)' }}>{short(day.total)}</span></div>
        {day.total > 0 ? <>
          <div class="bar" style={{ margin: '12px 0' }}>
            {day.categories.map((c) => <span key={c.categoryId} style={{ width: `${(c.seconds / day.total) * 100}%`, background: c.color }} />)}
          </div>
          {day.categories.map((c) => (
            <div key={c.categoryId} style={{ marginBottom: 8 }}>
              <div class="row between"><span class="row" style={{ gap: 8 }}><span class="dot" style={{ background: c.color }} /><b>{c.name}</b></span><span>{short(c.seconds)}</span></div>
              {[...c.subjects, ...c.activities].length > 0 && (
                <div class="small muted" style={{ marginLeft: 18 }}>{[...c.subjects, ...c.activities].map((i) => `${i.name} ${short(i.seconds)}`).join(' · ')}</div>
              )}
            </div>
          ))}
        </> : <p class="sub" style={{ marginBottom: 0 }}>Nothing logged yet. Start a timer below.</p>}
      </section>

      {goals.length > 0 && (
        <section class="card" aria-label="Goals">
          <div class="row between"><span class="label" style={{ margin: 0 }}>Goals</span><button class="btn link small" onClick={props.openGoals}>See all</button></div>
          <div class="row wrap" style={{ gap: 16, marginTop: 10 }}>
            {goals.slice(0, 4).map(({ g, p, n }) => (
              <div key={g.seriesId} class="center" style={{ width: 72 }} aria-label={`${n.name}: ${progressText(p)}`}>
                <Ring fraction={p.fraction} color={n.color} size={52} />
                <div class="small bold ellipsis">{n.name}</div>
                <div class="small muted">{Math.round(p.fraction * 100)}%</div>
              </div>
            ))}
          </div>
        </section>
      )}

      <span class="label">Start a timer</span>
      <div class="list">
        {categories.map((c) => (
          <button key={c.id} class="item" onClick={() => openStart(c.id)} aria-label={`Start ${c.name}`}>
            <div class="icon-tile" style={{ background: `${c.color}22`, color: c.color }}>{c.icon ?? '•'}</div>
            <div class="grow bold">{c.name}</div>
            <div class="icon-btn" style={{ background: c.color, color: '#fff' }} aria-hidden="true">▶</div>
          </button>
        ))}
        {categories.length === 0 && <div class="empty">No categories. Add one in Settings.</div>}
      </div>

      <span class="label">Today's sessions</span>
      {day.sessions.length > 0 ? (
        <div class="list">{day.sessions.map((d) => <SessionRow key={d.session.id} d={d} now={now} onOpen={() => props.openSession(d.session.id)} />)}</div>
      ) : <div class="empty">No sessions yet today.</div>}
    </div>
  );
}
