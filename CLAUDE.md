# HomeSchool Hub

Rails 8.1 homeschooling app for UK families. Parents plan a school year for their children, and learners work through Oak National Academy lessons inside the app. Oak content is under the Open Government Licence, so keep the OGL attribution (`shared/_ogl_footer`).

## Stack

- Ruby 4.0.1 (pinned in `mise.toml` / `.ruby-version`), Rails 8.1, SQLite (`storage/*.sqlite3`)
- Hotwire (Turbo + Stimulus) via importmap, so there is no Node build step. Tailwind 4 via `tailwindcss-rails`; source is `app/assets/tailwind/application.css`
- Devise auth (custom `Users::SessionsController` / `RegistrationsController`)
- Solid Queue / Cache / Cable; Kamal deploy to DigitalOcean (`config/deploy.yml`, `docs/plan/DEPLOYMENT_KAMAL.md`)
- Email goes through the Brevo HTTPS API (`lib/brevo_mail_delivery.rb`) because SMTP ports are blocked on the droplet

## Commands

```bash
bin/dev                          # server + tailwind watch (Procfile.dev)
bin/rails test                   # unit + integration
bin/rails test:all               # also runs system/accessibility tests (headless Chrome)
bin/rails test test/models/curriculum_school_day_test.rb:42   # single test
bin/rubocop                      # rubocop-rails-omakase style
bin/ci                           # rubocop + bundler-audit + importmap audit + brakeman
bin/rails curriculum:oak_sync    # import + hydrate lessons from Oak (needs OAK_API_TOKEN)
```

Run `bin/rails tailwindcss:build` before system tests if CSS has changed. CI (`.github/workflows/ci.yml`) runs brakeman, bundler-audit, importmap audit, rubocop and `test:all`.

## Domain

- **User** has a `role` of `parent` or `learner`. Learner users link to a parent via `parent_id` (`children`) and join through **Invitation** (`Invitations::AcceptInvite`).
- **Learner** is a per-parent year-group profile (`year_group_key` such as `year_7`). The parent's `active_learner` decides which one they are viewing.
- **Lesson** has a `content_mode` of `oak_hub` (rendered in-app from the Oak API), `legacy_iframe`, or `practice` (internal music practice). Hub sections are listed in `Lesson::HUB_SECTION_KEYS`.
- Progress: `LessonCompletion`, `LessonSectionView`, `LessonQuizResponse`, `LessonTimeLog`. Gamification (badges, streaks) is in `app/services/gamification/`.
- Planning: `UnitMonthPlan` spreads units across the year (`Curriculum::SpreadUnits`). `WeekLessonSlot` holds weekly timetable overrides and swaps.
- `app/models/curriculum/` holds plain-Ruby calendar logic (`AcademicYear`, `SchoolWeek`, `SchoolDay`, `TimetableClock`, `WeekCalendar`, `YearGroups`). The academic year starts in September.
- `app/services/oak/` contains the API client, importer, lesson hydrator (refreshes data older than 7 days) and quiz scorer. Insights and checkpoint tests also have services there.
- Namespaced areas: `parent/` (dashboard, family, plans, week calendar, checkpoint tests) and `child/` (dashboard, profile).

## Conventions

- **Time zone is London** (`config.time_zone`, plus `TZ=Europe/London` in prod). School-day logic must respect BST/GMT changes. Use `Time.zone` / `Date.current`, never `Date.today` or `Time.now`.
- Put business logic in `app/services/` or the `Curriculum::` POROs, not in controllers or views.
- Start new Ruby files with `# frozen_string_literal: true`. Format arrays as `[ a, b ]`, with the spaces that omakase requires.
- Reuse the shared view partials (`shared/_hub_card`, `_hub_button`, `_hub_page_header`, `_hub_metric`, `_hub_empty_state`) rather than writing new one-off markup.
- **Accessibility is tested.** System tests in `test/system/accessibility/` run axe at WCAG 2.1 AA, which covers contrast, heading order and ARIA. Keep a correct heading hierarchy and give controls labels. Check all theme presets (`ThemeManager::PRESETS`).
- Tests use Minitest with fixtures. System test users come from `test/support/system_test_users.rb`. Add or update tests with every behaviour change.
- Commit messages are full descriptive sentences that explain what changed and why.

## Secrets / env

Use `.env` locally (see `.env.example`): `OAK_API_TOKEN`, `BREVO_API_KEY`, `MAILER_FROM`. Never commit `.env` or `config/master.key`.

## Planning docs

`MASTER_LMS_PLAN.MD`, `build-plan.md`, `docs/plan/*.md` (architecture, design, gamification, deployment; `NEW_DROPLET.md` is the droplet migration runbook).
