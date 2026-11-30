// A note's body is markdown (same as the Mac): the first line is the title, "- [ ] " / "- [x] "
// are checklist items, "# " / "## " headings, "- " bullets, "![sketch](sketch:ID)" a drawing.
// The phone edits it line by line, so each line is one block.

export type Block = "title" | "h1" | "h2" | "body" | "check" | "checked" | "bullet" | "sketch";
export type NoteLine = { key: string; block: Block; text: string; sketch?: string };

let n = 0;
export const lineKey = () => "l" + Date.now().toString(36) + (n++).toString(36);

export const isList = (b: Block) => b === "check" || b === "checked" || b === "bullet";

export function parseNote(body: string, titled = true): NoteLine[] {
  const raw = body ? body.split("\n") : [""];
  return raw.map((line, i): NoteLine => {
    const key = lineKey();
    if (i === 0 && titled) return { key, block: "title", text: line.startsWith("# ") ? line.slice(2) : line };
    const m = /^!\[sketch\]\(sketch:([A-Za-z0-9_-]+)\)\s*$/.exec(line);
    if (m) return { key, block: "sketch", text: "", sketch: m[1] };
    if (line.startsWith("- [ ] ")) return { key, block: "check", text: line.slice(6) };
    if (line.startsWith("[ ] ")) return { key, block: "check", text: line.slice(4) };
    if (line.startsWith("[] ")) return { key, block: "check", text: line.slice(3) };
    if (/^- \[x\] /i.test(line)) return { key, block: "checked", text: line.slice(6) };
    if (line.startsWith("## ")) return { key, block: "h2", text: line.slice(3) };
    if (line.startsWith("# ")) return { key, block: "h1", text: line.slice(2) };
    if (line.startsWith("- ") || line.startsWith("* ")) return { key, block: "bullet", text: line.slice(2) };
    return { key, block: "body", text: line };
  });
}

export function serializeNote(lines: NoteLine[], titled = true): string {
  const out = lines.map((l, i) => {
    if (i === 0 && titled) return l.text;
    switch (l.block) {
      case "sketch": return `![sketch](sketch:${l.sketch})`;
      case "check": return "- [ ] " + l.text;
      case "checked": return "- [x] " + l.text;
      case "h1": return "# " + l.text;
      case "h2": return "## " + l.text;
      case "bullet": return "- " + l.text;
      default: return l.text;
    }
  });
  const body = out.join("\n");
  return body.trim() === "" ? "" : body;
}

/** Typing "[] ", "- ", "# " or "## " at the start of a plain line turns it into that. */
export function shortcut(text: string): { block: Block; text: string } | null {
  const rules: [string, Block][] = [["- [ ] ", "check"], ["[ ] ", "check"], ["[] ", "check"], ["- [x] ", "checked"],
    ["## ", "h2"], ["# ", "h1"], ["- ", "bullet"], ["* ", "bullet"]];
  for (const [p, b] of rules) if (text.startsWith(p)) return { block: b, text: text.slice(p.length) };
  return null;
}

export function pageTitle(body: string): string {
  for (const raw of body.split("\n")) {
    let s = raw.trim();
    for (const p of ["- [ ] ", "- [x] ", "## ", "# ", "- "]) if (s.startsWith(p)) { s = s.slice(p.length); break; }
    if (s.startsWith("![sketch]")) continue;
    if (s) return s.slice(0, 200);
  }
  return "";
}

export function snippet(body: string): string {
  const lines = body.split("\n").map((l) => l.trim()).filter(Boolean);
  if (lines.length < 2) return "No additional text";
  let s = lines[1];
  for (const p of ["- [ ] ", "- [x] ", "## ", "# ", "- "]) if (s.startsWith(p)) { s = s.slice(p.length); break; }
  return s.startsWith("![sketch]") ? "Sketch" : s;
}

export function shortDate(ms: number): string {
  const d = new Date(ms), now = new Date();
  const sameDay = d.toDateString() === now.toDateString();
  if (sameDay) return d.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  const y = new Date(now); y.setDate(now.getDate() - 1);
  if (d.toDateString() === y.toDateString()) return "Yesterday";
  const days = (now.getTime() - d.getTime()) / 86400000;
  if (days < 7) return d.toLocaleDateString([], { weekday: "long" });
  return d.toLocaleDateString([], { month: "numeric", day: "numeric", year: "2-digit" });
}

// MARK: days (one page per day, with a fixed id so two devices share it)

export const dayKey = (d: Date) =>
  `${d.getFullYear()}${String(d.getMonth() + 1).padStart(2, "0")}${String(d.getDate()).padStart(2, "0")}`;
export const dayID = (d: Date) => "day" + dayKey(d);
export const dayKeyFromID = (id: string) => (/^day\d{8}$/.test(id) ? id.slice(3) : null);
export function dayTitle(k: string) {
  const d = new Date(+k.slice(0, 4), +k.slice(4, 6) - 1, +k.slice(6, 8));
  return d.toLocaleDateString([], { weekday: "long", month: "long", day: "numeric" });
}
