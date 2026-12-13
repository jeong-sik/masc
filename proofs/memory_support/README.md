# Derivations in Keeper memory

A retained observation is a root. A derived fact needs all the premises
of one of its rules. The store propagates new facts to dependent rules.
Each prerequisite occurrence has one notification when its ID enters the
set. `Notification.receive` maintains a rule's remaining count.
`delivered_once` counts exactly one firing once enough notifications arrive.
Rule decoding ensures nonempty lists of distinct IDs. The OCaml queue
indexes the occurrences, schedules those notifications and deduplicates
conclusions.

For a historical withdrawal, the initial observations include referenced
IDs held before the write outside the withdrawn derived facts. The direct
target of a withdrawal may also need a derivation. Use the queue's order as
a certificate. The extracted checker independently looks up the original
rules by ID and requires a previously grounded alternative at every step.
This is a local check of the supplied premises and stock. It relies on the
earlier support of retained IDs and cannot recover omitted historical facts.

- `sound` proves that every accepted target has a finite derivation.
  `certificate_iff` proves the converse for the existence of an order.
  Both use the usual membership law for inserting into a set.
- `unsupported_cycle` rejects every order for a blocked set with no root
  and at least one blocked premise in each of its alternatives.
  A self-reference alongside a grounded alternative can be valid.
- `MemoryBalanceLaws.Support.justified` checks the loss against the stock
  on each side of the write, including the canonical missing IDs.
  Dropping an explicitly retracted fact does not require loss of support.

The certificate is transient. The on-disk records and HTTP format stay
unchanged. Run `bash proofs/verify.sh --with-tests` for the proof and
extraction checks. The journal outcome and store suites exercise real
withdrawals, compaction and reconstructed counts.

## Before adoption

A replacement image cuts off backward reconstruction. For a segment
that starts at a checkpoint with no known inventory, `Opening.candidate`
reads edits newest first. The earliest constraint on an ID determines
its initial presence. Withdrawal takes priority over a simultaneous
gain. An otherwise untouched premise is present unless reported missing.
Optional alternatives on a directly removed fact contribute possible
roots only where the segment leaves them unconstrained.

`candidate_spec` makes this choice precise under the membership laws for
insertion and deletion. `greatest` covers optional IDs that could have
been present. The candidate can still be inconsistent. The reader runs
the extracted stock update and derivation checks forward on every edit.
This only establishes that the edits checked were possible from a
candidate inventory. No count is ever reported from it. A known empty
opening always starts empty.
