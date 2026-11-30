// Local copy of the list: every row (tombstones too), which rows still need pushing, and the
// server cursor. Persisted as JSON in SQLite-backed key/value storage.
import Storage from "expo-sqlite/kv-store";
import { Todo, isSection, newID, now, wins, isBlank, isNotesKind, isTaskKind } from "./model";
import { dayKey, dayKeyFromID, dayTitle, pageTitle } from "./notedoc";
import { randomBytes } from "./random";

type Saved = { rows: Record<string, Todo>; dirty: string[]; cursor: number };

export type Line = { todo: Todo; depth: number; hasKids: boolean };

/** What a sync connection feeds: one vault's list, or the list of vaults. */
export interface SyncTarget {
  vaultID: string;
  cursor: number;
  onLocalChange: (() => void) | null;
  pending(limit?: number): Todo[];
  applyRemote(todos: Todo[], cursor: number | null): void;
}

class Store implements SyncTarget {
  vaultID = "";
  rows: Record<string, Todo> = {};
  dirty = new Set<string>();
  cursor = 0;
  origin = "";
  collapsed = new Set<string>();
  private listeners = new Set<() => void>();
  private saveTimer: ReturnType<typeof setTimeout> | null = null;
  version = 0;
  onLocalChange: (() => void) | null = null;

  private get storageKey() { return "list:" + this.user + (this.vaultID ? ":" + this.vaultID : ""); }

  async load(user: string, vault = "") {
    // Write out the vault we're leaving before switching keys.
    if (this.saveTimer) { clearTimeout(this.saveTimer); this.saveTimer = null; this.save(); }
    this.vaultID = vault;
    this.origin = (await Storage.getItem("origin")) ?? "ios-" + newID(randomBytes).slice(-8);
    await Storage.setItem("origin", this.origin);
    this.user = user;
    const raw = await Storage.getItem(this.storageKey);
    const s: Saved = raw ? JSON.parse(raw) : { rows: {}, dirty: [], cursor: 0 };
    this.rows = s.rows; this.dirty = new Set(s.dirty); this.cursor = s.cursor;
    this.collapsed = new Set(JSON.parse((await Storage.getItem("collapsed")) ?? "[]"));
    this.user = user;
    this.changed(false);
  }
  private user = "";

  subscribe(f: () => void) { this.listeners.add(f); return () => { this.listeners.delete(f); }; }

  private changed(local: boolean) {
    this.version++;
    this.listeners.forEach((f) => f());
    if (local) this.onLocalChange?.();
    if (this.saveTimer) clearTimeout(this.saveTimer);
    this.saveTimer = setTimeout(() => this.save(), 300);
  }

  private save() {
    if (!this.user) return;
    const s: Saved = { rows: this.rows, dirty: [...this.dirty], cursor: this.cursor };
    Storage.setItem(this.storageKey, JSON.stringify(s));
    Storage.setItem("collapsed", JSON.stringify([...this.collapsed]));
  }

  async clear() {
    if (this.user) await Storage.removeItem(this.storageKey);
    this.rows = {}; this.dirty.clear(); this.cursor = 0; this.user = "";
    this.changed(false);
  }

  // MARK: sync

  /** Rows from the server (opened). Newer ones replace ours; an echo of our push clears dirty. */
  applyRemote(todos: Todo[], cursor: number | null) {
    for (const r of todos) {
      const mine = this.rows[r.id];
      if (!mine || wins(r, mine)) this.rows[r.id] = r;
      if (this.dirty.has(r.id) && (!mine || !wins(mine, r))) this.dirty.delete(r.id);
    }
    if (cursor != null) this.cursor = Math.max(this.cursor, cursor);
    this.changed(false);
  }

  pending(limit = 500): Todo[] {
    return [...this.dirty].slice(0, limit).map((id) => this.rows[id]).filter(Boolean);
  }

  // MARK: reading

  /** Children in the task list (notes, folders and the sketches inside notes live elsewhere). */
  kids(parent: string) {
    return Object.values(this.rows)
      .filter((t) => !t.deleted && t.parent === parent && !isNotesKind(t.kind) && this.rows[t.parent]?.kind !== "page")
      .sort((a, b) => a.sort - b.sort || a.id.localeCompare(b.id));
  }

  /** The visible outline: depth-first, folded sections hide their children. */
  lines(hideDone: boolean): Line[] {
    const out: Line[] = [];
    const walk = (parent: string, depth: number) => {
      for (const t of this.kids(parent)) {
        const kids = this.kids(t.id);
        if (hideDone && t.done && !isSection(t)) continue;
        out.push({ todo: t, depth, hasKids: kids.length > 0 });
        if (!this.collapsed.has(t.id)) walk(t.id, depth + 1);
      }
    };
    walk("", 0);
    return out;
  }

  sections() { return this.kids("").filter(isSection); }

  progress(id: string) {
    let done = 0, total = 0;
    const walk = (p: string) => this.kids(p).forEach((t) => {
      if (!isSection(t) && !isBlank(t)) { total++; if (t.done) done++; }
      walk(t.id);
    });
    walk(id);
    return { done, total };
  }

  openCount() {
    return Object.values(this.rows).filter((t) => !t.deleted && !t.done && isTaskKind(t.kind) && !isNotesKind(this.rows[t.parent]?.kind ?? "todo") && !isSection(t) && !isBlank(t)).length;
  }

  // MARK: edits

  private commit(t: Todo) {
    t.updatedAt = now(); t.origin = this.origin;
    this.rows[t.id] = t;
    this.dirty.add(t.id);
    this.changed(true);
  }

  /** New todo: at the top of the list, or at the end of a section. */
  add(title: string, section: string | null): Todo | null {
    const text = title.trim();
    if (!text) return null;
    const sibs = this.kids(section ?? "");
    const sort = section ? (sibs.length ? sibs[sibs.length - 1].sort + 1 : 0)
      : (sibs.length ? sibs[0].sort - 1 : 0);
    const t: Todo = {
      id: newID(randomBytes), kind: "todo", parent: section ?? "", title: text, notes: "", done: false,
      sort, createdAt: Date.now(), updatedAt: 0, deleted: false, origin: this.origin,
      doneAt: 0, remindAt: 0, repeatRule: "",
    };
    if (section) this.collapsed.delete(section);
    this.commit(t);
    return t;
  }

  update(id: string, patch: Partial<Todo>) {
    const t = this.rows[id];
    if (!t) return;
    this.commit({ ...t, ...patch });
  }

  toggle(id: string) {
    const t = this.rows[id];
    if (!t || isSection(t) || t.kind === "note" || t.kind === "sketch") return;
    this.update(id, { done: !t.done, doneAt: t.done ? 0 : Date.now() });
  }

  /** Deletes the todo and everything under it. */
  remove(id: string) {
    const all = [id];
    for (let i = 0; i < all.length; i++) all.push(...this.kids(all[i]).map((k) => k.id));
    for (const x of all) { const t = this.rows[x]; if (t) this.commit({ ...t, deleted: true }); }
  }

  // MARK: notes

  pages(folder?: string) {
    return Object.values(this.rows)
      .filter((t) => !t.deleted && t.kind === "page" && (folder === undefined || t.parent === folder))
      .sort((a, b) => b.updatedAt - a.updatedAt);
  }

  folders() {
    return Object.values(this.rows).filter((t) => !t.deleted && t.kind === "folder")
      .sort((a, b) => a.sort - b.sort || a.title.localeCompare(b.title));
  }

  newPage(folder: string): Todo {
    const t: Todo = {
      id: newID(randomBytes), kind: "page", parent: folder, title: "", notes: "", done: false,
      sort: 0, createdAt: Date.now(), updatedAt: 0, deleted: false, origin: this.origin,
      doneAt: 0, remindAt: 0, repeatRule: "",
    };
    this.commit(t);
    return t;
  }

  savePage(id: string, body: string) {
    const t = this.rows[id];
    const day = dayKeyFromID(id);
    // A day's page exists once something is written on it.
    if ((!t || t.deleted) && day) {
      if (!body) return;
      this.commit({
        id, kind: "page", parent: "", title: dayTitle(day), notes: body, done: false, sort: 0,
        createdAt: Date.now(), updatedAt: 0, deleted: false, origin: this.origin, doneAt: 0, remindAt: 0, repeatRule: "day:" + day,
      });
      return;
    }
    if (!t || t.deleted || t.notes === body) return;
    this.commit({ ...t, notes: body, title: day ? dayTitle(day) : pageTitle(body) });
  }

  /** Unchecked items on earlier days' pages (last 30 days). */
  openFromEarlier(before: string): { page: string; line: string }[] {
    const c = new Date(); c.setDate(c.getDate() - 30);
    const cutoff = dayKey(c);
    const out: { page: string; line: string }[] = [];
    for (const p of this.pages().filter((p) => { const k = dayKeyFromID(p.id); return !!k && k < before && k >= cutoff; })
      .sort((a, b) => b.id.localeCompare(a.id))) {
      for (const l of p.notes.split("\n")) if (l.startsWith("- [ ] ") && l.length > 6) out.push({ page: p.id, line: l });
    }
    return out;
  }

  /** Moves those items onto a day's page (they leave the old pages, so they come over once). */
  bringOver(toDay: string) {
    const day = dayKeyFromID(toDay);
    if (!day) return;
    const items = this.openFromEarlier(day);
    if (!items.length) return;
    for (const pid of new Set(items.map((i) => i.page))) {
      const p = this.rows[pid];
      if (p) this.commit({ ...p, notes: p.notes.split("\n").filter((l) => !(l.startsWith("- [ ] ") && l.length > 6)).join("\n") });
    }
    const cur = this.rows[toDay] && !this.rows[toDay].deleted ? this.rows[toDay].notes : "";
    const moved = items.map((i) => i.line).join("\n");
    this.savePage(toDay, cur ? cur + "\n" + moved : moved);
  }

  movePage(id: string, folder: string) {
    const t = this.rows[id];
    if (t && t.parent !== folder) this.commit({ ...t, parent: folder });
  }

  /** Deletes a note and the sketches inside it. */
  deletePage(id: string) {
    for (const c of Object.values(this.rows)) if (c.parent === id && !c.deleted) this.commit({ ...c, deleted: true });
    const t = this.rows[id];
    if (t && !t.deleted) this.commit({ ...t, deleted: true });
  }

  toggleFold(id: string) {
    if (this.collapsed.has(id)) this.collapsed.delete(id); else this.collapsed.add(id);
    this.changed(false);
  }
}

export const store = new Store();
