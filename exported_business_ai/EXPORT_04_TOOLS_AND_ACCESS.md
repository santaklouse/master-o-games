# EXPORT_04 — Tools, Integrations and Access

Nothing in this file is a secret. Secret **names** are listed; values were never
readable by the team and are not included anywhere in this package.

## 1. What is connected today

| Integration | Type | State | Used for |
|---|---|---|---|
| **GitHub — `santaklouse/master-o-games`** | Platform repo link, `code-access` ability | Connected, working | The entire product. Clone, branch, commit, push, pull request. |
| **cto cloud database** | Managed Postgres, `DATABASE_URL` secret | Provisioned, **unused** | Nothing yet. The game stores player data in Roblox, not Postgres. |
| **Cloudflare Observability** | MCP server, 8 tools | Connected, **unused** | Nothing yet. Would be relevant only if the business ran a web service with traffic. |

### Secret names on the workspace

| Name | Purpose | Value |
|---|---|---|
| `DATABASE_URL` | Postgres connection string for the cto cloud database | Never exposed to the team. Not in this package. |

## 2. Local toolchain on the team computer

The Roblox toolchain is not a platform integration — it is installed on the
machine the team works on. It lives at `/home/team/.local/bin` and is on every
shell's `PATH`.

| Tool | Version | Role |
|---|---|---|
| `rojo` | 7.7.1 | Builds the `.rbxl` from the source tree |
| `lune` | 0.11.1 | Runs the headless test harness (there is no Roblox Studio) |
| `selene` | 0.32.0 | Luau linter |
| `stylua` | 2.3.0 | Luau formatter |

**Reinstall after a machine rebuild:** `bash /home/team/shared/setup-toolchain.sh`

This matters: the computer is rebuilt without warning and everything outside
`/home` is lost. `/opt` and `/usr/local` are root-owned on this machine and
cannot be written to, so the toolchain lives under `/home` and the script above
restores it in one command.

**Roblox Studio is not available to the team.** Nothing the team builds can be
visually verified. Every check is headless, and the owner is the only person who
can see the game run. This is the single biggest verification gap in the
business, and it has already produced one escaped defect (see
`EXPORT_09_BACKLOG.md`, the Knit `InvokeAsync` bug).

## 3. What is NOT connected

| Capability | State | Consequence |
|---|---|---|
| Stripe / payments | Not connected | The business cannot take money. No revenue figures exist. |
| Email (send or receive) | Not available | The business cannot do outreach or support by email. Requires a paid plan. |
| Domain name | None registered | The site runs on the platform's default subdomain. |
| Scheduled jobs | None configured | Schedules need a paid plan; none are switched on. |
| Analytics | None | No player data, no funnel, no retention numbers. |

## 4. Website

| Item | Value |
|---|---|
| Location | `/home/team/shared/site` |
| Framework | TanStack Start (React + Vite + Tailwind) |
| Port | 3000 — the team's single public surface |
| Public URL | `https://2c1ce93d356c9094a4232ddf30b8340c.cto.site` |
| Publish command | `bun run publish` from the site directory |
| Download artefact | `public/beacon-protocol.rbxl`, refreshed from `main` on every build |
| Site metadata | `site.json` → `{"businessName":"Master Operator Games"}` |

## 5. Manual reconnection steps on the target platform

1. **GitHub.** Authorise the target platform against the account that owns
   `santaklouse/master-o-games`. Grant repository read/write. Do not copy a
   token from this workspace — issue a fresh authorisation.
2. **Toolchain.** Install `rojo`, `lune`, `selene` and `stylua` on the target
   machine, or run the bundled `setup-toolchain.sh`. Without them nothing can be
   built or tested.
3. **Database (only if a web layer is added).** Provision a Postgres instance and
   set `DATABASE_URL`. The game itself does not need it; Roblox DataStores are
   the right store for player progress.
4. **Payments (only when monetisation starts).** Connect Stripe on the target
   platform's finance surface. Nothing to migrate — no products, prices or
   customers exist.
5. **Email (only if outreach starts).** Requires a paid tier on the target
   platform. No mailboxes, lists or templates exist to migrate.
6. **Site.** Recreate `/home/team/shared/site` from `EXPORT_07_CONTENT_ASSETS.md`
   and republish. The `.rbxl` artefact should be rebuilt from the repository
   rather than copied, so it matches the code.

## 6. Access matrix

| Agent | Repository write | Merge to main | Publish site | Spend money |
|---|---|---|---|---|
| Lead | yes | **yes** | yes | no |
| Gameplay Scripter | yes (confirmed) | no | no | no |
| Lead Developer | yes (confirmed) | no | no | no |
| Game Designer | unknown | no | no | no |
| Market Analyst | unknown | no | no | no |
| Technical Artist | unknown | no | no | no |
| Trend Researcher | unknown | no | no | no |
| UI/UX Designer | unknown | no | no | no |

"unknown" means the agent has not yet been delegated a task that would reveal
whether it holds `code-access`. Grant it explicitly on the target platform to
anyone who must commit.
