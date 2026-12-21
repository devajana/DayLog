import { createContext, type ComponentChildren } from 'preact';
import { useContext, useEffect, useState } from 'preact/hooks';
import type { DayLog } from '../core/app';
import { AppError, type User } from '../core/types';

export interface Ctx {
  app: DayLog;
  user: User;
  /** Back to the profile picker. */
  switchUser: () => void;
  toast: (message: string, undo?: () => void) => void;
}
export const AppCtx = createContext<Ctx>(null as never);
export const useCtx = () => useContext(AppCtx);

/** Re-renders whenever stored data changes (here or in another tab). */
export function useStoreVersion(app: DayLog): number {
  const [v, setV] = useState(0);
  useEffect(() => app.store.subscribe(() => setV((n) => n + 1)), [app]);
  return v;
}

/** The current time in seconds, refreshed every `ms`. */
export function useNow(app: DayLog, ms = 1000): number {
  const [now, setNow] = useState(app.now());
  useEffect(() => {
    const id = setInterval(() => setNow(app.now()), ms);
    const wake = () => setNow(app.now());
    document.addEventListener('visibilitychange', wake);
    return () => { clearInterval(id); document.removeEventListener('visibilitychange', wake); };
  }, [app, ms]);
  return now;
}

export const message = (e: unknown) => (e instanceof AppError ? e.message : 'Something went wrong. Please try again.');

/** Runs `fn`; returns its result, or puts the error message in `setError` and returns undefined. */
export function attempt<T>(fn: () => T, setError: (m: string | null) => void): T | undefined {
  try { const r = fn(); setError(null); return r; } catch (e) {
    if (!(e instanceof AppError)) console.error(e);
    setError(message(e));
    return undefined;
  }
}

export function Sheet(props: { title: string; onClose: () => void; children: ComponentChildren; action?: ComponentChildren; label?: string }) {
  useEffect(() => {
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') props.onClose(); };
    document.addEventListener('keydown', key);
    return () => document.removeEventListener('keydown', key);
  }, [props.onClose]);
  return (
    <div class="overlay" onClick={(e) => { if (e.target === e.currentTarget) props.onClose(); }}>
      <div class="sheet" role="dialog" aria-modal="true" aria-label={props.label ?? props.title}>
        <div class="sheet-head">
          <button class="btn link" onClick={props.onClose}>Cancel</button>
          <h2 class="grow center ellipsis">{props.title}</h2>
          <div style={{ minWidth: 64, textAlign: 'right' }}>{props.action}</div>
        </div>
        {props.children}
      </div>
    </div>
  );
}

export function Dialog(props: { title: string; children?: ComponentChildren; buttons: ComponentChildren }) {
  return (
    <div class="overlay center">
      <div class="dialog" role="alertdialog" aria-modal="true" aria-label={props.title}>
        <h2>{props.title}</h2>
        {props.children && <div class="sub">{props.children}</div>}
        <div class="btn-col">{props.buttons}</div>
      </div>
    </div>
  );
}

export function Segment<T extends string>(props: { value: T; options: [T, string][]; onChange: (v: T) => void; label: string }) {
  return (
    <div class="segment" role="radiogroup" aria-label={props.label}>
      {props.options.map(([v, text]) => (
        <button key={v} role="radio" aria-checked={props.value === v} class={props.value === v ? 'on' : ''} onClick={() => props.onChange(v)}>{text}</button>
      ))}
    </div>
  );
}

export function Chip(props: { text: string; on: boolean; color: string; onClick: () => void; tile?: boolean }) {
  return (
    <button class={`${props.tile ? 'tile' : 'chip'}${props.on ? ' on' : ''}`} aria-pressed={props.on}
      style={props.on ? { background: props.color } : undefined} onClick={props.onClick}>{props.text}</button>
  );
}

export function Ring(props: { fraction: number; color: string; size?: number; label?: string }) {
  const size = props.size ?? 44;
  const r = (size - 6) / 2;
  const c = 2 * Math.PI * r;
  return (
    <svg class="ring" width={size} height={size} viewBox={`0 0 ${size} ${size}`} role="img" aria-label={props.label}>
      <circle cx={size / 2} cy={size / 2} r={r} fill="none" stroke="var(--track)" stroke-width="5" />
      <circle cx={size / 2} cy={size / 2} r={r} fill="none" stroke={props.color} stroke-width="5" stroke-linecap="round"
        stroke-dasharray={`${c * Math.max(0, Math.min(1, props.fraction))} ${c}`} transform={`rotate(-90 ${size / 2} ${size / 2})`} />
    </svg>
  );
}

export function Toast(props: { text: string; undo?: () => void; onDone: () => void }) {
  useEffect(() => { const id = setTimeout(props.onDone, 6000); return () => clearTimeout(id); }, [props.text]);
  return (
    <div class="toast" role="status">
      <span class="grow">{props.text}</span>
      {props.undo && <button onClick={() => { props.undo!(); props.onDone(); }}>Undo</button>}
    </div>
  );
}

export function download(name: string, text: string, type: string) {
  const url = URL.createObjectURL(new Blob([text], { type }));
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
