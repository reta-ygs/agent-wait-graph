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
  event: pr.merged
  ref: pr:acme/app#101
  actor: human
  note: "Both PRs touch auth middleware; #101 was chosen to merge first."
then:
  mode: propose
  instruction: "Rebase PR #102 onto main, resolve conflicts, verify CI, and propose marking the PR ready for review."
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
Once `pr.merged` is observed for `pr:acme/app#101`, trigger conflict resolution.
