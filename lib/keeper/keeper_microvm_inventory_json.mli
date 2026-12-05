(** Pure strict decoder shared by full guest inventory and exact helper absence
    observation. Callers must separately establish successful complete CLI
    output; this module performs no process, filesystem or lifecycle effects. *)

type presence = Present | Absent

type invalid_inventory =
  | Invalid_json
  | Expected_array
  | Expected_row_object
  | Duplicate_row_key
  | Invalid_configuration
  | Duplicate_configuration_key
  | Missing_identity
  | Invalid_identity
  | Conflicting_identity
  | Duplicate_guest_name

type presence_error = Invalid_guest_name

type scoping_labels =
  { component : string
  ; base_path_hash : string
  ; kind : string
  ; keeper : string
  }

type row = { name : string; scoping_labels : scoping_labels option }
(** Malformed, duplicate, incomplete or conflicting labels project to [None],
    while every validated guest identity remains present in the inventory. *)

type apple_state =
  | Apple_running
  | Apple_stopped
  | Apple_other_state of string
  | Apple_state_unreported
(** What one Apple listing row says its container is doing, from
    [status.state]. A state other than running or stopped is kept as written.
    The state never filters a row or decides a guest's presence here. The
    listing probe ([Keeper_sandbox_microvm_listing]) reads the same state to
    tell a live guest from one that is not, so a change to this reading
    changes that probe as well as the screens. *)

val apple_state_of_row : (string * Yojson.Safe.t) list -> apple_state
(** The state one listing row's fields report. *)

type t
(** Complete unfiltered decoded inventory. This value is an observation, not
    mutation authority or evidence that a process completed successfully. *)

val of_apple_json : string -> (t, invalid_inventory) result
(** Validate every row identity, including duplicate keys, conflicting identities
    and duplicate guest names, before returning any absence observation. *)

val rows : t -> row list
val presence : guest_name:string -> t -> (presence, presence_error) result
(** Exact name comparison over all identities. A blank requested name is an
    error; foreign or malformed scoping labels never filter an existing guest. *)

val apple_state : guest_name:string -> t -> apple_state option
(** The state the listing reported for the guest of this exact name, or [None]
    when no row names it. *)

val invalid_inventory_message : invalid_inventory -> string
(** Bounded diagnostic with no inventory content. *)
