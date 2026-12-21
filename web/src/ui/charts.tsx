import { useState } from 'preact/hooks';
import { dayStart, longDate, monthRange, monthTitle, shortDate, weekdayShort } from '../core/dates';
import { short } from '../core/format';
import { weekStartOf } from '../core/types';
import { Segment, useCtx, useNow } from './kit';

export function ChartsScreen() {
  const { app, user } = useCtx();
  const now = useNow(app, 30000);
  const [mode, setMode] = useState<'week' | 'month'>('week');
  const [anchor, setAnchor] = useState(now);
  const ws = weekStartOf(user.settings);
  const summary = mode === 'week' ? app.summary.week(user.id, anchor, ws) : app.summary.month(user.id, anchor);
  const max = Math.max(3600, ...summary.days.map((d) => d.total));
  const step = (dir: number) => setAnchor((a) => (mode === 'week' ? dayStart(dir * 7, a) : dir < 0 ? monthRange(a).start - 1 : monthRange(a).end));
  const isCurrent = summary.end > now;
  return (
    <div class="page">
      <h1>Charts</h1>
      <Segment label="Range" value={mode} options={[['week', 'Week'], ['month', 'Month']]} onChange={(m) => { setMode(m); setAnchor(now); }} />
      <div class="card" style={{ marginTop: 12 }}>
        <div class="row between">
          <button class="icon-btn" aria-label="Previous" onClick={() => step(-1)}>‹</button>
          <div class="center">
            <div class="bold">{mode === 'week' ? `${shortDate(summary.start)} – ${shortDate(summary.end - 1)}` : monthTitle(summary.start)}</div>
            <div style={{ font: '700 26px var(--display)' }}>{short(summary.total)}</div>
          </div>
          <button class="icon-btn" aria-label="Next" disabled={isCurrent} onClick={() => step(1)}>›</button>
        </div>
        {summary.total > 0 ? <>
          <div class="chart" role="img" aria-label={`Hours chart, ${short(summary.total)} in total`}>
            {summary.days.map((d) => (
              <div key={d.start} class="c" title={`${longDate(d.start)}: ${short(d.total)}`} style={{ height: `${Math.max(2, (d.total / max) * 100)}%` }}>
                {d.categories.map((c) => <span key={c.categoryId} style={{ display: 'block', height: `${(c.seconds / Math.max(1, d.total)) * 100}%`, background: c.color }} />)}
              </div>
            ))}
          </div>
          <div class="chart-x">{summary.days.map((d, i) => <span key={d.start}>{mode === 'week' ? weekdayShort(d.start) : (i % 5 === 0 ? new Date(d.start * 1000).getDate() : '')}</span>)}</div>
        </> : <div class="empty">Nothing logged in this period.</div>}
      </div>
      {summary.bestDay && (
        <div class="card row between">
          <div><div class="bold">Best day</div><div class="sub">{longDate(summary.bestDay.start)}</div></div>
          <div class="bold" style={{ font: '700 22px var(--display)' }}>{short(summary.bestDay.total)}</div>
        </div>
      )}
      {summary.categories.length > 0 && (
        <div class="list">
          {summary.categories.map((c) => (
            <div key={c.categoryId} class="item">
              <span class="dot" style={{ background: c.color }} />
              <div class="grow"><div class="bold">{c.name}</div>
                <div class="small muted">{c.sessionCount} session{c.sessionCount === 1 ? '' : 's'} · {Math.round((c.seconds / summary.total) * 100)}%</div>
                {[...c.subjects, ...c.activities].length > 0 && <div class="small muted ellipsis">{[...c.subjects, ...c.activities].map((i) => `${i.name} ${short(i.seconds)}`).join(' · ')}</div>}
              </div>
              <div class="bold">{short(c.seconds)}</div>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}
