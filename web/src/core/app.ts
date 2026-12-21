import { Categories } from './categories';
import { Editor } from './editor';
import { Goals } from './goals';
import type { Store } from './store';
import { Summary } from './summary';
import { Timer } from './timer';
import { Users } from './users';

export const systemNow = () => Math.floor(Date.now() / 1000);

/** Everything the screens use, sharing one store and one clock. */
export class DayLog {
  users: Users; categories: Categories; timer: Timer; editor: Editor; summary: Summary; goals: Goals;
  constructor(public store: Store, public now: () => number = systemNow) {
    this.users = new Users(store, now);
    this.categories = new Categories(store, now);
    this.timer = new Timer(store, now);
    this.editor = new Editor(store, now);
    this.summary = new Summary(store, now);
    this.goals = new Goals(store, now);
  }
}

/** Remembers the last active profile on this device. */
export class CurrentUser {
  static KEY = 'daylog.currentUser';
  constructor(private storage: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>, private app: DayLog) {}
  resolve() {
    const id = this.storage.getItem(CurrentUser.KEY);
    const user = this.app.users.find(id);
    if (id && !user) this.storage.removeItem(CurrentUser.KEY);
    return user;
  }
  select(id: string) { this.storage.setItem(CurrentUser.KEY, id); }
  clear() { this.storage.removeItem(CurrentUser.KEY); }
}
