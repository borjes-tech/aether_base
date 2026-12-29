// Automations: a column of steps on screen, a kernel automation definition underneath.
//
// The kernel does the checking and the running. This plugin only translates: `to_definition` turns what
// is on screen into what `automation::save` takes, and `to_values` turns a saved one back. Anything the
// screen cannot show is left alone: it opens read-only and is never saved over.

private fn blank(v) { v == () || v == "" }

private fn or_empty(v) { if v == () { "" } else { v } }

private fn option(value, label) { #{ value: value, label: label } }

private fn field(name, label, type, value) { #{ name: name, label: label, type: type, value: value } }

private fn choice(name, label, value, options) {
    #{ name: name, label: label, type: "choice", value: or_empty(value), options: options }
}

private fn reload(f) { f.reload = true; f }

private fn searched(f) { f.search = true; f }

private fn named(list, name) {
    for item in list { if item.name == name { return item; } }
    ()
}

private fn labelled(list, name) {
    let found = named(list, name);
    if found == () { or_empty(name) } else { found.label }
}

private fn options_of(list) { list.map(|item| #{ value: item.name, label: item.label }) }

// The model's full source (fields, roles, actions): the short list names the models only.
private fn source_of(told, model) {
    for s in told.sources {
        if s.plugin + "." + s.model == model {
            if "fields" in s { return s; }
            let full = automation::sources(#{ model: model });
            return if full.sources.len() > 0 { full.sources[0] } else { () };
        }
    }
    ()
}

private fn kinds() {
    [
        #{ kind: "condition", label: "Only if" },
        #{ kind: "set", label: "Set a field" },
        #{ kind: "notify", label: "Tell someone" },
        #{ kind: "assign", label: "Assign to a role" },
        #{ kind: "call", label: "Run an action" },
    ]
}

private fn operators() {
    [
        option("eq", "is"), option("ne", "is not"), option("gt", "is more than"), option("gte", "is at least"),
        option("lt", "is less than"), option("lte", "is at most"), option("empty", "is empty"),
        option("filled", "is filled"),
    ]
}

private fn days() {
    [
        option("MON", "Monday"), option("TUE", "Tuesday"), option("WED", "Wednesday"), option("THU", "Thursday"),
        option("FRI", "Friday"), option("SAT", "Saturday"), option("SUN", "Sunday"),
    ]
}

private fn on_text(on) {
    if on == "created" { "a record is made" }
    else if on == "changed" { "a record is changed" }
    else if on == "every" { "every so often" }
    else if on == "daily" { "every day" }
    else if on == "weekly" { "every week" }
    else { "" }
}

private fn when_text(v) {
    let on = or_empty(v.on);
    if on == "created" { "a record is made" }
    else if on == "changed" { "a record is changed" }
    else if on == "every" { "every " + or_empty(v.count) + (if v.unit == "h" { " hours" } else { " minutes" }) }
    else if on == "daily" { "every day at " + or_empty(v.time) }
    else if on == "weekly" { "every week, " + labelled(days().map(|d| #{ name: d.value, label: d.label }), v.day) + " " + or_empty(v.time) }
    else { "" }
}

// The form field for a value of `of` (a source's field), whatever holds it.
private fn value_field(name, label, of, value) {
    if of != () && of.type == "bool" { return field(name, label, "boolean", value == true); }
    if of != () && of.options.len() > 0 { return choice(name, label, value, of.options); }
    let type = if of != () && (of.type == "int" || of.type == "float" || of.type == "decimal") { "number" }
        else if of != () && of.type == "text" { "longtext" }
        else { "text" };
    let f = field(name, label, type, or_empty(value));
    if of != () && of.type == "date" { f.help = "A date, such as 2026-12-31"; }
    if of != () && of.type == "datetime" { f.help = "A date and time, or $now"; }
    f
}

private fn trigger_node(v, told, source, fixed_model) {
    let models = told.sources.map(|s| #{ value: s.plugin + "." + s.model, label: s.label + " (" + s.plugin + ")" });
    if fixed_model != () {
        models = models.filter(|m| m.value == fixed_model);
        if models.len() == 0 { models = [option(fixed_model, fixed_model)]; }
    }
    let fields = [
        field("label", "Name", "text", or_empty(v.label)),
        searched(reload(choice("model", "For records of", v.model, models))),
        reload(choice("on", "When", v.on, [
            option("created", "A record is made"), option("changed", "A record is changed"),
            option("every", "Every so often"), option("daily", "Every day"), option("weekly", "Every week"),
        ])),
    ];
    if v.on == "changed" && source != () {
        let f = field("fields", "Only when these change", "choices", if v.fields == () { [] } else { v.fields });
        f.options = options_of(source.fields);
        fields.push(f);
    }
    if v.on == "every" {
        fields.push(field("count", "Every", "number", or_empty(v.count)));
        fields.push(choice("unit", "Unit", v.unit, [option("m", "minutes"), option("h", "hours")]));
    }
    if v.on == "weekly" { fields.push(choice("day", "On", v.day, days())); }
    if v.on == "daily" || v.on == "weekly" {
        let f = field("time", "At", "text", or_empty(v.time));
        f.help = "Hours and minutes, such as 08:30, in the organization's time zone";
        fields.push(f);
    }
    if told.admin && source != () && source.scoped {
        fields.push(field("everywhere", "For all companies", "boolean", v.everywhere == true));
    }
    #{ id: "t", kind: "trigger", label: "When", summary: on_text(v.on), rank: 0, fixed: true, fields: fields }
}

// The form field for one input of an action.
private fn input_field(name, p, value) {
    let key = "with." + name;
    if p.type == "boolean" { return field(key, name, "boolean", value == true); }
    if "enum" in p { return choice(key, name, value, p["enum"].map(|e| #{ value: e, label: e })); }
    let type = if p.type == "number" || p.type == "integer" { "number" } else { "text" };
    field(key, name, type, or_empty(value))
}

private fn step_node(id, kind, v, source) {
    let fields = if source == () { [] } else { source.fields };
    let settable = fields.filter(|f| f.settable);
    let roles = if source == () { [] } else { source.roles };
    let out = [];
    let label = "";
    let summary = "";
    if kind == "condition" {
        label = "Only if";
        let of = named(fields, v.field);
        out.push(reload(choice("field", "Field", v.field, options_of(fields))));
        out.push(reload(choice("op", "Is", v.op, operators())));
        if v.op != "empty" && v.op != "filled" { out.push(value_field("value", "Value", of, v.value)); }
        // Summaries hold only what reloads the form: a typed value would be a step behind.
        if !blank(v.field) && !blank(v.op) {
            summary = labelled(fields, v.field) + " " + labelled(operators().map(|o| #{ name: o.value, label: o.label }), v.op);
        }
    } else if kind == "set" {
        label = "Set a field";
        let of = named(settable, v.field);
        out.push(reload(choice("field", "Field", v.field, options_of(settable))));
        out.push(value_field("value", "To", of, v.value));
        summary = labelled(fields, v.field);
    } else if kind == "notify" {
        label = "Tell someone";
        out.push(reload(choice("to", "Whom", v.to, [
            option("role", "Everyone with a role"), option("field", "The person in a field of the record"),
            option("me", "Me"),
        ])));
        if v.to == "role" { out.push(choice("role", "Role", v.role, options_of(roles))); }
        if v.to == "field" { out.push(choice("userfield", "Field", v.userfield, options_of(fields))); }
        out.push(field("title", "Title", "text", or_empty(v.title)));
        out.push(field("body", "Message", "longtext", or_empty(v.body)));
        if v.to == "me" { summary = "Me"; }
    } else if kind == "assign" {
        label = "Assign to a role";
        out.push(choice("field", "Field", v.field, options_of(settable)));
        out.push(choice("role", "Role", v.role, options_of(roles)));
        out.push(choice("strategy", "Choose", v.strategy, [
            option("round_robin", "In turn"), option("least_loaded", "The least busy"),
        ]));
    } else if kind == "call" {
        label = "Run an action";
        let actions = if source == () { [] } else { source.actions };
        let f = reload(choice("action", "Action", v.action, options_of(actions)));
        if actions.len() == 0 { f.help = "This kind of record has no actions"; }
        out.push(f);
        let action = named(actions, v.action);
        if action != () {
            summary = action.name;
            for name in properties(action).keys() {
                out.push(input_field(name, properties(action)[name], v["with." + name]));
            }
        }
    }
    let rank = if kind == "condition" { 1 } else { 2 };
    #{ id: id, kind: kind, label: label, summary: summary, rank: rank, fixed: false, fields: out }
}

private fn properties(action) {
    let input = action.input;
    if type_of(input) == "map" && "properties" in input { input.properties } else { #{} }
}

private fn flow_of(chain, told, fixed_model, title, read_only, notice) {
    let head = chain[0];
    let source = source_of(told, or_empty(head.values.model));
    let out = [trigger_node(head.values, told, source, fixed_model)];
    for (step, at) in chain {
        if at > 0 { out.push(step_node(step.id, step.kind, step.values, source)); }
    }
    #{ title: title, read_only: read_only, notice: notice, nodes: out, palette: if read_only { [] } else { kinds() } }
}

private fn actor_id() {
    let actor = context::get().actor;
    or_empty(actor.id)
}

// What the screen shows of a saved definition, as a chain; `()` when it holds anything the screen cannot show.
private fn to_chain(row, source) {
    if source == () { return (); }
    let body = row.body;
    for key in body.keys() {
        if !["name", "label", "on", "when", "do"].contains(key) { return (); }
    }
    let v = #{ label: if "label" in body { body.label } else { row.name }, model: row.plugin + "." + row.model,
        everywhere: row.scope == () };
    let on = body.on;
    if on.keys().len() != 1 { return (); }
    if on.create == true { v.on = "created"; }
    else if on.update == true { v.on = "changed"; v.fields = []; }
    else if type_of(on.update) == "map" { v.on = "changed"; v.fields = on.update.fields; }
    else if type_of(on.schedule) == "map" {
        let every = on.schedule.every;
        let cron = on.schedule.cron;
        if every != () {
            let unit = every.sub_string(every.len() - 1, 1);
            let count = every.sub_string(0, every.len() - 1);
            if (unit != "m" && unit != "h") || !digits(count) { return (); }
            v.on = "every"; v.count = count; v.unit = unit;
        } else {
            let p = cron.split(" ");
            if p.len() != 5 || !digits(p[0]) || !digits(p[1]) || p[2] != "*" || p[3] != "*" { return (); }
            v.time = two(p[1]) + ":" + two(p[0]);
            if p[4] == "*" { v.on = "daily"; }
            else if days().map(|d| d.value).contains(p[4]) { v.on = "weekly"; v.day = p[4]; }
            else { return (); }
        }
    } else { return (); }

    let chain = [#{ id: "t", kind: "trigger", values: v }];
    let next = 1;
    let when = if "when" in body && body.when != () { body.when } else { #{} };
    for name in when.keys() {
        if named(source.fields, name) == () { return (); }
        let test = when[name];
        if type_of(test) != "map" { test = #{ eq: test }; }
        for op in test.keys() {
            let value = test[op];
            if type_of(value) == "map" || type_of(value) == "array" { return (); }
            let shown = op;
            if op == "null" { shown = if value == true { "empty" } else { "filled" }; value = (); }
            else if !["eq", "ne", "gt", "gte", "lt", "lte"].contains(op) || value == () { return (); }
            chain.push(#{ id: "n" + next, kind: "condition", values: #{ field: name, op: shown, value: kept(value) } });
            next += 1;
        }
    }

    for action in body["do"] {
        let kind = "";
        let values = #{};
        if "set" in action {
            for name in action.set.keys() {
                let value = action.set[name];
                if named(source.fields, name) == () || !plain(value) { return (); }
                chain.push(#{ id: "n" + next, kind: "set", values: #{ field: name, value: kept(value) } });
                next += 1;
            }
            continue;
        } else if "notify" in action {
            let n = action.notify;
            let to = n.to;
            if type_of(to) == "array" { if to.len() != 1 { return (); } to = to[0]; }
            if "link" in n && n.link != () { return (); }
            kind = "notify";
            values = #{ title: n.title, body: n.body };
            if to.starts_with("role:") { values.to = "role"; values.role = to.sub_string(5); }
            else if to.starts_with("$record.") { values.to = "field"; values.userfield = to.sub_string(8); }
            else if to == "user:" + actor_id() { values.to = "me"; }
            else { return (); }
        } else if "assign" in action {
            let a = action.assign;
            if !a.from.starts_with("role:") { return (); }
            kind = "assign";
            values = #{ field: a.field, role: a.from.sub_string(5), strategy: a.strategy };
        } else if "call" in action {
            let found = named(source.actions, action["call"]);
            if found == () { return (); }
            kind = "call";
            values = #{ action: action["call"] };
            let given = if "with" in action && action["with"] != () { action["with"] } else { #{} };
            for name in given.keys() {
                let value = given[name];
                if !(name in properties(found)) || !plain(value) { return (); }
                values["with." + name] = kept(value);
            }
        } else { return (); }
        chain.push(#{ id: "n" + next, kind: kind, values: values });
        next += 1;
    }
    chain
}

// A value the form can hold: nothing empty, which saving would ask to be filled, and nothing nested.
private fn plain(value) { !blank(value) && type_of(value) != "map" && type_of(value) != "array" }

private fn kept(value) {
    if value == () || type_of(value) == "bool" { value } else { value.to_string() }
}

private fn digits(text) {
    if text == "" { return false; }
    for ch in text.chars() { if ch < '0' || ch > '9' { return false; } }
    true
}

private fn two(text) { if text.len() < 2 { "0" + text } else { text } }

// The typed text as the field's type; `()` when it is not one. A `$…` value is filled in when the automation runs.
private fn typed(type, value) {
    if type_of(value) != "string" || value.starts_with("$") { return value; }
    if type == "int" || type == "integer" { try { return value.parse_int(); } catch { return (); } }
    if type == "float" || type == "number" { try { return value.parse_float(); } catch { return (); } }
    if type == "decimal" { try { value.parse_float(); } catch { return (); } }
    if type == "bool" { return if value == "true" { true } else if value == "false" { false } else { () }; }
    value
}

// Called as `errors.problem(..)`: Rhai copies what is passed to a function, but `this` is the list itself.
private fn problem(id, message) { this.push(#{ node: id, message: message }); }

// The kernel's schedule for the trigger step, or what is missing from it.
private fn schedule_of(v) {
    if v.on == "every" {
        let count = or_empty(v.count).to_string();
        if !digits(count) || count.parse_int() < 1 || blank(v.unit) {
            return #{ error: "Say how often, such as 5 minutes." };
        }
        return #{ schedule: #{ every: count + v.unit } };
    }
    let p = or_empty(v.time).split(":");
    if p.len() != 2 || !digits(p[0]) || !digits(p[1]) || p[0].parse_int() > 23 || p[1].parse_int() > 59 {
        return #{ error: "Give the time as hours and minutes, such as 08:30." };
    }
    let day = "*";
    if v.on == "weekly" {
        if blank(v.day) { return #{ error: "Choose the day." }; }
        day = v.day;
    }
    #{ schedule: #{ cron: "" + p[1].parse_int() + " " + p[0].parse_int() + " * * " + day } }
}

// What `automation::save` takes but for the name, and the problems, each on the step it is of.
private fn to_definition(chain, source) {
    let errors = [];
    let v = chain[0].values;
    if blank(v.label) { errors.problem("t", "Give it a name."); }
    if source == () {
        errors.problem("t", "Choose what kind of record it is for.");
        return #{ errors: errors };
    }
    let on = #{};
    if v.on == "created" { on.create = true; }
    else if v.on == "changed" {
        on.update = if v.fields == () || v.fields.len() == 0 { true } else { #{ fields: v.fields } };
    } else if v.on == "every" || v.on == "daily" || v.on == "weekly" {
        let made = schedule_of(v);
        if "error" in made { errors.problem("t", made.error); } else { on.schedule = made.schedule; }
    }
    else { errors.problem("t", "Choose when it happens."); }

    let when = #{};
    let actions = [];
    for (step, at) in chain {
        if at == 0 { continue; }
        let id = step.id;
        let s = step.values;
        if step.kind == "condition" {
            let of = named(source.fields, s.field);
            if of == () || blank(s.op) { errors.problem(id, "Choose a field and how to compare it."); continue; }
            let op = s.op;
            let value = s.value;
            if op == "empty" || op == "filled" { value = op == "empty"; op = "null"; }
            else {
                if of.type == "bool" { value = value == true; }
                if blank(value) { errors.problem(id, "Give a value to compare with."); continue; }
                value = typed(of.type, value);
                if value == () { errors.problem(id, "That is not a value of " + of.label + "."); continue; }
            }
            let tests = if s.field in when { when[s.field] } else { #{} };
            if op in tests { errors.problem(id, "That condition is already there."); continue; }
            tests[op] = value;
            when[s.field] = tests;
        } else if step.kind == "set" {
            let of = named(source.fields, s.field);
            if of == () { errors.problem(id, "Choose the field to set."); continue; }
            let value = if of.type == "bool" { s.value == true } else { s.value };
            if blank(value) { errors.problem(id, "Give the value to set."); continue; }
            value = typed(of.type, value);
            if value == () { errors.problem(id, "That is not a value of " + of.label + "."); continue; }
            let set = #{};
            set[s.field] = value;
            actions.push(#{ set: set });
        } else if step.kind == "notify" {
            let to = "";
            if s.to == "me" { to = "user:" + actor_id(); }
            else if s.to == "role" && !blank(s.role) { to = "role:" + s.role; }
            else if s.to == "field" && !blank(s.userfield) { to = "$record." + s.userfield; }
            if to == "" { errors.problem(id, "Choose whom to tell."); }
            if blank(s.title) || blank(s.body) { errors.problem(id, "Write a title and a message."); }
            actions.push(#{ notify: #{ to: to, title: or_empty(s.title), body: or_empty(s.body) } });
        } else if step.kind == "assign" {
            if blank(s.field) || blank(s.role) || blank(s.strategy) {
                errors.problem(id, "Choose the field, the role and how to choose."); continue;
            }
            actions.push(#{ assign: #{ field: s.field, from: "role:" + s.role, strategy: s.strategy } });
        } else if step.kind == "call" {
            let action = named(source.actions, s.action);
            if action == () { errors.problem(id, "Choose the action."); continue; }
            let given = #{};
            let input = action.input;
            let required = if type_of(input) == "map" && "required" in input { input.required } else { [] };
            for name in properties(action).keys() {
                let p = properties(action)[name];
                let value = s["with." + name];
                if p.type == "boolean" { given[name] = value == true; continue; }
                if blank(value) {
                    if required.contains(name) { errors.problem(id, "Give " + name + "."); }
                    continue;
                }
                value = typed(p.type, value);
                if value == () { errors.problem(id, "That is not a value of " + name + "."); continue; }
                given[name] = value;
            }
            actions.push(#{ "call": action.name, "with": given });
        }
    }
    if actions.len() == 0 { errors.problem("t", "Add a step: something to do."); }

    let payload = #{ plugin: source.plugin, model: source.model, label: or_empty(v.label), on: on, "do": actions };
    if when.keys().len() > 0 { payload.when = when; }
    if v.everywhere == true && source.scoped { payload.everywhere = true; }
    #{ payload: payload, errors: errors }
}

private fn saved_one(id) {
    for row in automation::list() {
        if row.plugin + "." + row.name == id { return row; }
    }
    ()
}

// The saved automation an address names, and why it cannot be changed here (or `()`).
private fn opened(id, told) {
    let row = saved_one(id);
    if row == () { fail("there is no such automation"); }
    let chain = to_chain(row, source_of(told, row.plugin + "." + row.model));
    let why = if row.creator == () { "It comes with a plugin, so it can only be read here." }
        else if chain == () { "It uses parts this editor cannot show, so it can only be read here." }
        else { () };
    #{ row: row, chain: chain, why: why }
}

fn editor_flow(input) {
    let told = automation::sources(#{});
    let id = or_empty(input.id);
    let fixed_model = ();
    let title = "New automation";
    let chain = ();
    if id != "new" {
        let found = opened(id, told);
        fixed_model = found.row.plugin + "." + found.row.model;
        title = if "label" in found.row.body { found.row.body.label } else { found.row.name };
        if found.why != () {
            let values = #{ label: title, model: fixed_model };
            let shown = if found.chain == () { [#{ id: "t", kind: "trigger", values: values }] } else { found.chain };
            return flow_of(shown, told, fixed_model, title, true, found.why);
        }
        chain = found.chain;
    }
    if "chain" in input && input.chain != () { chain = input.chain.nodes; }
    if chain == () { chain = [#{ id: "t", kind: "trigger", values: #{ on: "created" } }]; }
    if "add" in input && !blank(input.add) {
        let next = 1;
        while named(chain.map(|n| #{ name: n.id }), "n" + next) != () { next += 1; }
        chain.push(#{ id: "n" + next, kind: input.add, values: #{} });
    }
    flow_of(chain, told, fixed_model, title, false, "")
}

// The payload for a chain, or the problems with it.
private fn payload_of(input) {
    let told = automation::sources(#{});
    let chain = input.chain.nodes;
    let id = or_empty(input.id);
    let name = "";
    let model = or_empty(chain[0].values.model);
    if id != "new" {
        let found = opened(id, told);
        if found.why != () { return #{ errors: [#{ node: (), message: found.why }] }; }
        name = found.row.name;
        model = found.row.plugin + "." + found.row.model;
    }
    let made = to_definition(chain, source_of(told, model));
    if made.errors.len() > 0 { return made; }
    made.payload.name = if name == "" { new_name(made.payload.label) } else { name };
    made
}

// The name the kernel goes by: the label as a word, made unlike the others by the time.
private fn new_name(label) {
    let word = "";
    for ch in label.to_lower().chars() {
        if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') { word += ch; }
        else if word != "" && !word.ends_with("_") { word += "_"; }
    }
    if word == "" || word.sub_string(0, 1) < "a" { word = "a_" + word; }
    let stamp = "";
    for ch in context::get().now.chars() { if ch >= '0' && ch <= '9' { stamp += ch; } }
    word.sub_string(0, 30) + "_" + stamp.sub_string(8, 10)
}

fn save_flow(input) {
    let made = payload_of(input);
    if made.errors.len() > 0 { return #{ errors: made.errors }; }
    try { automation::save(made.payload); }
    catch (error) { return #{ errors: [#{ node: (), message: error.to_string() }] }; }
    #{ message: "Saved.", redirect: "/base/automation" }
}

private fn said(action) {
    if "refused" in action { return "it would not be allowed: " + action.refused; }
    let would = action.would;
    if action.kind == "set" {
        let parts = [];
        for key in would.keys() { parts.push(key + " to " + would[key]); }
        let text = "would set ";
        for (part, at) in parts { text += (if at > 0 { ", " } else { "" }) + part; }
        return text;
    }
    if action.kind == "notify" {
        let n = would.to.len();
        return "would tell " + n + (if n == 1 { " person: " } else { " people: " }) + would.title;
    }
    if action.kind == "call" { return "would run " + would.action; }
    "would assign " + would.field + " to " + would.from_role
}

fn test_flow(input) {
    let made = payload_of(input);
    if made.errors.len() > 0 { return #{ errors: made.errors }; }
    let told = [];
    try { told = automation::simulate(#{ draft: made.payload, limit: 20 }); }
    catch (error) { return #{ errors: [#{ node: (), message: error.to_string() }] }; }
    // One line for each thing that would happen, with how many records it would happen to.
    let lines = [];
    let counts = #{};
    let matched = 0;
    for found in told {
        if !found.matches { continue; }
        matched += 1;
        for action in found.actions {
            let line = said(action);
            if line in counts { counts[line] += 1; } else { counts[line] = 1; lines.push(line); }
        }
    }
    let report = if matched == 0 { ["No record matches the conditions right now."] }
        else { [if matched == 1 { "1 record matches." } else { "" + matched + " records match (of 20 tried)." }] };
    for line in lines { report.push(if counts[line] == matched { line } else { line + " (" + counts[line] + ")" }); }
    #{ report: report }
}

// The words for when a saved one happens, as the editor would say them.
private fn when_of(row, source) {
    let chain = to_chain(row, source);
    if chain != () { when_text(chain[0].values) }
    else if row.creator == () { "Set up by a plugin" }
    else { "More than this editor shows" }
}

private fn label_of(row) { if "label" in row.body { row.body.label } else { row.name } }

fn list_automations(input) {
    let saved = automation::list();
    if saved.len() == 0 { return []; }
    // Only their plugins: asking about all of them takes longer.
    let told = automation::sources(#{ plugins: saved.map(|row| row.plugin) });
    let me = actor_id();
    saved.map(|row| {
        let model = row.plugin + "." + row.model;
        let source = source_of(told, model);
        #{
            id: row.plugin + "." + row.name,
            label: label_of(row),
            model: if source == () { model } else { source.label },
            when: when_of(row, source),
            enabled: row.enabled != false,
            by: if row.creator == () { "A plugin" } else if row.creator == me { "You" } else { "Someone else" },
        }
    })
}

fn switch_automation(input) {
    let row = saved_one(input.id);
    if row == () { fail("there is no such automation"); }
    let which = #{ plugin: row.plugin, name: row.name };
    if row.enabled == false { automation::enable(which); } else { automation::disable(which); }
    #{ ok: true }
}

fn remove_automation(input) {
    let row = saved_one(input.id);
    if row == () { fail("there is no such automation"); }
    automation::delete(#{ plugin: row.plugin, name: row.name });
    #{ ok: true }
}

fn history(input) {
    let labels = #{};
    for row in automation::list() { labels[row.plugin + "." + row.name] = label_of(row); }
    automation::runs(#{ limit: 200 }).map(|run| {
        let id = run.plugin + "." + run.name;
        #{
            id: run.id,
            label: if id in labels { labels[id] } else { id },
            outcome: run.outcome,
            error: or_empty(run.error),
            when: run.queued_at,
        }
    })
}

fn retry_run(input) {
    automation::retry(#{ run: input.id });
    #{ ok: true }
}
