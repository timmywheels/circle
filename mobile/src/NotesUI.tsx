// Notes on the phone: a list of notes with big rows, and a page edited line by line, with
// checkboxes you can hit with a thumb. Same markdown body as the Mac.
import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import {
  ActionSheetIOS, Alert, FlatList, InputAccessoryView, Keyboard, KeyboardAvoidingView, Modal, Pressable, ScrollView,
  StyleSheet, Text, TextInput, View,
} from "react-native";
import { SafeAreaProvider, SafeAreaView } from "react-native-safe-area-context";
import * as Haptics from "expo-haptics";
import { store } from "./store";
import { Block, NoteLine, dayID, dayKey, isList, lineKey, parseNote, serializeNote, shortDate, shortcut, snippet } from "./notedoc";

export type NotesPalette = {
  dark: boolean; bg: string; text: string; body: string; dim: string; faint: string; line: string; fill: string; accent: string;
};

function useStore() {
  return useSyncExternalStore((f) => store.subscribe(f), () => store.version);
}

// MARK: list

export function NotesList({ p, onOpen }: { p: NotesPalette; onOpen: (id: string) => void }) {
  useStore();
  const [q, setQ] = useState("");
  const [folder, setFolder] = useState<string | undefined>(undefined);
  const folders = store.folders();
  const query = q.trim().toLowerCase();
  const pages = store.pages(folder).filter((t) => !query || t.title.toLowerCase().includes(query) || t.notes.toLowerCase().includes(query));

  const newNote = () => {
    Haptics.selectionAsync();
    const t = store.newPage(folder ?? "");
    onOpen(t.id);
  };

  const more = (id: string) => {
    const opts = ["Move to…", "Delete note", "Cancel"];
    ActionSheetIOS.showActionSheetWithOptions({ options: opts, destructiveButtonIndex: 1, cancelButtonIndex: 2 }, (i) => {
      if (i === 1) store.deletePage(id);
      if (i === 0) {
        const names = ["No folder", ...folders.map((f) => f.title), "Cancel"];
        ActionSheetIOS.showActionSheetWithOptions({ options: names, cancelButtonIndex: names.length - 1, title: "Move to" }, (j) => {
          if (j === 0) store.movePage(id, "");
          else if (j < names.length - 1) store.movePage(id, folders[j - 1].id);
        });
      }
    });
  };

  return (
    <View style={{ flex: 1 }}>
      <TextInput value={q} onChangeText={setQ} placeholder="Search" placeholderTextColor={p.faint} clearButtonMode="while-editing"
        style={[ns.search, { color: p.text, backgroundColor: p.fill }]} />
      {folders.length > 0 && (
        <ScrollView horizontal showsHorizontalScrollIndicator={false} style={{ flexGrow: 0 }}
                    contentContainerStyle={{ gap: 8, paddingHorizontal: 16, paddingBottom: 10 }}>
          <Pill p={p} label="All" on={folder === undefined} onPress={() => setFolder(undefined)} />
          {folders.map((f) => <Pill key={f.id} p={p} label={f.title} on={folder === f.id} onPress={() => setFolder(f.id)} />)}
        </ScrollView>
      )}
      <FlatList
        data={pages}
        keyExtractor={(t) => t.id}
        keyboardDismissMode="on-drag"
        renderItem={({ item }) => (
          <Pressable onPress={() => onOpen(item.id)} onLongPress={() => more(item.id)}
                     style={({ pressed }) => [ns.row, { borderBottomColor: p.line, backgroundColor: pressed ? p.fill : "transparent" }]}>
            <Text style={[ns.rowTitle, { color: p.text }]} numberOfLines={1}>{item.title || "New Note"}</Text>
            <Text style={[ns.rowSub, { color: p.dim }]} numberOfLines={1}>
              <Text style={{ color: p.body }}>{shortDate(item.updatedAt)}  </Text>{snippet(item.notes)}
            </Text>
          </Pressable>
        )}
        ListEmptyComponent={
          <View style={{ alignItems: "center", marginTop: 90, gap: 10 }}>
            <Text style={{ color: p.dim, fontSize: 16 }}>{query ? "No matches" : "No notes yet"}</Text>
          </View>
        }
        contentContainerStyle={{ paddingBottom: 110 }}
      />
      <Pressable onPress={newNote} style={[ns.fab, { backgroundColor: p.accent }]} hitSlop={8}>
        <Text style={ns.fabText}>+</Text>
      </Pressable>
    </View>
  );
}

function Pill({ p, label, on, onPress }: { p: NotesPalette; label: string; on: boolean; onPress: () => void }) {
  return (
    <Pressable onPress={onPress} style={[ns.pill, { backgroundColor: on ? p.text : p.fill }]}>
      <Text style={{ color: on ? p.bg : p.body, fontSize: 15 }}>{label}</Text>
    </Pressable>
  );
}

// MARK: page

export function NoteScreen({ p, id, onClose }: { p: NotesPalette; id: string | null; onClose: () => void }) {
  return (
    <Modal visible={id !== null} animationType="slide" presentationStyle="fullScreen" onRequestClose={onClose}>
      {/* A modal needs its own provider for the safe-area insets. */}
      <SafeAreaProvider>{id && <NotePage p={p} id={id} onClose={onClose} />}</SafeAreaProvider>
    </Modal>
  );
}

const BAR = "notebar";

/** One page, edited line by line. In a modal (a note) it has a back button; inline (Today) it has the
 *  date header instead and no title line. */
function NotePage({ p, id, onClose, titled = true, header }:
  { p: NotesPalette; id: string; onClose?: () => void; titled?: boolean; header?: React.ReactNode }) {
  useStore();
  const row = store.rows[id];
  const remote = row && !row.deleted ? row.notes : "";
  const [lines, setLines] = useState<NoteLine[]>(() => parseNote(remote, titled));
  const lastSaved = useRef(remote);
  const lastEdit = useRef(0);
  const [current, setCurrent] = useState<string | null>(null);
  const [focusKey, setFocusKey] = useState<string | null>(null);
  const [kb, setKb] = useState(false);
  const refs = useRef<Record<string, { focus: () => void } | null>>({});
  const linesRef = useRef(lines);
  linesRef.current = lines;
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);

  const save = () => {
    const body = serializeNote(linesRef.current, titled);
    if (body === lastSaved.current) return;
    lastSaved.current = body;
    store.savePage(id, body);
  };

  useEffect(() => {
    if (timer.current) clearTimeout(timer.current);
    timer.current = setTimeout(save, 400);
  }, [lines]);

  // Edited on another device (synced in) while open: take it, unless you're typing.
  useEffect(() => {
    if (remote !== lastSaved.current && Date.now() - lastEdit.current > 2000) {
      lastSaved.current = remote;
      setLines(parseNote(remote, titled));
    }
  }, [remote]);

  // Leaving (or switching days): write what's pending.
  useEffect(() => () => {
    if (timer.current) clearTimeout(timer.current);
    if (serializeNote(linesRef.current, titled) !== lastSaved.current) save();
  }, []);

  useEffect(() => {
    // A brand-new note starts with the keyboard up on the title.
    if (titled && !store.rows[id]?.notes) setFocusKey(lines[0].key);
    const a = Keyboard.addListener("keyboardWillShow", () => setKb(true));
    const b = Keyboard.addListener("keyboardWillHide", () => setKb(false));
    return () => { a.remove(); b.remove(); };
  }, []);

  useEffect(() => {
    if (!focusKey) return;
    const k = focusKey;
    setFocusKey(null);
    setTimeout(() => refs.current[k]?.focus(), 30);
  }, [focusKey, lines]);

  const close = () => {
    if (timer.current) clearTimeout(timer.current);
    save();
    // A note left empty goes away.
    if (!serializeNote(linesRef.current, titled)) store.deletePage(id);
    onClose?.();
  };

  const set = (i: number, patch: Partial<NoteLine>) => {
    lastEdit.current = Date.now();
    setLines((ls) => ls.map((l, j) => (j === i ? { ...l, ...patch } : l)));
  };

  const change = (i: number, text: string) => {
    const cur = lines[i];
    lastEdit.current = Date.now();
    if (text.includes("\n")) {
      const [head, ...rest] = text.split("\n");
      // Return on an empty checklist or bullet line ends the list.
      if (isList(cur.block) && head.trim() === "" && rest.join("") === "") { set(i, { block: "body", text: "" }); return; }
      const nb: Block = cur.block === "checked" ? "check" : isList(cur.block) ? cur.block : "body";
      const added = rest.map((t): NoteLine => ({ key: lineKey(), block: nb, text: t }));
      setLines([...lines.slice(0, i), { ...cur, text: head }, ...added, ...lines.slice(i + 1)]);
      setFocusKey(added[added.length - 1].key);
      return;
    }
    if ((i > 0 || !titled) && cur.block === "body") {
      const s = shortcut(text);
      if (s) { set(i, { block: s.block, text: s.text }); return; }
    }
    set(i, { text });
  };

  const backspace = (i: number) => {
    const cur = lines[i];
    if ((i === 0 && titled) || cur.text !== "") return;
    // An empty list line becomes plain first; an empty plain line goes away.
    if (cur.block !== "body") { set(i, { block: "body" }); return; }
    if (i === 0) return;
    const prev = lines[i - 1];
    setLines(lines.filter((_, j) => j !== i));
    if (prev.block !== "sketch") setFocusKey(prev.key);
  };

  const toggleCheck = (i: number) => {
    Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
    set(i, { block: lines[i].block === "check" ? "checked" : "check" });
  };

  const applyBlock = (b: Block) => {
    const i = lines.findIndex((l) => l.key === current);
    if (i < 0 || (i === 0 && titled)) return;
    const cur = lines[i];
    const on = cur.block === b || (b === "check" && cur.block === "checked");
    set(i, { block: on ? "body" : b });
  };

  const addLine = () => {
    // Tap below the text: keep writing at the end.
    const last = lines[lines.length - 1];
    if (last && last.text === "" && last.block !== "sketch" && lines.length > 1) { setFocusKey(last.key); return; }
    const l: NoteLine = { key: lineKey(), block: "body", text: "" };
    setLines([...lines, l]);
    setFocusKey(l.key);
  };

  const updated = store.rows[id]?.updatedAt ?? Date.now();

  const Shell = onClose ? SafeAreaView : View;
  return (
    <Shell style={{ flex: 1, backgroundColor: p.bg }} edges={["top", "bottom"]}>
      {onClose && <View style={ns.pageHeader}>
        <Pressable onPress={close} hitSlop={14} style={ns.headerBtn}>
          <Text style={{ color: p.accent, fontSize: 17 }}>‹ Notes</Text>
        </Pressable>
        {kb && (
          <Pressable onPress={() => Keyboard.dismiss()} hitSlop={14} style={ns.headerBtn}>
            <Text style={{ color: p.accent, fontSize: 17, fontWeight: "600" }}>Done</Text>
          </Pressable>
        )}
      </View>}
      <KeyboardAvoidingView style={{ flex: 1 }} behavior="padding">
        <ScrollView keyboardShouldPersistTaps="handled" keyboardDismissMode="interactive" contentContainerStyle={{ paddingBottom: 200 }}>
          {header ?? <Text style={[ns.date, { color: p.dim }]}>{new Date(updated).toLocaleString([], { dateStyle: "long", timeStyle: "short" })}</Text>}
          {lines.map((l, i) => (
            <View key={l.key} style={ns.line}>
              {(l.block === "check" || l.block === "checked") && (
                <Pressable onPress={() => toggleCheck(i)} hitSlop={10} style={ns.checkHit}>
                  <View style={[ns.check, l.block === "checked"
                    ? { backgroundColor: p.accent, borderColor: p.accent }
                    : { borderColor: p.dim }]}>
                    {l.block === "checked" && <Text style={ns.tick}>✓</Text>}
                  </View>
                </Pressable>
              )}
              {l.block === "bullet" && <View style={ns.bulletHit}><View style={[ns.bullet, { backgroundColor: p.body }]} /></View>}
              {l.block === "sketch" ? (
                <View style={[ns.sketch, { backgroundColor: p.fill, borderColor: p.line }]}>
                  <Text style={{ color: p.dim, fontSize: 15 }}>◇ Sketch · open it on the Mac</Text>
                </View>
              ) : (
                <TextInput
                  ref={((r: { focus: () => void } | null) => { refs.current[l.key] = r; }) as never}
                  value={l.text}
                  multiline
                  scrollEnabled={false}
                  onChangeText={(t) => change(i, t)}
                  onKeyPress={({ nativeEvent }) => { if (nativeEvent.key === "Backspace") backspace(i); }}
                  onFocus={() => setCurrent(l.key)}
                  inputAccessoryViewID={BAR}
                  placeholder={i === 0 ? (titled ? "Title" : "Write anything…") : undefined}
                  placeholderTextColor={p.faint}
                  style={[ns.input, fontFor(l.block), { color: l.block === "checked" ? p.dim : p.text }]}
                />
              )}
            </View>
          ))}
          <Pressable onPress={addLine} style={{ height: 160 }} />
        </ScrollView>
      </KeyboardAvoidingView>
      <InputAccessoryView nativeID={BAR} backgroundColor={p.dark ? "#2a2a2a" : "#f2f2f4"}>
        <View style={ns.bar}>
          <BarButton p={p} label="☐" hint="Checklist" onPress={() => applyBlock("check")} />
          <BarButton p={p} label="H" hint="Heading" onPress={() => applyBlock("h1")} />
          <BarButton p={p} label="•" hint="List" onPress={() => applyBlock("bullet")} />
          <View style={{ flex: 1 }} />
          <BarButton p={p} label="⌄" hint="Hide keyboard" onPress={() => Keyboard.dismiss()} />
        </View>
      </InputAccessoryView>
    </Shell>
  );
}

// MARK: today

/** Home: today's page. ‹ › step through earlier days; unchecked items from earlier days come over in one tap. */
export function TodayPage({ p }: { p: NotesPalette }) {
  useStore();
  const [day, setDay] = useState(() => { const d = new Date(); d.setHours(0, 0, 0, 0); return d; });
  const [rev, setRev] = useState(0);
  const isToday = dayKey(day) === dayKey(new Date());
  const id = dayID(day);
  const open = isToday ? store.openFromEarlier(dayKey(day)) : [];
  const shift = (n: number) => {
    const d = new Date(day); d.setDate(d.getDate() + n);
    if (d.getTime() <= Date.now()) { Haptics.selectionAsync(); setDay(d); }
  };
  const header = (
    <View style={{ paddingHorizontal: 20, paddingTop: 8, paddingBottom: 10 }}>
      <View style={{ flexDirection: "row", alignItems: "flex-end" }}>
        <View style={{ flex: 1 }}>
          <Text style={[ns.todayTitle, { color: p.text }]}>{isToday ? "Today" : day.toLocaleDateString([], { weekday: "long" })}</Text>
          <Text style={{ color: p.dim, fontSize: 14, marginTop: 2 }}>
            {day.toLocaleDateString([], { weekday: "long", month: "long", day: "numeric", year: "numeric" })}
          </Text>
        </View>
        <Pressable onPress={() => shift(-1)} hitSlop={8} style={ns.dayBtn}><Text style={{ color: p.dim, fontSize: 26 }}>‹</Text></Pressable>
        <Pressable onPress={() => shift(1)} disabled={isToday} hitSlop={8} style={ns.dayBtn}>
          <Text style={{ color: isToday ? p.faint : p.dim, fontSize: 26 }}>›</Text>
        </Pressable>
      </View>
      {open.length > 0 && (
        <Pressable onPress={() => { Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light); store.bringOver(id); setRev((r) => r + 1); }}
                   style={[ns.carry, { backgroundColor: p.accent + "22" }]}>
          <Text style={{ color: p.text, fontSize: 16, flex: 1 }}>{open.length} open from earlier days</Text>
          <Text style={{ color: p.accent, fontSize: 16, fontWeight: "600" }}>Bring here</Text>
        </Pressable>
      )}
    </View>
  );
  return <NotePage key={id + ":" + rev} p={p} id={id} titled={false} header={header} />;
}

function BarButton({ p, label, hint, onPress }: { p: NotesPalette; label: string; hint: string; onPress: () => void }) {
  return (
    <Pressable onPress={onPress} accessibilityLabel={hint} style={({ pressed }) => [ns.barBtn, { backgroundColor: pressed ? p.fill : "transparent" }]}>
      <Text style={{ color: p.text, fontSize: 21, fontWeight: "600" }}>{label}</Text>
    </Pressable>
  );
}

function fontFor(b: Block) {
  switch (b) {
    case "title": return { fontSize: 30, fontWeight: "600" as const, lineHeight: 36, fontFamily: "ui-serif" };
    case "h1": return { fontSize: 23, fontWeight: "600" as const, lineHeight: 29, marginTop: 6, fontFamily: "ui-serif" };
    case "h2": return { fontSize: 19, fontWeight: "600" as const, lineHeight: 25, marginTop: 4 };
    default: return { fontSize: 17, lineHeight: 24 };
  }
}

const ns = StyleSheet.create({
  search: { marginHorizontal: 16, marginTop: 10, marginBottom: 10, borderRadius: 12, paddingHorizontal: 14, paddingVertical: 11, fontSize: 17 },
  pill: { borderRadius: 18, paddingHorizontal: 16, paddingVertical: 8 },
  row: { paddingHorizontal: 20, paddingVertical: 13, minHeight: 66, justifyContent: "center", borderBottomWidth: StyleSheet.hairlineWidth },
  rowTitle: { fontSize: 18, fontWeight: "600", marginBottom: 3, fontFamily: "ui-serif" },
  rowSub: { fontSize: 15 },
  todayTitle: { fontSize: 34, fontWeight: "600", fontFamily: "ui-serif" },
  dayBtn: { width: 44, height: 44, alignItems: "center", justifyContent: "center" },
  carry: { flexDirection: "row", alignItems: "center", marginTop: 14, borderRadius: 12, paddingHorizontal: 16, minHeight: 50 },
  fab: { position: "absolute", right: 22, bottom: 26, width: 62, height: 62, borderRadius: 31, alignItems: "center", justifyContent: "center",
         shadowColor: "#000", shadowOpacity: 0.18, shadowRadius: 8, shadowOffset: { width: 0, height: 3 } },
  fabText: { color: "white", fontSize: 34, fontWeight: "300", marginTop: -3 },
  pageHeader: { flexDirection: "row", justifyContent: "space-between", alignItems: "center", paddingHorizontal: 8, height: 48 },
  headerBtn: { paddingHorizontal: 10, paddingVertical: 10 },
  date: { textAlign: "center", fontSize: 13, marginBottom: 6 },
  line: { flexDirection: "row", alignItems: "flex-start", paddingHorizontal: 20 },
  input: { flex: 1, paddingTop: 7, paddingBottom: 7 },
  checkHit: { width: 40, height: 40, justifyContent: "center", marginLeft: -4 },
  check: { width: 25, height: 25, borderRadius: 13, borderWidth: 1.6, alignItems: "center", justifyContent: "center" },
  tick: { color: "white", fontSize: 15, fontWeight: "800", marginTop: -1 },
  bulletHit: { width: 26, height: 38, justifyContent: "center" },
  bullet: { width: 6, height: 6, borderRadius: 3, marginLeft: 6 },
  sketch: { flex: 1, height: 96, borderRadius: 12, borderWidth: StyleSheet.hairlineWidth, alignItems: "center", justifyContent: "center", marginVertical: 8 },
  bar: { flexDirection: "row", alignItems: "center", paddingHorizontal: 8, height: 50 },
  barBtn: { width: 52, height: 44, borderRadius: 10, alignItems: "center", justifyContent: "center" },
});
