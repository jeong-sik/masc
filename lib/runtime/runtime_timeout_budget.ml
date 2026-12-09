(** Admission timeout defaults: one owner for each official-client adapter.

    Each adapter aliases the budget rather than redeclaring a literal. An
    official-client turn has no window after admission: it ends on the
    client's answer, its exit, the owner's cancel or a protocol error. ACP has
    no entry: none of its requests has a silence deadline. *)

let claude_default_admission_timeout_s = 300.0

let codex_default_admission_timeout_s = 300.0
