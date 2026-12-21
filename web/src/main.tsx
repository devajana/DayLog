import { render } from 'preact';
import { DayLog, systemNow } from './core/app';
import { IdbPersistence, requestPersistentStorage } from './core/idb';
import { Store } from './core/store';
import { App } from './ui/App';
import './ui/styles.css';

async function boot() {
  const root = document.getElementById('app')!;
  try {
    let store: Store | null = null;
    const persistence = new IdbPersistence(undefined, () => { void store?.reload(); });
    store = await Store.open(persistence);
    // ?testclock lets the browser tests move the clock forward (window.daylogTest.advance(seconds)).
    const offset = { seconds: 0 };
    const app = new DayLog(store, () => systemNow() + offset.seconds);
    if (new URLSearchParams(location.search).has('testclock')) {
      (window as unknown as { daylogTest: unknown }).daylogTest = { advance: (s: number) => { offset.seconds += s; }, app };
    }
    render(<App app={app} />, root);
    void requestPersistentStorage();
    if ('serviceWorker' in navigator && location.protocol === 'https:') navigator.serviceWorker.register('./sw.js').catch(() => {});
  } catch (e) {
    console.error(e);
    root.innerHTML = '<div class="page"><h1>DayLog</h1><p>This browser blocked storage, so DayLog can’t run here. In Safari, turn off Private Browsing and reload.</p></div>';
  }
}
void boot();
