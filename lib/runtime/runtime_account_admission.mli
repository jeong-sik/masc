(** Which accounts of a configuration are at fault ({!Runtime_account_fault}),
    whether anything calls them, and which of the faults a save would add. *)

type at_fault =
  { provider : Runtime_schema.provider
  ; fault : Runtime_account_fault.t
  ; called : bool
      (** An order, an assignment, the default, a media seat, a job that is on or
          a seat of Fusion names one of its runtimes. The fault of any other
          account refuses no load, save or deployment: at most the account could
          have served the images MASC finds an account for by itself, and the
          answer that finds none names it. *)
  }

val by_provider_id : at_fault -> string * Runtime_account_fault.t
(** As a refusal, a log and a report name it. *)

val faults :
  fusion_seats:(unit -> (string * Fusion_policy.seat_kind * string) list) ->
  Runtime_schema.config ->
  Runtime_instance.t list ->
  at_fault list
(** Each account at fault once, in the order its runtimes come in.
    [fusion_seats] are the seats of the same text
    ({!Fusion_config.seats_a_run_calls}), read only when an account is at
    fault. *)

val left_out :
  at_fault list -> Runtime_instance.t -> Runtime_config_error.drop_reason option
(** Why the table goes without the runtime of an account nothing can call:
    nobody calls the account, or nobody says how many tokens the model takes,
    which every reader of the table asks. Any other runtime stays, so an order
    made of one such account alone still loads and every screen says what is
    wrong with it. *)

val added : on_disk:(unit -> at_fault list) -> at_fault list -> at_fault list
(** The faults a save would add: those of an account that is called now, and that
    the file on disk does not call, does not have at fault, or whose key, home or
    address it writes another way. A key file that went away since the last save
    is not here, so every other save still goes through. [on_disk] are the faults
    of that file, read only when an account at fault is called. *)
