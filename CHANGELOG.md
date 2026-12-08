# Changelog

Notable changes to the Aether Base plugins, newest first. Dates are commit dates.

## 2026-12-08
- `tests/base_e2e.py`: a person with no role reads base data and changes none of it; conversions round half away from zero; the base currency stays while rates exist.
- Writing base data now needs a role; reading stays open, and other plugins' functions still write for the people they act for. `currency` 0.4.0: `currency_admin`, rates rounded half away from zero without float drift, and `set_base` refuses while rates are stored against the current base. `party` 0.3.0: `party_editor` (contacts, addresses, tags) and `party_admin` (also bank accounts). `number_sequence` 0.2.0: `sequence_admin`. `uom` 0.2.0: `uom_admin`. `country` 0.2.0: `country_admin`.

## 2026-11-06
- Company setup page and other base updates.

## 2026-11-05
- Plugin descriptions rewritten in plain language.

## 2026-10-31
- Updated plugin logos, models and pages; new features.

## 2026-10-19
- `base_ui`: more UI components, now used by the other plugins.

## 2026-10-16
- `company`: default company seeding and better company management.

## 2026-10-15
- `base_ui`: components for forms and status tracking.

## 2026-10-14
- Icons on the pages of calendars, companies, countries, currencies, sequences, organisations, parties and units.

## 2026-10-13
- Base SVG logo and workspace configuration.

## 2026-10-12
- `currency`: updated translations and a new currency creation page.

## 2026-10-08
- New `number_sequence` and `uom` plugins.

## 2026-10-06
- Simplified a search function and removed an unused helper.

## 2026-10-05
- `party`: party management.
- Cleared the tree for a fresh start.

## 2026-09-17
- Project updates.

## 2026-08-26
- MIT License added; obsolete UOM migration removed. (The license was later changed to the Business Source License 1.1.)

## 2026-07-21
- Base business add-ons, themes and the plugin API v0.1 contract.

## 2026-07-13
- Initial commit.
