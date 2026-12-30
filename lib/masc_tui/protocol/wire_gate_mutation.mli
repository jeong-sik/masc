(** Receipts for Gate configuration and recovery writes. *)
type recovery =
  | Recovery_not_requested
  | Recovery_progress of { started : int; queued : int; failed : int; blockers : int }
  | Recovery_failed
  | Recovery_unconfirmed

type mutation_receipt =
  | Retry_requested
  | Mode_changed of { recovery : recovery; replaced_unreadable : bool }
  | Audited_change of Wire_gate.audit_result
  | Late_uncertain_remaining of int
  | Journal_restored of { uncertain : int; skipped : int }

(** Validate the requested operation before interpreting its side effects.
    A committed mode or rule may have a separate recovery or audit failure. *)
val decode_mode_change :
  mode:Wire_gate.gate_mode -> Yojson.Safe.t -> (mutation_receipt, string) result
val decode_rule_deletion :
  id:string -> Yojson.Safe.t -> (mutation_receipt, string) result
val decode_retry :
  id:string -> Yojson.Safe.t -> (mutation_receipt, string) result
val decode_keeper_mode_change :
  keeper:string -> mode:Wire_gate.keeper_tool_approval_mode -> Yojson.Safe.t ->
  (mutation_receipt, string) result
val decode_ack_uncertain :
  keeper:string -> consume_id:string -> Yojson.Safe.t -> (mutation_receipt, string) result
val decode_late_restore : Yojson.Safe.t -> (mutation_receipt, string) result
