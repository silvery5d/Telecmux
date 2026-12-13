#!/usr/bin/python3
"""A stand-in for the Orca CLI with invented bots, for screenshots and UI work.

Point a debug build in the simulator at it, so no real bot or conversation
shows up and nothing is sent to one:

  SIMCTL_CHILD_TELEORCA_CLI=$PWD/scripts/fake-orca.py \\
    xcrun simctl launch booted com.telecmux.teleorca

Messages sent to it are kept in $TMPDIR/fake-orca.json; delete it to reset.
"""
import base64, json, math, os, struct, sys, tempfile, time, zlib

NOW = time.time()
SENT = os.path.join(tempfile.gettempdir(), "fake-orca.json")


def msg(role, text): return {"kind": "message", "role": role, "text": text}
def tool(name, state="completed"): return {"kind": "tool", "name": name, "state": state}


PLAN = """The spring plan is ready. Three beds, planted in two rounds:

| Bed | First round | Second round |
|---|---|---|
| North | Peas, spinach | Tomatoes |
| Middle | Carrots | Carrots |
| South | Lettuce | Beans |

**Before Saturday** you need:
- 4 bags of compost
- Bean poles, about `1.8 m`
- A new hose connector

Peas go in first; they can take a late frost."""

# name, specialty, minutes since last activity, state, chats[(id, title, history)]
BOTS = [
    ("Garden Planner", "Plans the vegetable garden.", 2, "done", [
        ("garden-home", "Home", [
            msg("user", "Can you plan the three vegetable beds for spring?"),
            tool("Read"), tool("WebSearch"), tool("Write"),
            msg("assistant", PLAN),
            msg("user", "──── From: ORCA:ITEMS (orca:items) (status) ────\nSubject: Compost delivered\n"
                        "Four bags arrived this morning.\n[Payload: {}]\n────────"),
            msg("assistant", "NO_REPLY"),
            msg("user", "Great. Remind me what goes in the south bed after the lettuce?"),
            msg("assistant", "Beans, in the second round. Plant them once the lettuce is out, around the end of May."),
        ]),
        ("garden-seeds", "Seed order", [
            msg("user", "Which seeds are we missing?"),
            tool("Read"),
            msg("assistant", "Only beans and the second sowing of carrots."),
        ]),
    ]),
    ("Recipe Bot", "Finds dinners that fit the fridge.", 6, "working", [
        ("recipe-home", "Home", [
            msg("user", "Find something with lentils for tonight, 30 minutes at most"),
            msg("assistant", "Looking through your saved recipes first."),
            tool("Grep"), tool("Read", "running"),
        ]),
    ]),
    ("Travel Scout", "Watches trains and weather.", 47, "waiting", [
        ("travel-home", "Home", [
            msg("user", "Book the train to the coast for the long weekend"),
            tool("WebFetch"), tool("AskUserQuestion", "running"),
            {"kind": "question", "text": "Which train?\nWhat should I add?", "pending": True},
        ]),
    ]),
    ("Bookkeeper", "Sorts receipts every Friday.", 60 * 26, "done", [
        ("books-home", "Home", [
            msg("user", "How did November look?"),
            msg("assistant", "November is closed: 41 receipts sorted, 2 without a category."),
        ]),
    ]),
    ("Language Coach", "Ten minutes of Italian a day.", 60 * 24 * 4, "done", []),
]


CARD = {"itemId": "orca:demo-card", "revision": 1, "body": {
    "kind": "question", "question": "2 questions", "options": [], "resolution": {"state": "pending"}, "questions": [
        {"id": "q1", "question": "Which train?", "header": "Train", "multiSelect": False, "skippable": True,
         "freeTextQuestionId": "q1", "options": [
             {"id": "q1:1", "label": "8:10", "description": "Direct, 2 h 40 min"},
             {"id": "q1:2", "label": "9:40", "description": "Cheaper, one change"}]},
        {"id": "q2", "question": "What should I add?", "header": "Extras", "multiSelect": True, "skippable": True,
         "freeTextQuestionId": "q2", "options": [
             {"id": "q2:1", "label": "Seat by the window"}, {"id": "q2:2", "label": "Bicycle space"}]}]}}


def picture(hue):
    """An invented round face, drawn here: Orca's own art stays out of the repository."""
    n, rows = 96, []
    body = [int(127 + 110 * math.sin(hue + i * 2.1)) for i in range(3)]
    for y in range(n):
        row = b"\0"
        for x in range(n):
            eye = min(math.hypot(x - 37, y - 52), math.hypot(x - 59, y - 52)) < 4
            inside = math.hypot(x - 48, y - 56) < 34
            row += bytes([40, 40, 50, 255] if eye else body + [255] if inside else [0, 0, 0, 0])
        rows.append(row)

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 6, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b""))
    return base64.b64encode(png).decode()


def bridge(request):
    """The requests Resources/orca-bridge.js answers on a real Mac."""
    if request["op"] == "avatars":
        tiles = ["#c5dfb5", "#f6e3a1", "#b3dbf4", "#f4c4cf", "#c9b8e8"]
        return {"avatars": [{"id": "bot-" + b[0], "key": "%02x" % i, "mascot": True, "color": tiles[i],
                             "image": picture(i * 1.3)} for i, b in enumerate(BOTS[:4])]}
    answered = any(m["chat"] == "travel-home" for m in load())
    if request["op"] == "cards":
        return {"fence": 1, "cards": [] if answered else [CARD]}
    if answered: return {"accepted": False, "code": "card_changed"}
    with open(SENT, "w") as f:
        json.dump(load() + [{"chat": "travel-home", "text": "(answered)", "at": NOW}], f)
    return {"accepted": True}


def load():
    try:
        with open(SENT) as f: return json.load(f)
    except (OSError, ValueError):
        return []


def history(chat_id, entries):
    """Base history plus sent messages; each gets an answer after 6 seconds."""
    entries, state = list(entries), None
    if chat_id == "travel-home" and any(m["chat"] == chat_id for m in load()):
        done = [dict(e, pending=False) if "pending" in e else dict(e, state="completed") if "state" in e else e
                for e in entries]
        return done + [msg("assistant", "Booked. The tickets are in your mail.")], "done"
    asking = any(e.get("pending") for e in entries)
    for m in load():
        if m["chat"] != chat_id or asking: continue
        entries.append(msg("user", m["text"]))
        if NOW - m["at"] > 6:
            entries.append(msg("assistant", "Noted. I added that to the plan."))
            state = "done"
        else:
            state = "working"
    return entries, state


def last_said(entries):
    return next((e["text"] for e in reversed(entries) if e.get("role") == "assistant"), None)


def agents():
    out = []
    for name, _, minutes, state, chats in BOTS:
        for i, (cid, title, entries) in enumerate(chats):
            full, new = history(cid, entries)
            at = max([m["at"] for m in load() if m["chat"] == cid], default=NOW - 60 * (minutes + i * 90))
            out.append({"orcaSessionId": cid, "kind": "chat", "agent": "claude",
                        "state": new or (state if i == 0 else "done"), "worktreeId": "folder:" + name,
                        "workspace": name, "title": title, "lastAssistantMessage": last_said(full),
                        "updatedAt": at * 1000})
    out.append({"orcaSessionId": "job-1", "kind": "chat", "agent": "claude", "state": "done", "worktreeId": "wt-site",
                "workspace": "garden-site", "repo": "garden-site", "title": "Fix the watering calendar",
                "lastAssistantMessage": "The calendar now starts on Monday.", "updatedAt": (NOW - 3000) * 1000})
    return out


def worktrees():
    out = [{"worktreeId": "folder:" + b[0], "workspaceKind": "folder-workspace", "repo": "Bots", "bot": b[0],
            "botHome": True, "displayName": b[0], "agents": []} for b in BOTS]
    out.append({"worktreeId": "wt-site", "workspaceKind": "git", "repo": "garden-site", "bot": "Garden Planner",
                "displayName": "watering-calendar", "branch": "refs/heads/watering-calendar",
                "lastActivityAt": (NOW - 600) * 1000, "agents": []})
    return out


def opt(args, name, default=None):
    return args[args.index(name) + 1] if name in args else default


def reply(args):
    cmd = " ".join(args[:2])
    if args[:1] == ["status"]:
        return {"app": {"running": True}, "runtime": {"state": "ready", "reachable": True}}
    if cmd == "bot list":
        return {"bots": [{"id": "bot-" + b[0], "name": b[0], "agent": "claude", "paused": False, "specialty": b[1],
                          "linked": [], "chats": {"count": len(b[4])}} for b in BOTS], "unreachable": []}
    if cmd == "bot chats":
        name = opt(args, "--bot")
        chats = next(b[4] for b in BOTS if b[0] == name)
        return {"bot": name, "chats": [{"id": c, "title": t, "home": t == "Home", "closed": False,
                                        "lastActivityAt": NOW * 1000, "lastSaid": last_said(h)} for c, t, h in chats]}
    if cmd == "worktree ps": return {"worktrees": worktrees()}
    if cmd == "agent list": return {"agents": agents()}
    if cmd == "terminal list":
        return {"terminals": [{"handle": "term_demo", "worktreeId": "wt-site", "title": "..garden-site",
                               "paneTitle": "dev server", "connected": True, "writable": True,
                               "preview": "ready on http://localhost:4000"}]}
    if cmd == "terminal read":
        return {"terminal": {"handle": "term_demo", "status": "running", "source": "screen", "tail": [
            " garden-site   watering-calendar  npm run dev", "", "> garden-site@1.4.0 dev", "",
            "  ready on http://localhost:4000", "  compiled in 412 ms"]}}
    if cmd == "terminal send": return {"send": {"handle": "term_demo", "accepted": True}}
    if cmd in ("agent read", "agent send"):
        cid = args[2].replace("orca_session_id:", "")
        chats = {c: (b[3] if i == 0 else "done", h) for b in BOTS for i, (c, _, h) in enumerate(b[4])}
        if cid not in chats: return None
        state, entries = chats[cid]
        if cmd == "agent read":
            entries, new = history(cid, entries)
            out = {"orcaSessionId": cid, "kind": "chat", "entries": entries, "limited": False}
            if new or state != "waiting": out["state"] = new or state
            return out
        sent = load() + [{"chat": cid, "text": opt(args, "--text"), "at": NOW}]
        with open(SENT, "w") as f: json.dump(sent, f)
        return {"status": "accepted", "receipt": {
            "requestId": "r", "delivery": "admitted_submitted" if state == "done" else "admitted_queued"}}
    return None


if sys.argv[1:2] == ["bridge"]:
    print(json.dumps({"ok": True, "orcaVersion": "fake", "result": bridge(json.loads(base64.b64decode(sys.argv[2])))}))
    sys.exit(0)
result = reply(sys.argv[1:])
if result is None:
    print(json.dumps({"id": "fake", "ok": False, "error": {"code": "agent_unknown", "message": "Not in the fake"}}))
    sys.exit(1)
print(json.dumps({"id": "fake", "ok": True, "result": result}, ensure_ascii=False))
