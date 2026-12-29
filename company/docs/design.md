# Companies (`company`)

## Purpose

Legal entities that issue documents and keep the books inside an organization. Identity fields (name, tax id, addresses, banks) live on a linked `party` organization; this plugin adds currency, fiscal year start, default flag, and logo. Implemented in Rhai (`main.rhai`).

## Dependencies

- `party`
- `currency`

## Models

| Model | Role |
|---|---|
| `company` | `name`, link to `party`, link to `currency`, fiscal year start month/day, `logo_url`, `is_default`, `is_active` |

## Design

- `create_company` validates fiscal start and currency *before* creating the party, then creates an organization party (`is_customer: false`) and the company row. Name uniqueness among companies.
- The first company (or an explicit `is_default`) becomes the default; `set_default_company` clears other defaults in a transaction. An archived company cannot be default; the default cannot be archived until another is set.
- Updating name/tax/email/phone/website goes through `party.update_party`; currency and fiscal fields stay on `company`.
- `fiscal_year` returns inclusive `{ start, end }` for a date (default company if no id). Fiscal years starting on 29 Feb use 28 Feb in non-leap years; the year ends the day before the next start.
- Several companies per org are allowed; scoping other plugins’ rows by company is their responsibility.
- Every company has every plugin installed in its organization; there is no per-company plugin list. An organization that needs a different set of plugins per company uses separate organizations (Aether Enterprise).

## Functions, commands, events

**Commands:** `create` → `create_company` (args: `name`, optional `currency_code`, `tax_id`, `email`, `phone`, fiscal start)

**Public functions:** `create_company`, `update_company`, `get_company`, `list_companies`, `get_default_company`, `set_default_company`, `archive_company`, `fiscal_year`

**Events:** none

## Roles

none

## Boundaries

Does not own party contact graphs, currencies, holiday calendars, or multi-company document scoping. Branches/sites and accounting charts belong elsewhere. Calendar assignments may target a company id but live in `calendar`.

## Default company (seed)

`seed` (`seed_default_company`, run on install and on upgrade) creates one company named after the
organization when the organization has none, in the base currency when the currency plugin has one. It
does nothing when any company exists, so it is safe to repeat and never replaces a company made by hand.
Legal details (tax number, address, fiscal year) are left for an administrator to complete. The first
company becomes the default one, as `create_company` already does. Run it again with
`aether --command company.seed --org <organization>`.

## Who may work in which company

A member's companies are the `company_user` rows given to them (the **Users** tab of a company, or the
Company access page). Rules, applied by the kernel's company switcher:

- An organization administrator works in every company.
- A member with rows works in those companies only.
- A member with no rows (a newly invited one) works in the **default company** only. The default company's
  Users tab lists them as "default".

Giving a member their first row also gives them the default company, so it is not taken away.
`backfill_access` (run on install and upgrade) gives members who had no rows a row for every company once,
so nobody loses the access they had before this rule; `access_listed` on a company marks it done, and
companies made later carry it from the start.

The default company is made from the organization's name, email, country and currency (set at setup). A person who starts a
business themselves is asked for the country (`[[setup.step]]` in `plugin.toml`); `start_company` gets the answer and sets it with
that country's currency.
The "Set up your company" step appears only while there is no default company, and only to a **Company
manager** (an administrator gives themselves that role to do it). The company it creates becomes the default.

## The `company` scope

The company plugin provides the scope `company.company`. A plugin that declares
`[data] isolation = "company.company"` (the HRMS plugins do) keeps each record to the company it was made in:
the kernel stamps new records with `rule_scope_company_current` (the company the person is working in) and shows a
person only records from `rule_scope_company_allowed` (administrators: every active company; others: the companies
given to them, or the default company) plus records made before the plugin was scoped (they carry no company).
The kernel knows nothing else about companies; both functions are in `main.rhai`.

Limits for now: the kernel's own jobs (schedules) are not scoped, so what they create is visible to every company;
shared settings and numbering counters of a scoped plugin are per company too.

## Public pages of one company

A company may give itself a **portal address** (`portal_slug`: lowercase letters, digits and hyphens, at most 48, one company per
address; set with `update_company`). A plugin's public pages for that company (the helpdesk's customer portal at
`/support/for/<address>`) call the public function `visit_company { code }`. It answers the company's id and name
and sends the rest of the request into that company (kernel command `org::visit_scope`), so the data, the plugins' scope
answers and `context::get().company` are the company's, for the plugins that request calls and the jobs it queues. It
answers nothing for an unknown address, an archived company, or an address two companies claim. A signed-in person is never moved: they work in the company they chose. Jobs need nothing: the kernel runs a job in the company its request was in, and a recurring task once in each company `rule_scope_company_keys` lists (the active ones). `current_company` (public) says which company the request is in, with its portal address so links can be built. The
kernel's three scope questions (`rule_scope_company_current`, `_allowed`, `_default`) are public too, since the kernel
asks them for a visitor, who is served by the default company unless sent elsewhere.

## Importing companies

`company` takes imported files (`import` in its model file): each new row goes through `create_company`, as the
New company form (its party, its database, its owner), and a matched row through `update_company`. The import
also takes the party's `tax_id`, `email`, `phone`, `website` and `currency_code`. A dry run checks a new company
(a free name, the fiscal year start, the currency) without writing it. Undo archives the company
(`archive_company`); the default company cannot be archived, so make another one the default first.
