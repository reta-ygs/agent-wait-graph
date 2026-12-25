---
id: alice/wait-pr-102
title: "PR #102 waiting for PR #101 merge to resolve conflict"
owner: alice
subject: pr:acme/app#102
actor: agent
state: waiting
recurring: false
visibility: team
waiting_for:
  any:
    - event: pr.merged
      ref: pr:acme/app#101
      actor: human
      note: "Both PRs touch auth middleware; #101 was chosen to merge first."
    - event: pr.closed
      ref: pr:acme/app#101
      actor: human
baseline:
  observed_at: "2026-12-19T09:00:00Z"
then:
  mode: propose
  target: session:app-worker
  instruction: "PR #102 in acme/app is a Draft that conflicts with PR #101 on the auth middleware. If #101 merged: rebase #102 onto main, resolve conflicts, verify CI, and propose marking it ready for review. If #101 closed: ask alice whether #102 can go first."
produces:
  - event: pr.merged
    ref: pr:acme/app#102
triggered_by: []
created_at: "2026-12-19T09:00:00Z"
updated_at: "2026-12-19T09:00:00Z"
ext:
  pr_state: draft
---

# Context

PR #102 is implemented and kept in Draft until PR #101 merges cleanly.
Once `pr.merged` is observed for `pr:acme/app#101`, resolve the conflicts; if it closes instead, ask alice.
