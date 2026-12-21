import { useRef, useState } from 'preact/hooks';
import { exportBackup, importBackup } from '../core/backup';
import { COLORS } from '../core/categories';
import { csvFileName, sessionsCsv } from '../core/csv';
import { isoDate, WEEKDAYS } from '../core/dates';
import { ALLOWED_CHECK_IN_MINUTES, weekStartOf, type Category, type ID, type Subcategory, type SubcategoryKind } from '../core/types';
import { attempt, Dialog, download, Sheet, useCtx } from './kit';

export function SettingsScreen(props: { notifications: { state: string; request: () => void } }) {
  const { app, user, switchUser, toast } = useCtx();
  const [renaming, setRenaming] = useState<string | null>(null);
  const [deleting, setDeleting] = useState(false);
  const [cats, setCats] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const file = useRef<HTMLInputElement>(null);

  const restore = async (f: File | undefined) => {
    if (!f) return;
    const text = await f.text();
    const result = attempt(() => importBackup(app.store, text), setError);
    if (result) toast(`Restored: ${result.added} added, ${result.updated} updated.`);
    if (file.current) file.current.value = '';
  };

  return (
    <div class="page">
      <h1>Settings</h1>
      {app.store.saveError && <div class="error" role="alert">{app.store.saveError}</div>}

      <span class="label">Profile</span>
      <div class="list">
        <div class="item"><div class="icon-tile" style={{ background: 'var(--accent-tint)', color: 'var(--accent-text)' }}>{user.name.slice(0, 1).toUpperCase()}</div>
          <div class="grow bold">{user.name}</div></div>
        <button class="item" onClick={() => setRenaming(user.name)}>Rename…</button>
        <button class="item" onClick={switchUser}>Switch user</button>
        <button class="item" style={{ color: 'var(--danger)' }} onClick={() => setDeleting(true)}>Delete this profile…</button>
      </div>

      <span class="label">Tracking</span>
      <div class="list">
        <button class="item" onClick={() => setCats(true)}><span class="grow">Categories</span><span class="muted">›</span></button>
      </div>
      <p class="small muted">Add, rename, reorder and archive categories, subjects and activities.</p>

      <span class="label">Check-ins</span>
      <div class="card">
        <label class="label" for="s-interval" style={{ marginTop: 0 }}>Ask “Still going?” every</label>
        <select id="s-interval" value={user.settings.checkInMinutes ?? 30} onChange={(e) => app.users.updateSettings(user.id, { checkInMinutes: Number(e.currentTarget.value) })}>
          {ALLOWED_CHECK_IN_MINUTES.map((m) => <option key={m} value={m}>{m} minutes</option>)}
        </select>
        <p class="small muted">Applies to timers you start from now on. While DayLog is open, the question pops up on screen. If you leave
          the page, DayLog asks when you come back instead of ending the timer, because a website can't notify a closed page. A shown
          check-in left unanswered for one more interval ends the session at the check-in's time.</p>
        {props.notifications.state === 'default' && <button class="btn small" onClick={props.notifications.request}>Also notify me when the page is in the background</button>}
        {props.notifications.state === 'granted' && <p class="small">✓ Background notifications are on (they only work while the page is still open in a tab).</p>}
        {props.notifications.state === 'denied' && <p class="small muted">Notifications are blocked for this site in your browser settings.</p>}
      </div>

      <span class="label">Days and weeks</span>
      <div class="card">
        <label class="label" for="s-week" style={{ marginTop: 0 }}>Weeks start on</label>
        <select id="s-week" value={weekStartOf(user.settings)} onChange={(e) => app.users.updateSettings(user.id, { weekStartsOn: Number(e.currentTarget.value) })}>
          {WEEKDAYS.map((d, i) => <option key={d} value={i + 1}>{d}</option>)}
        </select>
        <p class="small muted">Days roll over at midnight in this device's time zone.</p>
      </div>

      <span class="label">Your data</span>
      <div class="list">
        <button class="item" onClick={() => download(csvFileName(user.name, app.now()), sessionsCsv(app.store, user.id, app.now()), 'text/csv')}>⬇︎ Export sessions as CSV</button>
        <button class="item" onClick={() => download(`DayLog-backup-${isoDate(app.now())}.json`, JSON.stringify(exportBackup(app.store, app.now())), 'application/json')}>⬇︎ Download a backup</button>
        <button class="item" onClick={() => file.current?.click()}>⬆︎ Restore from a backup…</button>
      </div>
      <input ref={file} type="file" accept="application/json,.json" style={{ display: 'none' }} aria-label="Backup file" onChange={(e) => restore(e.currentTarget.files?.[0])} />
      {error && <div class="error" role="alert">{error}</div>}
      <p class="small muted">Your data lives only in this browser on this device. Download a backup now and then: clearing Safari's website
        data deletes it. A backup also moves your data to another phone or browser.</p>

      <span class="label">Install</span>
      <div class="card small">
        <b>iPhone:</b> open this page in Safari, tap Share, then <b>Add to Home Screen</b>. DayLog then opens full screen like an app and works offline.<br />
        <b>Android:</b> in Chrome, tap ⋮ then <b>Install app</b>.
      </div>

      {renaming !== null && (
        <Sheet title="Rename profile" onClose={() => setRenaming(null)} action={<button class="btn link bold" onClick={() => { if (attempt(() => app.users.rename(user.id, renaming), setError)) setRenaming(null); }}>Save</button>}>
          <input type="text" aria-label="Profile name" value={renaming} autoFocus onInput={(e) => setRenaming(e.currentTarget.value)} />
          {error && <div class="error" role="alert">{error}</div>}
        </Sheet>
      )}
      {deleting && (
        <Dialog title={`Delete ${user.name}?`} buttons={<>
          <button class="btn primary" style={{ background: 'var(--danger)' }} onClick={() => { app.users.remove(user.id); setDeleting(false); switchUser(); }}>Delete profile</button>
          <button class="btn" onClick={() => setDeleting(false)}>Cancel</button>
        </>}>All of this profile's sessions, categories and goals will be removed from this device.</Dialog>
      )}
      {cats && <CategoriesSheet onClose={() => setCats(false)} />}
    </div>
  );
}

function CategoriesSheet(props: { onClose: () => void }) {
  const { app, user } = useCtx();
  const [open, setOpen] = useState<ID | 'new' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const all = app.categories.categories(user.id, true);
  const active = all.filter((c) => !c.archivedAt);
  const archived = all.filter((c) => c.archivedAt);
  const move = (i: number, dir: number) => {
    const ids = active.map((c) => c.id);
    [ids[i], ids[i + dir]] = [ids[i + dir], ids[i]];
    attempt(() => app.categories.reorderCategories(user.id, ids), setError);
  };
  return (
    <Sheet title="Categories" onClose={props.onClose} action={<button class="btn link bold" onClick={() => setOpen('new')}>Add</button>}>
      <div class="list">
        {active.map((c, i) => (
          <div key={c.id} class="item">
            <div class="icon-tile" style={{ background: `${c.color}22`, color: c.color }}>{c.icon ?? '•'}</div>
            <button class="grow bold" style={{ background: 'none', border: 0, textAlign: 'left', padding: 0 }} onClick={() => setOpen(c.id)}>{c.name}</button>
            <button class="btn small" aria-label={`Move ${c.name} up`} disabled={i === 0} onClick={() => move(i, -1)}>↑</button>
            <button class="btn small" aria-label={`Move ${c.name} down`} disabled={i === active.length - 1} onClick={() => move(i, 1)}>↓</button>
          </div>
        ))}
      </div>
      {archived.length > 0 && <>
        <span class="label">Archived</span>
        <div class="list">{archived.map((c) => (
          <div key={c.id} class="item"><span class="grow muted">{c.name}</span>
            <button class="btn small" onClick={() => attempt(() => app.categories.restoreCategory(user.id, c.id), setError)}>Restore</button></div>
        ))}</div>
      </>}
      {error && <div class="error" role="alert">{error}</div>}
      {open === 'new' && <CategoryForm onClose={() => setOpen(null)} />}
      {open && open !== 'new' && <CategoryDetail id={open} onClose={() => setOpen(null)} />}
    </Sheet>
  );
}

function CategoryForm(props: { category?: Category; onClose: () => void }) {
  const { app, user } = useCtx();
  const c = props.category;
  const [name, setName] = useState(c?.name ?? '');
  const [color, setColor] = useState(c?.color ?? COLORS[2]);
  const [icon, setIcon] = useState(c?.icon ?? '');
  const [error, setError] = useState<string | null>(null);
  const save = () => {
    const ok = attempt(() => {
      if (!c) return app.categories.addCategory(user.id, name, color, icon);
      app.categories.renameCategory(user.id, c.id, name);
      return app.categories.updateCategoryAppearance(user.id, c.id, color, icon);
    }, setError);
    if (ok) props.onClose();
  };
  return (
    <Sheet title={c ? 'Edit category' : 'New category'} onClose={props.onClose} action={<button class="btn link bold" onClick={save}>Save</button>}>
      <label class="label" for="c-name">Name</label>
      <input id="c-name" type="text" value={name} placeholder="e.g. Music" autoFocus onInput={(e) => setName(e.currentTarget.value)} />
      <span class="label">Color</span>
      <div class="row wrap">{COLORS.map((x) => (
        <button key={x} aria-label={`Color ${x}`} aria-pressed={x === color} onClick={() => setColor(x)}
          style={{ width: 36, height: 36, borderRadius: '50%', background: x, border: x === color ? '3px solid var(--ink)' : '3px solid transparent' }} />
      ))}</div>
      <label class="label" for="c-icon">Icon (an emoji, optional)</label>
      <input id="c-icon" type="text" value={icon} placeholder="🎸" onInput={(e) => setIcon(e.currentTarget.value)} />
      {error && <div class="error" role="alert">{error}</div>}
      <div class="btn-col"><button class="btn primary" onClick={save}>Save</button></div>
    </Sheet>
  );
}

function CategoryDetail(props: { id: ID; onClose: () => void }) {
  const { app, user } = useCtx();
  const [editing, setEditing] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const cat = app.categories.lookup(user.id).categories.get(props.id);
  if (!cat || cat.deletedAt) return null;
  const used = app.categories.idsWithHistory(user.id);
  const isStudy = cat.name.toLowerCase() === 'study';
  const kinds: SubcategoryKind[] = isStudy || app.categories.subcategories(user.id, cat.id, 'subject', true).length ? ['subject', 'activity'] : ['activity', 'subject'];
  return (
    <Sheet title={cat.name} onClose={props.onClose} action={<button class="btn link bold" onClick={() => setEditing(true)}>Edit</button>}>
      {kinds.map((k) => <SubList key={k} category={cat} kind={k} used={used} setError={setError} />)}
      {error && <div class="error" role="alert">{error}</div>}
      <div class="btn-col">
        {cat.archivedAt
          ? <button class="btn" onClick={() => attempt(() => app.categories.restoreCategory(user.id, cat.id), setError)}>Restore category</button>
          : <button class="btn" onClick={() => { if (attempt(() => app.categories.archiveCategory(user.id, cat.id), setError)) props.onClose(); }}>Archive category</button>}
        {!used.has(cat.id) && <button class="btn danger" onClick={() => { if (attempt(() => app.categories.deleteCategory(user.id, cat.id), setError)) props.onClose(); }}>Delete category</button>}
      </div>
      <p class="small muted">Archive hides it from Today and the pickers; your history stays. Delete is only offered when nothing was logged in it.</p>
      {editing && <CategoryForm category={cat} onClose={() => setEditing(false)} />}
    </Sheet>
  );
}

function SubList(props: { category: Category; kind: SubcategoryKind; used: Set<ID>; setError: (m: string | null) => void }) {
  const { app, user } = useCtx();
  const [adding, setAdding] = useState<string | null>(null);
  const [renaming, setRenaming] = useState<{ id: ID; name: string } | null>(null);
  const all = app.categories.subcategories(user.id, props.category.id, props.kind, true);
  const active = all.filter((s) => !s.archivedAt);
  const archived = all.filter((s) => s.archivedAt);
  const title = props.kind === 'subject' ? 'Subjects' : 'Activities';
  const move = (i: number, dir: number) => {
    const ids = active.map((s) => s.id);
    [ids[i], ids[i + dir]] = [ids[i + dir], ids[i]];
    attempt(() => app.categories.reorderSubcategories(user.id, props.category.id, props.kind, ids), props.setError);
  };
  const row = (s: Subcategory, i: number) => (
    <div key={s.id} class="item">
      {renaming?.id === s.id ? (
        <form class="row grow" onSubmit={(e) => { e.preventDefault(); if (attempt(() => app.categories.renameSubcategory(user.id, s.id, renaming.name), props.setError)) setRenaming(null); }}>
          <input type="text" aria-label={`Rename ${s.name}`} value={renaming.name} autoFocus onInput={(e) => setRenaming({ id: s.id, name: e.currentTarget.value })} />
          <button class="btn small" type="submit">Save</button>
        </form>
      ) : <>
        <button class="grow" style={{ background: 'none', border: 0, textAlign: 'left', padding: 0 }} onClick={() => setRenaming({ id: s.id, name: s.name })}>{s.name}</button>
        <button class="btn small" aria-label={`Move ${s.name} up`} disabled={i === 0} onClick={() => move(i, -1)}>↑</button>
        <button class="btn small" aria-label={`Move ${s.name} down`} disabled={i === active.length - 1} onClick={() => move(i, 1)}>↓</button>
        <button class="btn small" onClick={() => attempt(() => app.categories.archiveSubcategory(user.id, s.id), props.setError)}>Archive</button>
        {!props.used.has(s.id) && <button class="btn small danger" aria-label={`Delete ${s.name}`} onClick={() => attempt(() => app.categories.deleteSubcategory(user.id, s.id), props.setError)}>✕</button>}
      </>}
    </div>
  );
  return (
    <section>
      <span class="label">{title}</span>
      <div class="list">
        {active.map(row)}
        {adding === null ? <button class="item" style={{ color: 'var(--accent-text)' }} onClick={() => setAdding('')}>+ Add {props.kind}</button> : (
          <form class="item" onSubmit={(e) => { e.preventDefault(); if (attempt(() => app.categories.addSubcategory(user.id, props.category.id, props.kind, adding), props.setError)) setAdding(null); }}>
            <input type="text" aria-label={`New ${props.kind} name`} value={adding} autoFocus onInput={(e) => setAdding(e.currentTarget.value)} />
            <button class="btn small" type="submit">Add</button>
          </form>
        )}
      </div>
      {archived.length > 0 && (
        <div class="list">{archived.map((s) => (
          <div key={s.id} class="item"><span class="grow muted">{s.name} (archived)</span>
            <button class="btn small" onClick={() => attempt(() => app.categories.restoreSubcategory(user.id, s.id), props.setError)}>Restore</button></div>
        ))}</div>
      )}
    </section>
  );
}
