# End-to-end checks of the automation plugin against a running kernel.
#
# Needs: the server running, an organization with the base plugins and `automation` installed, an administrator
# (`--admin`, who holds party.party_editor,
# number_sequence.sequence_admin and calendar.calendar_manager) and a user with no roles (`--plain`).
#
# Usage: python3 automation_e2e.py [--base http://localhost:7890] [--org main] [--plain plain] [--admin erp_owner] [-v]
import argparse, json, secrets, sys, urllib.error, urllib.request

ap = argparse.ArgumentParser()
ap.add_argument("--base", default="http://localhost:7890")
ap.add_argument("--org", default="main")
ap.add_argument("--plain", default="plain")
ap.add_argument("--admin", default="erp_owner")
ap.add_argument("--password", default="Test-pass-123")
ap.add_argument("-v", action="store_true")
args = ap.parse_args()
RUN = secrets.token_hex(3)


class Failed(Exception):
    def __init__(self, status, data):
        super().__init__(f"{status}: {json.dumps(data)[:400]}")
        self.status, self.data = status, data


class Session:
    def __init__(self, username):
        self.cookies = {"aether_csrf": secrets.token_hex(16)}
        self.post("/api/auth/login", {"username": username, "password": args.password})
        try:
            self.post("/api/auth/org", {"org": args.org})
        except Failed as failure:
            if failure.status != 404:
                raise

    def post(self, path, body, method="POST"):
        request = urllib.request.Request(args.base + path, data=json.dumps(body).encode(), method=method)
        request.add_header("content-type", "application/json")
        request.add_header("origin", args.base)
        request.add_header("x-csrf-token", self.cookies["aether_csrf"])
        request.add_header("cookie", "; ".join(f"{k}={v}" for k, v in self.cookies.items()))
        try:
            response = urllib.request.urlopen(request)
            status, raw, headers = response.status, response.read(), response.headers
        except urllib.error.HTTPError as error:
            status, raw, headers = error.code, error.read(), error.headers
        for cookie in headers.get_all("set-cookie") or []:
            name, _, rest = cookie.partition("=")
            self.cookies[name.strip()] = rest.split(";")[0]
        data = json.loads(raw) if raw else None
        if status >= 400:
            raise Failed(status, data)
        return data

    def call(self, plugin, function, body=None):
        answer = self.post(f"/api/plugins/{plugin}/{function}", body or {})
        if args.v:
            print(f"    {plugin}.{function} -> {json.dumps(answer)[:300]}")
        return answer


results = []


def check(name, condition, detail=""):
    results.append((name, bool(condition)))
    print(("  ok    " if condition else "  FAIL  ") + name + ("" if condition else f"  [{detail}]"))



import time


def call(who, function, body=None, plugin="automation"):
    return who.call(plugin, function, body)


def nodes(flow):
    return {node["id"]: node for node in flow["nodes"]}


def chain(*steps, label=None, **trigger):
    values = {"label": label or f"Red urgent {RUN}", "model": "party.party_tag", "on": "created", **trigger}
    out = [{"id": "t", "kind": "trigger", "values": values}]
    out += [{"id": f"n{i}", "kind": kind, "values": v} for i, (kind, v) in enumerate(steps, 1)]
    return {"nodes": out}


def tag(who, name):
    who.call("party", "add_tag", {"name": name})
    return color(who, name)


def color(who, name):
    rows = who.call("party", "list_tags", {})
    rows = rows if isinstance(rows, list) else rows.get("rows", [])
    return next((row.get("color") or "" for row in rows if row["name"] == name), None)


def settled(read, wanted, seconds=20):
    until = time.time() + seconds
    while time.time() < until:
        if read() == wanted:
            return True
        time.sleep(0.5)
    return False


admin, plain = Session(args.admin), Session(args.plain)
URGENT, CALM = f"urgent-{RUN}", f"calm-{RUN}"

print("editor")
new = call(admin, "editor_flow", {"id": "new"})
check("a new flow has a trigger", [n["kind"] for n in new["nodes"]] == ["trigger"], new)
check("five kinds of step can be added", [p["kind"] for p in new["palette"]] == ["condition", "set", "notify", "assign", "call"], new)
added = call(admin, "editor_flow", {"id": "new", "chain": chain(), "add": "condition"})
check("a step can be added", [n["kind"] for n in added["nodes"]] == ["trigger", "condition"], added)

red = chain(("condition", {"field": "name", "op": "eq", "value": URGENT}), ("set", {"field": "color", "value": "red"}))
saved = call(admin, "save_flow", {"id": "new", "chain": red})
check("the flow saves", not saved.get("errors") and saved.get("redirect") == "/base/automation", saved)


def mine():
    return [row for row in call(admin, "list_automations") if row["label"] == f"Red urgent {RUN}"]


check("it is listed once", len(mine()) == 1, mine())
tag(admin, URGENT)
tag(admin, CALM)
check("the urgent tag turns red", settled(lambda: color(admin, URGENT), "red"), color(admin, URGENT))
check("the calm tag does not", color(admin, CALM) == "", color(admin, CALM))

ident = mine()[0]["id"]
again = call(admin, "editor_flow", {"id": ident})
values = [node_values for node_values in ({f["name"]: f["value"] for f in n["fields"]} for n in again["nodes"])]
check("opened again it shows what was saved", [n["kind"] for n in again["nodes"]] == ["trigger", "condition", "set"]
      and values[1]["value"] == URGENT and values[2]["value"] == "red" and not again["read_only"], again)
reopened = {"nodes": [{"id": n["id"], "kind": n["kind"], "values": {f["name"]: f["value"] for f in n["fields"]}} for n in again["nodes"]]}
saved = call(admin, "save_flow", {"id": ident, "chain": reopened})
check("saving again keeps one automation", not saved.get("errors") and len(mine()) == 1, [saved, mine()])

told = call(admin, "test_flow", {"id": ident, "chain": chain(("set", {"field": "color", "value": "blue"}))})
check("a test says what it would do", any("color" in line and "blue" in line for line in told.get("report", [])), told)
check("and changes nothing", color(admin, URGENT) == "red" and color(admin, CALM) == "", color(admin, CALM))

print("checks on the steps")


def refused_on(name, payload, node):
    answer = call(admin, "save_flow", {"id": "new", "chain": payload})
    check(name, [e["node"] for e in answer.get("errors", [])][:1] == [node] and not answer.get("redirect"), answer)


refused_on("an empty condition value is named on its step",
           chain(("condition", {"field": "name", "op": "eq", "value": ""}), ("set", {"field": "color", "value": "red"}),
                 label=f"Empty {RUN}"), "n1")
refused_on("a flow without a step is named on the trigger", chain(label=f"Bare {RUN}"), "t")
check("nothing was saved", not [r for r in call(admin, "list_automations") if r["label"] in (f"Empty {RUN}", f"Bare {RUN}")])
weekly = call(admin, "save_flow", {"id": "new", "chain": chain(("set", {"field": "color", "value": "red"}),
              label=f"Weekly {RUN}", on="weekly", day="MON", time="08:30")})
check("a weekly trigger saves", not weekly.get("errors"), weekly)

print("typed values")
admin.call("number_sequence", "create_sequence", {"code": f"seq{RUN}", "label": f"Seq {RUN}", "padding": 7})
numbers = {"label": f"Wide {RUN}", "model": "number_sequence.number_sequence", "on": "created"}
told = call(admin, "test_flow", {"id": "new", "chain": chain(("condition", {"field": "padding", "op": "gt", "value": "6"}),
            ("set", {"field": "gapless", "value": True}), **numbers)})
check("a typed number is compared as a number and yes is set as yes",
      any("gapless to true" in line for line in told.get("report", [])), told)
refused_on("text for a number is named on its step",
           chain(("condition", {"field": "padding", "op": "gt", "value": "wide"}), ("set", {"field": "label", "value": "x"}),
                 **{**numbers, "label": f"Bad {RUN}"}), "n1")
admin.call("calendar", "seed_calendars", {})
def dated(value):
    return call(admin, "test_flow", {"id": "new", "chain": chain(("set", {"field": "date", "value": value}),
                label=f"Today {RUN}", model="calendar.holiday", on="created")})


told = dated("2026-12-31")
check("a typed date is accepted", told.get("report") and not told.get("errors"), told)
told = dated("$now")
check("$now for a date without a time is refused by name",
      any("$now" in e["message"] for e in told.get("errors", [])), told)

print("a person without rights")
told_me = chain(("notify", {"to": "me", "title": "Tag", "body": "A tag was made"}), label=f"Tell me {RUN}")
saved = call(plain, "save_flow", {"id": "new", "chain": told_me})
check("may have themselves told", not saved.get("errors"), saved)
theirs = next(r for r in call(admin, "list_automations") if r["label"] == f"Tell me {RUN}")
seen = call(admin, "editor_flow", {"id": theirs["id"]})
check("another person's recipient can only be read", seen["read_only"] and seen.get("notice"), seen)
kept = call(admin, "save_flow", {"id": theirs["id"], "chain": told_me})
check("and is not saved over", kept.get("errors") and not kept.get("redirect"), kept)

green = chain(("set", {"field": "color", "value": "green"}), label=f"Green {RUN}")
saved = call(plain, "save_flow", {"id": "new", "chain": green})
told = call(plain, "test_flow", {"id": "new", "chain": green})
check("a test shows the change refused", any("not" in line.lower() for line in told.get("report", [])), told)
tag(admin, f"plain-{RUN}")
time.sleep(3)
check("and the run does not make it", color(admin, f"plain-{RUN}") == "", color(admin, f"plain-{RUN}"))

print("the list and history")
OFF = f"off-{RUN}"
call(admin, "save_flow", {"id": "new", "chain": chain(("condition", {"field": "name", "op": "eq", "value": OFF}),
     ("set", {"field": "color", "value": "red"}), label=f"Switched {RUN}")})


def row(who, label):
    return next((r for r in call(who, "list_automations") if r["label"] == label), None)


one = row(admin, f"Switched {RUN}")
check("the list says what it is for", one and one["enabled"] and one["model"] and one["when"] == "a record is made"
      and one["by"] == "You", one)
check("a person without rights sees only their own", row(plain, f"Switched {RUN}") is None, call(plain, "list_automations"))
call(admin, "switch_automation", {"id": one["id"]})
check("it can be switched off", row(admin, f"Switched {RUN}")["enabled"] is False, row(admin, f"Switched {RUN}"))
tag(admin, OFF)
time.sleep(3)
check("switched off it does nothing", color(admin, OFF) == "", color(admin, OFF))
ran = call(admin, "history")
check("history names what ran", any(r["label"] == f"Red urgent {RUN}" and r["outcome"] == "succeeded" for r in ran), ran[:3])
call(admin, "remove_automation", {"id": one["id"]})
check("a removed one leaves the list", row(admin, f"Switched {RUN}") is None, one)

failed = [name for name, passed in results if not passed]
print(f"\n{len(results) - len(failed)} passed, {len(failed)} failed")
sys.exit(1 if failed else 0)
