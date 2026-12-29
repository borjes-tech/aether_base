// Companies: the legal entities that keep the books.
//
// The name, tax number, addresses and bank accounts of a company are those of its party record
// (`party`, a link to the party plugin's model). The company adds its currency, its fiscal year and
// whether it is the default company.

private fn or_empty(input) {
    if input == () { #{} } else { input }
}

private fn blank(value) {
    value == () || value == ""
}

private fn map_has(m, key) {
    if m == () || type_of(m) != "map" { return false; }
    for k in m.keys() { if k == key { return true; } }
    false
}

private fn leap(year) {
    year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

private fn days_in(month, year) {
    if month == 2 { return if leap(year) { 29 } else { 28 }; }
    if month == 4 || month == 6 || month == 9 || month == 11 { 30 } else { 31 }
}

private fn whole(value, name, low, high) {
    if type_of(value) != "i64" || value < low || value > high {
        fail(name + " is a whole number from " + low.to_string() + " to " + high.to_string());
    }
    value
}

private fn two(n) {
    if n < 10 { "0" + n.to_string() } else { n.to_string() }
}

// A call to another plugin; if it refuses, its message becomes this call's own failure.
private fn through(plugin, function, args) {
    try {
        plugins::invoke(plugin, function, args)
    } catch (e) {
        fail(e.to_string());
    }
}

private fn currency_id(code) {
    let currency = through("currency", "get_currency_by_code", #{ code: code });
    if currency == () { fail("there is no currency " + code); }
    currency.id
}

// The country of a new company when none is named: the one on the organization's profile, else its
// default in Settings > Country.
private fn default_country_id() {
    try {
        let org = organization::get();
        if !blank(org.country) {
            let by_profile = plugins::invoke("country", "get_country", #{ code: org.country });
            if by_profile != () { return by_profile.id; }
        }
    } catch {
    }
    try {
        let found = plugins::invoke("country", "get_org_country", #{});
        if found == () { () } else { found.id }
    } catch {
        ()
    }
}

private fn must_get(id) {
    if blank(id) { fail("a company id is required"); }
    let found = db::get("company", id);
    if found == () { fail("there is no such company"); }
    found
}

private fn check_fiscal(month, day) {
    whole(month, "the fiscal year's first month", 1, 12);
    whole(day, "the fiscal year's first day", 1, days_in(month, 2024));
}

// What to tell the party plugin about the entity.
private fn party_fields(input) {
    let out = #{};
    for key in ["tax_id", "email", "phone", "website", "currency_code"] {
        if input[key] != () { out[key] = input[key]; }
    }
    out
}

// What a new company must satisfy before anything is written: a free name, a fiscal year start that
// exists, a known currency. An import's dry run stops here.
private fn check_new_company(input) {
    if blank(input.name) { fail("a name is required"); }
    let month = if input.fiscal_year_start_month == () { 1 } else { input.fiscal_year_start_month };
    let day = if input.fiscal_year_start_day == () { 1 } else { input.fiscal_year_start_day };
    check_fiscal(month, day);
    if db::find("company", #{ filter: #{ name: input.name }, limit: 1 }).len() > 0 {
        fail("there is already a company called " + input.name);
    }
    if !blank(input.currency_code) { currency_id(input.currency_code); }
}

fn create_company(input) {
    check_new_company(input);
    let month = if input.fiscal_year_start_month == () { 1 } else { input.fiscal_year_start_month };
    let day = if input.fiscal_year_start_day == () { 1 } else { input.fiscal_year_start_day };
    // Checked first, so a mistake does not leave a party record behind.
    let currency = if blank(input.currency_code) { () } else { currency_id(input.currency_code) };
    let fields = party_fields(input);
    let country_pick = if blank(input.country) { default_country_id() } else { input.country };
    // No currency named: the country's usual one.
    if currency == () && country_pick != () {
        let known = through("country", "get_country", #{ id: country_pick });
        if known != () && known.currency != () { currency = known.currency; }
    }
    fields.name = input.name;
    fields.is_customer = false;
    let entity = through("party", "create_organization", fields);
    let data = #{ name: input.name, party: entity.id, fiscal_year_start_month: month, fiscal_year_start_day: day, is_default: false, is_active: true, access_listed: true, pending: true };
    if currency != () { data.currency = currency; }
    if country_pick != () { data.country = country_pick; }
    // An uploaded picture (what `POST /api/media` returns), or nothing.
    if input.logo != () { data.logo = input.logo; }
    let created = db::create("company", data);
    // Its data (what other plugins keep per company) has a database of its own.
    // The kernel makes it in the background and then calls `company_ready`; a command waits instead.
    make_database(created.id, input.wait == true);
    // The first company is the default one.
    if db::find("company", #{ filter: #{ is_default: true }, limit: 1 }).len() == 0 || input.is_default == true {
        set_default_company(#{ id: created.id });
    }
    // The creator owns the company unless they name someone else.
    let c = context::get();
    let owner = if blank(input.owner) { if c.actor.kind == "user" { c.actor.id.to_string() } else { () } } else { input.owner };
    if owner != () {
        let who = ();
        for m in members_list() { if m.id == owner { who = m; } }
        if who == () { fail("that person is not a member of this organization"); }
        if db::find("company_user", #{ filter: #{ user: owner, company: created.id }, limit: 1 }).len() == 0 {
            db::create("company_user", #{ user: owner, user_name: who.display_name, company: created.id, portal: false });
        }
        org::scoped_role(#{ user: owner, role: "company.company_owner", scope: "company", key: bare(created.id) });
    }
    db::get("company", created.id)
}

private fn make_database(company_id, wait) {
    let database = #{ key: bare(company_id) };
    if !wait { database.then = "company_ready"; }
    if org::scope_database(database).queued != true { db::update("company", company_id, #{ pending: false, setup_error: "" }); }
}

// For a company still being set up, or one whose database could not be made. A job already on its way is left alone.
fn retry_company_setup(input) {
    let c = must_get(input.id);
    if !manages_company(c.id) { fail("only an administrator or the company's owner can do this"); }
    if c.pending != true { fail("this company is already set up"); }
    db::update("company", c.id, #{ setup_error: "" });
    make_database(c.id, false);
    db::get("company", c.id)
}

// The kernel's answer to `org::scope_database`: `{ key, ok, error? }`.
fn company_ready(input) {
    if context::get().actor.kind != "system" { fail("only the kernel reports this"); }
    let done = if input.ok == true { #{ pending: false, setup_error: "" } } else { #{ setup_error: input.error } };
    if db::update("company", input.key, done) == () { fail("there is no company " + input.key); }
    realtime::publish(#{ topic: "companies", event: "ready", payload: #{ key: input.key, ok: input.ok } });
}

fn can_join_companies(input) {
    #{ allow: context::get().actor.kind == "user" }
}

// A row of a file imported as companies (the model's `import`): a new company is made as the New
// company form makes it (its party, its database, its owner); a matched one is changed as the edit
// form changes it. A dry run checks a new company without writing, since each step needs the last.
fn import_company(input) {
    let row = input.data;
    if input.existing != () {
        row.id = input.existing.id;
        return update_company(row);
    }
    if input.dry_run == true {
        check_new_company(row);
        return row;
    }
    create_company(row)
}

fn update_company(input) {
    let c = must_get(input.id);
    let changes = #{};
    if input.name != () {
        if blank(input.name) { fail("a name is required"); }
        changes.name = input.name;
        through("party", "update_party", #{ id: c.party, name: input.name });
    }
    let others = party_fields(input);
    others.remove("currency_code");
    if !others.is_empty() {
        others.id = c.party;
        through("party", "update_party", others);
    }
    if !blank(input.currency_code) { changes.currency = currency_id(input.currency_code); }
    if !blank(input.country) { changes.country = input.country; }
    if input.fiscal_year_start_month != () || input.fiscal_year_start_day != () {
        let month = if input.fiscal_year_start_month == () { c.fiscal_year_start_month } else { input.fiscal_year_start_month };
        let day = if input.fiscal_year_start_day == () { c.fiscal_year_start_day } else { input.fiscal_year_start_day };
        check_fiscal(month, day);
        changes.fiscal_year_start_month = month;
        changes.fiscal_year_start_day = day;
    }
    // The address this company's public pages go by; empty gives it none.
    if input.contains("portal_slug") {
        let slug = if input.portal_slug == () { "" } else { input.portal_slug.to_string() };
        slug.trim();
        slug.make_lower();
        if slug != "" {
            if slug.len() > 48 { fail("the portal address is at most 48 characters"); }
            for ch in slug.chars() {
                if !((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '-') { fail("the portal address uses lowercase letters, digits and hyphens only"); }
            }
            for other in db::find("company", #{ filter: #{ portal_slug: slug }, limit: 5 }) {
                if other.id != c.id { fail("another company already has that portal address"); }
            }
        }
        changes.portal_slug = if slug == "" { () } else { slug };
    }
    // Present and empty clears the logo.
    if input.contains("logo") { changes.logo = input.logo; }
    if changes.is_empty() && others.is_empty() { fail("there is nothing to change"); }
    if changes.is_empty() { return c; }
    db::update("company", c.id, changes)
}

fn get_company(input) {
    let c = must_get(input.id);
    // Forms edit `currency_code`; the store keeps a link.
    if c.currency != () {
        let cur = through("currency", "get_currency", #{ id: c.currency });
        if cur != () { c.currency_code = cur.code; }
    }
    c
}

// Rows for SearchPicker: `id` is the ISO code so create/update receive `currency_code`.
// The country picker's rows: the country plus the code of its usual currency (`currency_code`), so choosing a
// country can fill in the currency (`fills="currency_code"` on the field).
fn list_country_options(input) {
    let answer = through("country", "list_countries", or_empty(input));
    let rows = if type_of(answer) == "map" && answer.rows != () { answer.rows } else { answer };
    let listed = through("currency", "list_currencies", #{ limit: 500 });
    let currencies = if type_of(listed) == "map" && listed.rows != () { listed.rows } else { listed };
    let codes = #{};
    for c in currencies {
        let key = c.id.to_string();
        let at = key.index_of(":");
        codes[if at >= 0 { key.sub_string(at + 1) } else { key }] = c.code;
    }
    for r in rows {
        if r.currency != () {
            let key = r.currency.to_string();
            let at = key.index_of(":");
            let bare = if at >= 0 { key.sub_string(at + 1) } else { key };
            if codes[bare] != () { r.currency_code = codes[bare]; }
        }
    }
    answer
}

fn list_currency_codes(input) {
    let answer = through("currency", "list_currencies", or_empty(input));
    let rows = if type_of(answer) == "map" && answer.rows != () { answer.rows } else { answer };
    let out = [];
    for r in rows {
        out.push(#{
            id: r.code,
            code: r.code,
            name: r.name,
            display_name: r.code + " — " + r.name
        });
    }
    out
}

fn list_companies(input) {
    let input = or_empty(input);
    let filter = #{};
    if input.all != true && !map_has(input.filter, "is_active") { filter.is_active = true; }
    if input.filter != () && type_of(input.filter) == "map" && input.filter.keys().len() > 0 {
        if filter.keys().len() == 0 { filter = input.filter; } else { filter = #{ "and": [filter, input.filter] }; }
    }
    let q = if !blank(input.q) { input.q } else if !blank(input.text) { input.text } else { "" };
    let fields = if input.search_fields != () { input.search_fields } else if input.fields != () { input.fields } else { ["name"] };
    let limit = if input.limit == () { 10 } else { input.limit };
    let offset = if input.offset == () { 0 } else { input.offset };
    let order = if blank(input.order) { "name" } else { input.order };
    db::search("company", #{ q: q, fields: fields, filter: filter, limit: limit, offset: offset, order: order })
}

// The companies a person can still be given: the active ones their list (`list_company_users`) does not show. With no
// person chosen yet, every active one.
fn list_companies_to_give(input) {
    let have = [];
    if !blank(input.user) {
        for row in list_company_users(#{ user: input.user }) { have.push(bare(row.company)); }
    }
    db::find("company", #{ filter: #{ is_active: true }, limit: 500, order: "name" }).filter(|c| !have.contains(bare(c.id)))
}

fn get_default_company(input) {
    let rows = db::find("company", #{ filter: #{ is_default: true, is_active: true }, limit: 1 });
    if rows.len() == 0 { () } else { rows[0] }
}

// The company the caller works in now (a customer: the one whose portal they are in), else the default company.
fn get_working_company(input) {
    let now = context::get().company;
    if now == () { return get_default_company(#{}); }
    let found = db::get("company", now.id);
    if found == () { get_default_company(#{}) } else { found }
}

// The id and name of the company this request is in: the one a visitor was sent into, the one a signed-in person chose,
// else the default. Public, since it says nothing but what the page they are on already shows.
fn current_company(input) {
    let now = context::get().company;
    let c = if now != () { db::get("company", now.id) } else { get_default_company(#{}) };
    if c == () { return (); }
    // The portal address is public already (it is in the company's links), so links can be built from it.
    #{ id: c.id, name: c.name, portal_slug: c.portal_slug }
}

// A visitor to a company's public pages names it by its portal address (`portal_slug`); the rest of the request is then
// served in that company (its data, and `context::get().company`). Only for someone who is not signed in: a signed-in
// person works in the company they chose. Answers the company's name, or nothing when there is no such company, it has
// no public pages, or more than one company claims the address.
fn visit_company(input) {
    let code = if input == () || input.code == () { "" } else { input.code.to_string() };
    code.trim();
    code.make_lower();
    if code == "" { return (); }
    let found = db::find("company", #{ filter: #{ portal_slug: code, is_active: true }, limit: 2 });
    if found.len() != 1 { return (); }
    let c = found[0];
    org::visit_scope(#{ key: bare(c.id), company: #{ id: c.id.to_string(), name: c.name, is_default: c.is_default == true } });
    #{ id: c.id, name: c.name, slug: code }
}

fn set_default_company(input) {
    let target = must_get(input.id);
    if target.is_active != true { fail("an archived company cannot be the default"); }
    let ops = [];
    for other in db::find("company", #{ filter: #{ is_default: true }, limit: 20 }) {
        if other.id != target.id { ops.push(#{ op: "update", model: "company", id: other.id, data: #{ is_default: false } }); }
    }
    ops.push(#{ op: "update", model: "company", id: target.id, data: #{ is_default: true } });
    db::transaction(ops);
    db::get("company", target.id)
}

// A new organization has no legal entity yet, and documents, ledgers and payroll all need one. Create the
// default company named after the organization, once: nothing happens when any company exists. The legal
// details (tax number, address) cannot be guessed and are left for an administrator to complete.
fn seed_default_company(input) {
    if db::find("company", #{ limit: 1 }).len() > 0 {
        return #{ created: false, reason: "a company already exists" };
    }
    let org = organization::get();
    let name = org.name;
    if blank(name) { name = org.db_name; }
    let data = #{ name: name, wait: true };
    // The organization's own address is the company's contact email.
    if !blank(org.email) { data.email = org.email; }
    // The organization's currency, when the currency plugin has it; else the books' base currency.
    let code = org.currency;
    if !blank(code) {
        try {
            currency_id(code);
        } catch {
            code = ();
        }
    }
    if blank(code) {
        try {
            let base = plugins::invoke("currency", "get_base", #{});
            if base != () && !blank(base.code) { code = base.code; }
        } catch {
        }
    }
    if !blank(code) { data.currency_code = code; }
    let created = create_company(data);
    // Country and currency both known: nothing is left for the "Set up your company" step to ask.
    if created.country != () && created.currency != () {
        created = db::update("company", created.id, #{ setup_done: true });
    }
    #{ created: true, company: created.name, currency: code }
}

fn archive_company(input) {
    let c = must_get(input.id);
    if c.is_default == true { fail("make another company the default before archiving this one"); }
    db::update("company", c.id, #{ is_active: false })
}

// The fiscal year that contains a date, for a company (the default one unless an id is given):
// { start, end } as dates, both included.
fn fiscal_year(input) {
    let input = or_empty(input);
    let c = if blank(input.id) { get_default_company(#{}) } else { must_get(input.id) };
    if c == () { fail("there is no default company"); }
    let date = if blank(input.date) { context::get().now.sub_string(0, 10) } else { input.date };
    if type_of(date) != "string" || date.len() != 10 { fail("a date is written like 2026-10-05"); }
    let year = date.sub_string(0, 4).parse_int();
    let month = date.sub_string(5, 2).parse_int();
    let day = date.sub_string(8, 2).parse_int();
    let sm = c.fiscal_year_start_month;
    let sd = c.fiscal_year_start_day;
    // A fiscal year that starts on 29 February starts on the 28th in years without one.
    let this_year_day = if sm == 2 && sd == 29 && !leap(year) { 28 } else { sd };
    let starts_before = month > sm || (month == sm && day >= this_year_day);
    let start_year = if starts_before { year } else { year - 1 };
    let start_day = if sm == 2 && sd == 29 && !leap(start_year) { 28 } else { sd };
    let next_year = start_year + 1;
    let next_day = if sm == 2 && sd == 29 && !leap(next_year) { 28 } else { sd };
    // The year ends the day before the next one starts.
    let end_year = next_year;
    let end_month = sm;
    let end_day = next_day - 1;
    if end_day < 1 {
        end_month = sm - 1;
        if end_month < 1 { end_month = 12; end_year = next_year - 1; }
        end_day = days_in(end_month, end_year);
    }
    #{
        company: c.id,
        start: start_year.to_string() + "-" + two(sm) + "-" + two(start_day),
        end: end_year.to_string() + "-" + two(end_month) + "-" + two(end_day)
    }
}

// ---- Desk demo data

private fn demo_count(input) {
    let n = if input.count == () { 10 } else { input.count };
    if type_of(n) == "f64" { n = n.to_int(); }
    if n < 1 { n = 1; }
    if n > 10000 { n = 10000; }
    n
}

fn generate_demo_company(input) {
    let input = or_empty(input);
    let n = demo_count(input);
    let names = ["Northwind Trading", "Acme Holdings", "Sunrise Retail", "Harbor Logistics", "Cedar Health", "Atlas Manufacturing", "Riverbank Finance", "Summit Media", "Lakeside Foods", "Pioneer Energy"];
    let ids = [];
    let i = 0;
    while i < n {
        let name = names[i % names.len()];
        if i >= names.len() { name = name + " " + (i + 1).to_string(); }
        // Unique name: create_company refuses duplicates.
        let stamp = context::get().now.sub_string(0, 4) + context::get().now.sub_string(5, 2) + context::get().now.sub_string(8, 2);
        let unique = name + " (" + stamp + "-" + (i + 1).to_string() + ")";
        let created = create_company(#{ name: unique, currency_code: "USD" });
        ids.push(created.id);
        i += 1;
    }
    #{ created: ids.len(), ids: ids }
}

// ---- first-run confirmation
//
// A new organization gets a default company named after it. An administrator confirms the real name
// and legal details once; until then the Apps page offers the setup step.

private fn admin_here() {
    let c = context::get();
    if c.actor.kind == "system" { return true; }
    for r in c.roles { if r == "org_admin" || r == "company.company_manager" { return true; } }
    false
}

// An administrator, or the owner of that company while working in it: the `company_owner` role is given for one
// company, so the kernel counts it only while the person's working company is that one.
private fn manages_company(company_id) {
    if admin_here() { return true; }
    let c = context::get();
    let owner = false;
    for r in c.roles { if r == "company.company_owner" { owner = true; } }
    if !owner || c.company == () { return false; }
    bare(c.company.id) == bare(company_id)
}

private fn first_company() {
    let rows = db::find("company", #{ filter: #{ is_default: true, is_active: true }, limit: 1 });
    if rows.len() == 0 { () } else { rows[0] }
}

// The setup step is a company manager's: an administrator gives themselves the role to do it.
private fn sets_up_companies() {
    let c = context::get();
    if c.actor.kind == "system" { return true; }
    c.roles.contains("company.company_manager")
}

// For the Apps page: true while there is no default company, and only for a company manager.
fn needs_company_setup(input) {
    sets_up_companies() && first_company() == ()
}

// The form's data: the default company, as it is now.
fn get_company_setup(input) {
    let c = first_company();
    if c == () { return #{}; }
    get_company(#{ id: c.id })
}

fn complete_company_setup(input) {
    if !sets_up_companies() { fail("only a company manager can set up the company"); }
    if blank(input.name) { fail("a name is required"); }
    let c = first_company();
    if c == () {
        // The company the setup makes is the one everything starts in.
        let made = create_company(#{ name: input.name, currency_code: input.currency_code, country: input.country, is_default: true });
        return db::update("company", made.id, #{ setup_done: true });
    }
    let changes = #{ id: c.id, name: input.name };
    if !blank(input.currency_code) { changes.currency_code = input.currency_code; }
    if !blank(input.country) { changes.country = input.country; }
    if blank(input.country) && c.country == () { fail("choose the country the company is established in"); }
    update_company(changes);
    db::update("company", c.id, #{ setup_done: true })
}

// The answers given while the organization was being made: the country, by its code, and with it the currency.
// Runs after `seed_default_company`.
fn start_company(input) {
    let place = through("country", "get_country", #{ code: input.country });
    let c = first_company();
    let answers = #{ name: if c == () { organization::get().name } else { c.name }, country: place.id };
    if place.currency != () {
        let money = through("currency", "get_currency", #{ id: place.currency });
        if money != () {
            answers.currency_code = money.code;
            // Nothing has been counted in another currency yet: the apps installed next keep their books in this one.
            // Only while the organization is being made; changing it later is for who looks after currencies.
            if context::get().actor.kind == "system" { through("currency", "set_base", #{ code: money.code }); }
        }
    }
    complete_company_setup(answers)
}

// ---- who may work in which company
//
// A member with no rows here may work in every company; once given any, only in those. The shell's
// company switcher offers a member only the companies they are given.

private fn members_list() {
    let answer = org::members();
    let rows = if type_of(answer) == "map" && answer.data != () { answer.data } else { answer };
    if type_of(rows) != "array" { [] } else { rows }
}

// The picker's rows: the organization's active members.
fn list_company_members(input) {
    let out = [];
    for m in members_list() {
        out.push(#{ id: m.id, name: m.display_name, display_name: m.display_name });
    }
    out
}

fn list_company_users(input) {
    let input = or_empty(input);
    let filter = #{};
    // The company page passes only the part of the id after the colon.
    if !blank(input.company) { input.company = must_get(input.company).id; }
    if !blank(input.company) { filter.company = input.company; }
    if !blank(input.user) { filter.user = input.user; }
    let rows = db::find("company_user", #{ filter: filter, limit: 500, order: "user_name" });
    let given = rows.len() > 0;
    rows = rows.filter(|r| r.revoked != true);
    for r in rows { r.source = if r.portal == true { "portal" } else { "given" }; }
    // One member's list: with no company given, they work in the default one.
    if !blank(input.user) && blank(input.company) && !given {
        let standard = get_default_company(#{});
        if standard != () {
            rows.push(#{ id: "default:" + input.user, user: input.user, company: standard.id, source: "default" });
        }
    }
    // Members nobody gave a company to work in the default one: show them there too.
    if !blank(input.company) && blank(input.user) && must_get(input.company).is_default == true {
        let have = #{};
        for r in db::find("company_user", #{ limit: 5000 }) { have[r.user] = true; }
        for m in members_list() {
            if have[m.id] != true {
                rows.push(#{ id: "default:" + m.id, user: m.id, user_name: m.display_name, company: input.company, source: "default" });
            }
        }
    }
    rows
}

fn assign_company_user(input) {
    if blank(input.user) { fail("choose a member"); }
    let c = must_get(input.company);
    if !manages_company(c.id) { fail("only an administrator or the company's owner can give access to a company"); }
    if c.is_active != true { fail("this company is archived"); }
    let who = ();
    for m in members_list() { if m.id == input.user { who = m; } }
    if who == () { fail("that person is not a member of this organization"); }
    if db::find("company_user", #{ filter: #{ user: input.user, company: c.id }, limit: 1 }).filter(|r| r.revoked != true).len() > 0 {
        fail(who.display_name + " already has access to " + c.name);
    }
    // A member with no rows works in the default company; the first row given must not take that away.
    let portal = input.portal == true;
    if !portal && db::find("company_user", #{ filter: #{ user: input.user }, limit: 1 }).len() == 0 {
        let fallback = get_default_company(#{});
        if fallback != () && fallback.id != c.id {
            db::create("company_user", #{ user: input.user, user_name: who.display_name, company: fallback.id });
        }
    }
    // Given access again: what was kept to say "no company" goes.
    for r in db::find("company_user", #{ filter: #{ user: input.user }, limit: 500 }) {
        if r.revoked == true { db::delete("company_user", r.id); }
    }
    db::create("company_user", #{ user: input.user, user_name: who.display_name, company: c.id, portal: portal })
}

fn remove_company_user(input) {
    if blank(input.id) { fail("an id is required"); }
    if input.id.to_string().starts_with("default:") {
        fail("this member works in the default company until they are given others; give them another company to change that");
    }
    let row = db::get("company_user", input.id);
    if row == () { fail("there is no such access"); }
    if !manages_company(row.company) { fail("only an administrator or the company's owner can remove access to a company"); }
    if row.portal == true {
        org::scoped_role(#{ user: row.user, role: "company.portal", scope: "company", key: bare(row.company), give: false });
    }
    // A customer's last access is kept, marked removed: with no row at all they would work in the default company.
    if row.portal == true && db::find("company_user", #{ filter: #{ user: row.user }, limit: 2 }).len() == 1 {
        return db::update("company_user", input.id, #{ revoked: true });
    }
    db::delete("company_user", input.id)
}

// Members with no company rows used to work in every company. Access is now listed member by member
// and a member with none starts in the default company only, so each such member is given a row for
// every active company, once: companies made since carry `access_listed` and are left out.
fn backfill_company_access(input) {
    let companies = db::find("company", #{ filter: #{ is_active: true }, limit: 500 });
    let pending = false;
    for c in companies { if c.access_listed != true { pending = true; } }
    if !pending { return #{ added: 0, reason: "nothing to list" }; }
    let have = #{};
    for r in db::find("company_user", #{ limit: 5000 }) { have[r.user] = true; }
    let added = 0;
    for m in members_list() {
        if have[m.id] == true { continue; }
        for c in companies {
            db::create("company_user", #{ user: m.id, user_name: m.display_name, company: c.id });
            added += 1;
        }
    }
    for c in companies { db::update("company", c.id, #{ access_listed: true }); }
    #{ added: added }
}

// ---- scope `company`
//
// Plugins that say `[data] isolation = "company.company"` keep each record to the company it was made in. The
// kernel asks these two functions, for the person calling, and knows nothing else about companies.

private fn bare(id) {
    let key = id.to_string();
    let at = key.index_of(":");
    if at >= 0 { key.sub_string(at + 1) } else { key }
}

// The companies a person may work in, as `{ id, name, is_default }`: every active one for an administrator, the ones
// given to them, or (a member nobody gave one) the default company. Answers from its arguments alone, because the
// kernel asks it while it is still working out `context::get`.
private fn company_choices(me, roles) {
    let admin = false;
    for r in roles { if r == "org_admin" || r == "company.company_manager" { admin = true; } }
    let active = db::find("company", #{ filter: #{ is_active: true }, limit: 500, order: "name" }).filter(|co| co.pending != true);
    let pick = |co| #{ id: co.id.to_string(), name: co.name, is_default: co.is_default == true };
    let out = [];
    if admin {
        for co in active { out.push(pick.call(co)); }
        return out;
    }
    let mine = [];
    let rows = db::find("company_user", #{ filter: #{ user: #{ "in": [me, bare(me)] } }, limit: 500 });
    for row in rows { if row.revoked != true { mine.push(bare(row.company)); } }
    if rows.len() > 0 {
        for co in active { if mine.contains(bare(co.id)) { out.push(pick.call(co)); } }
        return out;
    }
    for co in active { if co.is_default == true { out.push(pick.call(co)); } }
    if out.len() == 0 { for co in active { out.push(pick.call(co)); } }
    out
}

// What the kernel shows in the shell and puts on `context::get`: the companies this person may work in.
fn rule_scope_company_choices(input) {
    company_choices(input.user.to_string(), input.roles)
}

// The keys of the companies the caller may see. A visitor sees none.
fn rule_scope_company_allowed(input) {
    let c = context::get();
    let keys = [];
    // A visitor or a background job has no company of their own: they are served by the default one.
    if c.actor.kind != "user" {
        let standard = rule_scope_company_default(#{});
        if standard != () { keys.push(standard); }
        return keys;
    }
    for ch in company_choices(c.actor.id.to_string(), c.roles) { keys.push(bare(ch.id)); }
    keys
}

// The company new records are made in: the one the person is working in.
fn rule_scope_company_current(input) {
    let c = context::get();
    let now = c.company;
    if now != () { return bare(now.id); }
    // Visitors and background jobs are not in a company: their records go to the default one.
    if c.actor.kind != "user" { rule_scope_company_default(#{}) } else { () }
}

// Every company that has work of its own: the kernel runs a recurring task of a plugin that keeps its data per company
// once for each of them.
fn rule_scope_company_keys(input) {
    let out = [];
    for c in db::find("company", #{ filter: #{ is_active: true }, limit: 1000 }) {
        if c.pending == true { continue; }
        out.push(#{ key: bare(c.id), id: c.id.to_string(), name: c.name, is_default: c.is_default == true });
    }
    out
}

// The company records made before their model was scoped belong to: the default one.
fn rule_scope_company_default(input) {
    let standard = db::find("company", #{ filter: #{ is_default: true }, limit: 1 });
    if standard.len() > 0 { bare(standard[0].id) } else { () }
}

// A person joined the organization (`aether.member_added`). When the invite named companies (`extra.companies`, a list
// of company ids) they are given access to them; the rest keeps the default rule. A company that is gone, archived or
// already listed is skipped.
fn on_member_added(input) {
    let extra = input.payload.extra;
    if extra == () || type_of(extra) != "map" { return #{ added: 0 }; }
    let ids = extra.companies;
    if ids == () || type_of(ids) != "array" { return #{ added: 0 }; }
    // An administrator (or the kernel itself) may name any company. Anyone else only the companies they have access to
    // themselves, so inviting never gives more than the inviter could give.
    let by = input.payload.invited_by;
    let anyone = by == ();
    for r in input.payload.invited_by_roles { if r == "org_admin" { anyone = true; } }
    let mine = [];
    if !anyone {
        let rows = db::find("company_user", #{ filter: #{ user: by }, limit: 500 });
        for row in rows { if row.revoked != true { mine.push(bare(row.company)); } }
        if rows.len() == 0 {
            let standard = get_default_company(#{});
            if standard != () { mine.push(bare(standard.id)); }
        }
    }
    // A customer (portal user) gets the portal role in each company and no more: no default company, no staff roles.
    let portal = extra.portal == true;
    let added = 0;
    for id in ids {
        if !anyone && !mine.contains(bare(id)) { continue; }
        try {
            assign_company_user(#{ user: input.payload.user_id, company: id, portal: portal });
            if portal {
                org::scoped_role(#{ user: input.payload.user_id, role: "company.portal", scope: "company", key: bare(id) });
            }
            added += 1;
        } catch (e) { }
    }
    // The customer's party record is the one that points at their login.
    if portal && !blank(extra.party) {
        try { plugins::invoke("party", "link_user", #{ id: extra.party, user: input.payload.user_id }); } catch (e) { }
    }
    #{ added: added }
}

// Invite someone by email to this company: they join the organization (or are added, if they have an account) and get
// access to this company; an account made through the invite gets its company rows when the invite is accepted.
fn invite_company_user(input) {
    if blank(input.email) { fail("enter an email address"); }
    let c = must_get(input.company);
    if !manages_company(c.id) { fail("only an administrator or the company's owner can invite people"); }
    if c.is_active != true { fail("this company is archived"); }
    let payload = #{ email: input.email, extra: #{ companies: [c.id] } };
    if !blank(input.username) { payload.username = input.username; }
    org::invite(payload)
}

// Invite a customer by email to the portal of this company: they get an account that can use the company's portal pages
// and nothing else. Naming their party record links the account to it.
fn invite_portal_user(input) {
    if blank(input.email) { fail("enter an email address"); }
    let c = must_get(input.company);
    if !manages_company(c.id) { fail("only an administrator or the company's owner can invite customers"); }
    if c.is_active != true { fail("this company is archived"); }
    let extra = #{ companies: [c.id], portal: true };
    if !blank(input.party) { extra.party = input.party; }
    let payload = #{ email: input.email, extra: extra };
    if !blank(input.username) { payload.username = input.username; }
    org::invite(payload)
}

// The parties a customer can be linked to.
fn list_party_options(input) {
    let answer = through("party", "list_parties", #{ q: or_empty(input).q, limit: 50 });
    if type_of(answer) == "map" && answer.rows != () { answer.rows } else { answer }
}
