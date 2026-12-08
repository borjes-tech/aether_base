# End-to-end checks of the base plugins' access and money rules against a running kernel.
#
# Needs: the server running, an organization with currency, party, number_sequence and uom installed, a user with
# no roles (`--plain`) and one who holds currency.currency_admin (`--admin`). The admin run stores an EUR rate
# dated 2000-01-01, so use a test organization.
#
# Usage: python3 base_e2e.py [--base http://localhost:7890] [--org main] [--plain plain] [--admin erp_owner] [-v]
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


def refused(name, action, words=()):
    try:
        action()
    except Failed as failure:
        message = json.dumps(failure.data)
        check(name, not words or any(w in message for w in words), message[:300])
        return
    check(name, False, "was allowed")


plain = Session(args.plain)
admin = Session(args.admin)
base = next(c for c in plain.call("currency", "list_currencies", {"limit": 200})["rows"] if c["is_base"])
other = "EUR" if base["code"] != "EUR" else "USD"

print("1. a person with no role reads base data and changes none of it")
check("anyone reads the currencies", len(plain.call("currency", "list_currencies", {"limit": 5})["rows"]) > 0)
check("anyone reads the units", len(plain.call("uom", "list_units", {})["rows"]) > 0)
refused("no role: switching the base currency is refused", lambda: plain.call("currency", "set_base", {"code": other}), ["not allowed"])
refused("no role: setting a rate is refused",
        lambda: plain.call("currency", "set_rate", {"code": other, "rate": 2, "date": "2000-01-02"}), ["not allowed"])
refused("no role: adding a person is refused", lambda: plain.call("party", "create_person", {"name": f"Nobody {RUN}"}), ["not allowed"])
refused("no role: adding a number sequence is refused",
        lambda: plain.call("number_sequence", "create_sequence", {"code": f"x{RUN}", "label": "X", "prefix": "X-"}), ["not allowed"])

print("2. money")
admin.call("currency", "set_rate", {"code": other, "rate": 1, "date": "2000-01-01"})
for amount, expected in ((1.005, 1.01), (2.675, 2.68), (-1.005, -1.01)):
    answer = admin.call("currency", "convert", {"amount": amount, "from": other, "to": base["code"], "date": "2000-01-01"})
    check(f"{amount} converts at rate 1 to {expected} (half away from zero, no float drift)", answer["amount"] == expected, answer)
refused("the base currency cannot change while rates are stored against it",
        lambda: admin.call("currency", "set_base", {"code": other}), ["remove them"])

passed = sum(1 for _, ok in results if ok)
print(f"\n{passed}/{len(results)} checks passed (run {RUN})")
sys.exit(0 if passed == len(results) else 1)
