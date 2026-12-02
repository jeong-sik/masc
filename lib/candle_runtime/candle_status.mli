(** Configuration availability and synchronization of the ledger's half-life.
    [current] owns the existing first-use recovery; [current_view] never repairs
    or truncates a ledger. A failed policy publication disables the view. *)

type prepared = private {
  events : Candle_event.t list;
  policy_events : Candle_event.t list;
  balance : Candle_balance.t;
}
val prepare : at:Candle_time.t -> half_life:Candle_decay.half_life ->
  Candle_event.t list -> (prepared, Candle_balance.error) result
(** Validate all historical money and policy facts before preparing a policy
    change. [policy_events] is empty for an unchanged policy, otherwise the one
    required policy fact. Callers append it with their own operation under CAS. *)

type view = private {
  policy : Candle_config.policy;
  at : Candle_time.t;
  events : Candle_event.t list;
  balance : Candle_balance.t;
}
type error =
  | Off
  | Disabled of string
  | Invalid_time of string
  | Invalid_ledger of Candle_balance.error
  | Ledger_read_failed of Candle_ledger.read_error
  | Policy_update_failed of error Candle_ledger.update_error
val error_to_string : error -> string
val observed_view : now:(unit -> float) -> base_path:string -> (view, error) result
(** Read-only ledger observation. Amounts use only recorded half-life boundaries;
    the desired config policy is available for the catalog but takes monetary
    effect only when an authorized writer publishes its boundary. Never appends,
    repairs, or truncates the ledger. *)

val current_view : now:(unit -> float) -> base_path:string -> (view, error) result
(** One immutable current view. Configuration and trusted clock are observed
    again on each CAS attempt. The desired half-life is published before the
    returned amounts are accepted; failure returns no usable balance. *)

val configured : base_path:string -> Candle_config.t
(** Current configured money policy only. Appraiser availability does not gate
    balance, catalog, purchase, equipment or their observations. Does not recover,
    truncate or otherwise change the ledger; Off and invalid configuration still
    refuse those operations. *)

val for_appraisal : base_path:string -> Candle_config.t
(** Current configuration and appraiser availability, without ledger recovery.
    New appraisal and its publication use this boundary; durable money and
    inventory operations use {!configured}. *)

val current : base_path:string -> Candle_config.t
(** Goal control availability and first-use recovery only. A live writer lock
    retains Enabled so Snapshot/Owed's own CAS refuses the transition instead
    of silently skipping its mandatory record. This is not a monetary view. *)
type recording =
  | Recording_off
  | Recording_disabled of { reason : string }
  | Recording_enabled of Candle_config.policy
  | Recording_unavailable of { reason : string }

val for_recording : base_path:string -> recording
(** Configuration and ledger recovery for durable Snapshot, PayoutOwed and
    Granted facts. An unavailable appraiser postpones settlement without
    discarding these facts. Invalid configuration and an unavailable ledger
    are distinct from Off: callers must refuse the transition on either error
    so its mandatory fact can be retried after repair. Each append still
    acquires its lock. Grants need no appraisal; an operator outside the server
    also has no lane registry to consult. *)

val report_at_start : base_path:string -> unit
val install_appraiser_check : (unit -> (unit, string) result) -> unit
