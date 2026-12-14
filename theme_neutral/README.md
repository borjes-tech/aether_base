# Neutral theme

A calm neutral look: soft surfaces, one restrained indigo and Noto Sans. It is the style used before Carbon became the default, and it ships built in (`is_builtin = true`) as the plain fallback for the other themes.

- **Kind:** theme (`[plugin.meta] kind = "theme"`, workspace `base`). No capabilities, no dependencies.
- **Name in settings:** `neutral` ("Neutral").

## Files

| File | What it holds |
|---|---|
| `plugin.toml` | the plugin manifest (`[theme]`, `tokens_file = "theme.json"`) |
| `theme.json` | colour tokens (light and dark), fonts, shape, type and density. It is the plugin's only file besides the manifest |

See `ae_themes/` for the full set of themes and the "Theme breaking points" page in the aether docs (`docs/architecture/theme_gaps.md`) for the engine features a theme can use.
