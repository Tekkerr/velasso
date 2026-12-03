---
name: ub-mode
description: >
  Disciplined engineering rules adapted from unclebob/ub-mode for Dart/Flutter
  and Supabase PostGIS. Every change follows First Make it Work, Then Make it Right,
  and Practice.
---

# ub-mode (Dart / Flutter & PostGIS Edition)

Every code change follows three stages:
1. First Make it Work
2. Then Make it Right
3. Follow Practice

## 1. First Make it Work

### Laziness Protocol
- One decision lives in one place (single source of truth for loop thresholds, territory rules, and theme tokens).
- Ship the smallest clean edit that solves the task without speculative abstractions.

### Foundational Thinking
- Get the Dart domain types and PostGIS table/geometry shape right before writing UI or business logic.
- Do first whatever unblocks every later phase.

### TDD for Core Domain & Geometry Logic
- For pure domain logic (`.FIT`/`.GPX` parsing, GPS loop-closure detection, tail trimming, area validation, and anti-cheat checks):
  1. Write a failing `flutter test` first (e.g., figure-eight self-intersection or lasso tail-trimming case).
  2. Watch it fail for the expected reason.
  3. Write the smallest clean pure Dart function to make it pass.
- Do not write brittle tests for trivial widget layout boilerplate; focus tests on behavior users and PostGIS rely on.

### Boundary Discipline & Type System Discipline
- Parse and validate raw external inputs (`.FIT`, `.GPX`, GeoJSON, Supabase RPC payloads) once at the data boundary.
- Make illegal domain states unrepresentable using Dart 3 sealed classes, enums, and non-nullable value objects.
- Never silence compiler or analyzer warnings.

### Make Operations Idempotent
- Uploading the same `.FIT`/`.GPX` file twice, retrying after a 4G drop, or re-running a Supabase migration must produce the exact same database and territory state without duplicating rides or corrupting polygons (deduplicate by ride hash + idempotent PostGIS upserts).

## 2. Then Make it Right

### Fix Root Causes
- Reproduce bugs (especially geometry or RLS failures) and fix the root cause rather than masking symptoms with silent try/catch guards.

### Sequence Work & Verify
- Finish one verifiable unit, run `dart analyze` and `flutter test`, and verify Supabase SQL/RLS with `get_advisors` before moving to the next unit.

### Test Behavior, Not Implementation
- Tests call the public API of repositories/use-cases/pure functions and assert visible outcomes.

### Refactoring
- Lock down behavior with passing tests, remove duplication (`DRY`) and deep nesting, keep functions focused, and re-run `dart analyze` + `flutter test`.

## 3. Practice

- Keep a concise log of actions and verification results.
- Keep commits small, ordered, and atomic, stating what changed, why, and how it was verified.
- Keep the working tree clean of leftover scratch files.
