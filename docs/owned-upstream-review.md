<!--
SPDX-FileCopyrightText: 2026 Cinder contributors <https://github.com/sevenseacat/cinder/graphs/contributors>

SPDX-License-Identifier: MIT
-->

# Upstream merge awaiting review

This branch merges upstream `660aa447c20a7953476b832c7def0bf6582c174b`
into owned `1efd02a59b8c487d9226ac7608f48a39f64e63b3`.
It is a review candidate, not an approved application dependency.

The reported syntax failure came from unresolved Git conflict markers. The
merge had 33 unresolved paths. Upstream's work toward 1.0 removes the legacy
collection API that Calvin still uses, while the owned branch extends that API.

The resolution preserves the existing `Cinder.collection`, table compatibility
modules, URL encoding and callbacks, selection and persistence features,
translations, development examples, and their regression tests. It incorporates
upstream's Next changes and shared engine tests. No new parallel collection
implementation was introduced. Ash's minimum requirement is 3.38.1, with no
upper bound.

Review must decide whether this compatibility fork is ready for adoption and
how consumers will migrate to `Cinder.Next.collection` before the retained API
can be removed. Upstream removal notes are not a migration instruction for this
branch. Calvin's current pin and the owned `main` branch remain unchanged.

The updater checkpoint remains unaccepted. Its existing manifest and revision
guards prevent automatic continuation; explicit merge-resolution acceptance is
required after review. Do not accept this candidate merely to clear a counter.

Focused regression results and the exact revision requiring the deferred full
`mix check` suite are recorded in Calvin's `comms/2026-11-27-cinder-review.md`.
The original conflicted tree is preserved locally on
`maintenance/cinder/upstream-conflict-snapshot` for recovery.
