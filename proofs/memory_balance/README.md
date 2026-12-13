# Balances along a memory timeline

Given a count at the end of a window, the TUI needs a count after every
change in display order. Removing a supporting fact can invalidate
another one. The Keeper API includes both in `removed`. The `invalidated`
field describes part of that count.

`Memory_flow.build` sorts changes by time and revision. It passes the
reverse of that order to `Memory_balance_laws.reconstruct`. Each row
carries a revision, a date eligibility flag, additions and removals.
The input counts and revisions must be nonnegative OCaml integers.

- `reconstruct_iff` characterizes exactly the histories that can be
  reconstructed. In forward order removals debit existing stock before
  additions, and both stock values fit the caller's bound.
- `no_wrap` checks the capacity before adding back withdrawals. No
  intermediate signed net delta is needed. `all_bounded` applies to
  every reconstructed count.
- `one_count_per_row`, `endpoint` and `conservation` relate the entire
  returned list to the supplied rows and final count. `deterministic`
  rules out another opening count or another list for those inputs.
- `rollback_denied` covers clock reversals in revision order. Equal
  timestamps can still use revision order. An undated change invalidates
  the reconstructed series. Individually dated changes remain visible.

The OCaml adapter places the last count in each bucket, carrying
the previous count through empty buckets. For revision ranges it assigns
the buckets by revision number even if the dates tie. Other windows use
timestamps. A row outside an explicit revision range prevents a total.
The proof assumes the caller
supplies a complete window and a count for that window's end. Checking
the origin of that count, source coverage, sorting timestamps and
rendering the result are separate from the arithmetic proof. A locally
consistent series alone cannot certify those inputs.
