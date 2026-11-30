# Keeping the two apps in step

Vestitel is one product on two platforms: this repo is the **macOS** app, the **Android** app lives in `../android` (its own repo). A feature built in one is owed to the other wherever it makes sense there. The owner asked for this on 2026-11-26: "each feature built is synced to the other app (where it is applicable, of course)".

Each repo keeps a ledger, `docs/parity.md`: what was built here that the other app may need, and what was ported here from there. The two ledgers together are the state of parity. **A session only ever edits its own repo's ledger.** Reading the sibling repo is always fine; editing, building or running it from here is not (the owner's global wrong-project rule), unless the owner says so for the task at hand.

## When you build something here

A feature, a user-visible behaviour change, or a fix to logic both apps share (the inbox state machine, grouping, sync merge rules, parsing) gets an entry under "Built here" in `docs/parity.md` in the same change that ships it:

- a stable **id** (a short slug, e.g. `peer-sync-outside-endpoints`); the other repo refers to it by this
- what it does, in a sentence or two, as the user sees it
- where it lives: files, tests, and the spec if there is one
- **for the Android app**: `applies`, or `does not apply` with the reason (a platform that has no such thing, a deliberate difference the owner chose)
- anything the port must not get wrong (a rule that exists because of a bug, a constraint from this repo's CLAUDE.md)

Then tell the owner, in the summary of the work, which entries are now waiting for the Android app. Do not port them from this session.

Decide "applies" by what the feature is for, not how it is built: keyboard triage does not apply to a phone, but "every clear can be undone" does apply to a Mac even though the phone does it with a swipe and a bar. When unsure, write `applies` and say what is unclear; the session in the other repo decides with the code in front of it.

## When you start work here, and before every release

Read `../android/docs/parity.md`. An entry under its "Built here" that applies to this platform and has no line under "Ported here" in *this* repo's ledger is **pending**.

- Starting feature work: list what is pending to the owner in a line or two, and port the ones that touch what you are about to work on. The rest can wait, but say that they are waiting.
- Asked to port, or to "sync the apps": port every pending entry, oldest first.
- Before a release ("push-release"): list what is pending. Port it first unless the owner says to release without it; if so, name the missing items in the release notes when users would notice (a sync feature the other app already speaks).

Porting means the same behaviour and the same rules, in this platform's idiom, with the tests brought over. The sibling's code and its CLAUDE.md are the reference; a comment there that explains why a rule exists comes across with the rule. When it is done, add a line under "Ported here" in this repo's ledger: the id, the version it shipped in, and any deliberate difference.

If an entry turns out not to apply here after all, record that under "Ported here" as `not ported` with the reason, so it stops showing up as pending.

## Things both apps share

Some things are one contract with two implementations: the sync document and its merge rules, the peer sync protocol (`docs/peer-sync.md` in the Android repo), the local event format (`docs/local-sources.md` in the Mac repo), the settings export. For these:

- The written contract changes first, in the repo that holds it, and the change is additive whenever it can be (a new optional field that older versions ignore). A change that older versions cannot ignore is a new protocol or format version, and is said so in the ledger entry and in both apps' release notes.
- The entry in the ledger says which versions of each app can talk to each other.
- A change is not finished until the other app's test for it exists: a fixture written by one app and read by the other, or shared test vectors.

## What does not need an entry

Refactors, build and tooling changes, and fixes to things only this platform has. If a fix here reveals a bug the other app probably shares (a merge rule, a grouping rule, a parser case), that does need an entry: it applies.
