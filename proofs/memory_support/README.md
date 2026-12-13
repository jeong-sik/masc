# Derivations in Keeper memory

A retained observation is a root. A derived fact needs all the premises
of one of its rules. The store propagates new facts to dependent rules.
Each prerequisite occurrence has one notification when its ID enters the
set. `Notification.receive` maintains a rule's remaining count.
`delivered_once` counts exactly one firing once enough notifications arrive.
Rule decoding ensures nonempty lists of distinct IDs. The OCaml queue
indexes the occurrences, schedules those notifications and deduplicates
conclusions.

For historical edits, `Librarian_history_inventory` records the IDs, rules,
and a digest of the immutable fields. It updates the reverse dependency
index when a fact enters or leaves, in either direction. Removing a root
can affect dependents that the journal did not list as withdrawn. Traverse
their dependents transitively. Newly introduced derivations are targets
too, including restored facts on the reverse walk. Start with referenced
IDs held outside the target set. Use the queue's order as a certificate.
The checker looks up the original rules by ID and requires a previously
grounded alternative at every step.

- `sound` proves that every accepted target has a finite derivation.
  `certificate_iff` proves the converse for the existence of an order.
  Both use the usual membership law for inserting into a set.
- `unsupported_cycle` rejects every order for a blocked set with no root
  and at least one blocked premise in each of its alternatives.
  A self-reference alongside a grounded alternative can be valid.
- `MemoryBalanceLaws.Support.justified` checks the loss against the stock
  on each side of the write, including the canonical missing IDs.
  Dropping an explicitly retracted fact does not require loss of support.

`Frontier.all_held` combines a checked local certificate with unchanged
derivations outside the affected region. The adapter must start from a
supported inventory, maintain the inverse edges, visit every dependent
and supply the original rules. `Seen.rewind_iff` characterizes all possible
times before a touch, including a touch that left a newer time unchanged.
When the image retains the immediately preceding fact, `Witness.restore`
checks the exact time instead. A touch with no payload change preserves
the exact time, including a clock tie. A mismatched witness cannot fall
back to a weaker bound. The clock comparison assumes a total, transitive order on decoded finite
times. Comparing immutable fields relies on canonical encoding and SHA-256.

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
Optional alternatives on an addition or a directly removed fact contribute possible
roots only where the segment leaves them unconstrained.

`candidate_spec` makes this choice precise under the membership laws for
insertion and deletion. `greatest` covers optional IDs that could have
been present. The candidate can still be inconsistent. The reader runs
the extracted stock update and derivation checks forward on every edit.
This only establishes that the edits checked were possible from a
candidate inventory. No count is ever reported from it. A known empty
opening always starts empty.
