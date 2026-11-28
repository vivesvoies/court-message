# Court-message

Mediation teams text the people they help: appointment reminders, workshop invitations, follow-ups. Many of those people have no other reliable channel. A lost SMS is a missed appointment; a duplicate, or a message from the wrong team, breaks trust in a public service. Reliability comes first; right after it, the app should feel calm and obvious to busy agents.

## Commands

- Tests: `bin/rails test`, one file: `bin/rails test test/models/team_test.rb`. CI also runs `bin/rails test:system`, `bundle exec rubocop`, `bundle exec brakeman -q`, `bundle exec bundler-audit check`.
- Gateway daemon (Python, no gammu or modem needed): `python3 -m unittest discover -s gateway`, in a venv with `requests`.
- `bin/rails db:migrate` must leave `db/schema.rb` matching the migrations (CI checks it). Models are annotated on migrate: commit those comment changes.
- Don't commit the `arm64-darwin` platform lines `bundle install` adds to `Gemfile.lock` on macOS.

## Reliability rules

- **Never lose a message, never send one twice.** Every change on the send or receive path must state what happens on:
  - a crash between two steps;
  - a timeout;
  - a retry;
  - a duplicate or late callback;
  - two clicks at once.

  The tools: row locks (`with_lock`), idempotent acks, the gateway's journal, `SKIP LOCKED` claims.
- **Make every failure visible.** A new failure mode needs a status the agent understands, a code kept for support, and a `SmsGatewayHealthService` check if it can happen silently. Silence is the worst outcome: an inbound outage at a provider once went unnoticed for weeks.
- **Never drop data quietly.** An inbound SMS we can't attach to a contact is a known gap, so don't add more.
- **Carriers filter bursts of identical text.** Anything that sends on its own (batches, scheduled sends) has to be paced. Accented text is sent as UCS-2, at 67 characters per segment.
- **Production holds real people's conversations.**
  - Read-only queries are fine: `scalingo run`, or `--detached` with the script base64-encoded when `--file` fails.
  - Writes, deploys, Pi changes and test SMS need the operator's explicit go.
  - Test SMS go only to our own lines, never to contacts.

## Product and copy

- The interface is French and addresses users as « vous ». Use typographic punctuation (’ « » …) and plain words: no status codes, no jargon.
- An error message says what happened and what to do next.
- Agents work on shared office PCs and phones, often between two appointments. Prefer fewer clicks, instant Turbo feedback, and states that never lie.

## Changes and review

- **One concern per branch and PR.** Changes to the gateway daemon ship separately: they deploy to the Pi with `gateway/install.sh`, not with the app.
- **Commits** are atomic, one line, in English, describing the behaviour change ("Keep the reason Vonage gives…"). No co-author lines, no signing. Code identifiers (variables, methods, classes) are in English too.
- **PRs:** title and description in French.
  - At the top, the human operator's own description, verbatim. Ask them for it. You may suggest passages they wrote in the conversation, but they review them before anything is posted.
  - Below it, your summary inside `<details><summary>🤖</summary>…</details>`. No "test plan" section.
  - Never post to GitHub (PRs, comments, reviews) without the operator's go.
- **Before calling a change done:**
  - run the tests you touched, then the full suite and rubocop, and show the output;
  - for each new guard or check, confirm a test fails when you remove it;
  - for UI, look at the page in a browser.
- **Review in a fresh subagent** that gets the diff, not your reasoning. Check:
  - failure modes and idempotency (the list above);
  - authorization, in `ability.rb` and in the controller;
  - query counts (some tests assert them);
  - migrations that are safe on production data;
  - time zones (Europe/Paris);
  - phone numbers in E.164 (`phony_normalize`);
  - the French copy.

  Skip style nits that rubocop already covers.
- **System tests** are slow and race-prone. Cover behaviour with model and controller tests first, and add a system test only for what needs a browser.
