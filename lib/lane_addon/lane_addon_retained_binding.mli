(** How the saved record of an instance reads: its owner, lifecycle and readers, or why it cannot be read. *)

val authorize_retained_read
  :  keeper_caller:Keeper_access.caller
  -> bindings:Yojson.Safe.t list
  -> access:Lane_addon_sources.access
  -> Yojson.Safe.t
  -> (unit, Lane_addon_operation.error) result
(** Pure read authorization of one retained record against the full binding
    snapshot. The record's own durable [visibility], narrowed by the record
    grants of its [binding], and its [source_access] decide;
    a record that carries neither, or an incarnation that is absent or ambiguous
    in the snapshot, is refused. An unreadable authority remains distinct
    from a record known to be hidden. Under [Multi_account_zone], a [Keeper_only]
    record is judged with [keeper_caller] via {!Keeper_access} instead of the
    single-user [access] gate. The supplied access is host-owned; no request
    field can set it. No stored bytes are changed. *)

type configuration_owner = { id : string; source_path : string; revision : string }

val subscription_identity :
  Yojson.Safe.t -> (string * (string * string) option, string) result
(** Instance and optional subscription address (run id, installation id).
    A manual binding has no declaration. A malformed address cannot exclude
    the presence of a second producer, even in an older record. *)

val check_retained_binding : Yojson.Safe.t -> (unit, string) result
(** The reading configuration application, Inspect, Slice and restart recovery
    make of one retained binding record, judged as configuration application
    judges a fault. A detached record with an unambiguous instance and
    subscription address can keep older metadata as evidence without holding
    its declaration. A per-instance read of that one instance (Inspect by id, Observe,
    Detach, the evidence freeze) still refuses it. Reads and writes nothing. *)

type retained_fault_reason =
  | Store_unreadable of string
  | Read_authority_absent
  | Visibility_invalid
  | Source_access_invalid
  | Record_invalid of string

type retained_owner = Owned_by of configuration_owner | Unowned | Owner_unreadable

val retained_runtime :
  (string * Yojson.Safe.t) list -> (Lane_addon_types.runtime option, string) result

val configuration_owner_json : configuration_owner -> Yojson.Safe.t

val configuration_of_fields :
  (string * Yojson.Safe.t) list -> (configuration_owner option, string) result

val retained_fault_message : retained_fault_reason -> string

type retained_binding = {
  binding_fields : (string * Yojson.Safe.t) list;
  instance_id : string;
  run_id : string;
  committed : int;  (** The sequence of its last committed observation, 0 before the first. *)
  max_reply_bytes : int;  (** {!Lane_addon_store.binding_reply_limit}. *)
  read_visibility : Lane_addon_visibility.visibility;
  binding_owner : configuration_owner option;
  superseded :
    (Lane_addon_visibility.visibility, Lane_addon_types.runtime option) Lane_addon_superseded.binding;
      (** What {!Lane_addon_superseded.plan} asks of this record. A store holds
          hundreds, so it is taken where the record is read, off the owner
          domain. *)
}

type retained_fault = {
  fault_instance : string option;
  fault_owner : retained_owner;
  fault_fields : (string * Yojson.Safe.t) list;
  fault_reason : retained_fault_reason;
}

type retained_reading = { readable : retained_binding list; faults : retained_fault list }

val lifecycle_of_fields :
  (string * Yojson.Safe.t) list -> (Lane_addon_lifecycle.state, string) result

val record_is_detached : (string * Yojson.Safe.t) list -> bool

val record_is_failed : (string * Yojson.Safe.t) list -> bool

val retained_execution :
  (string * Yojson.Safe.t) list ->
  (Lane_addon_lifecycle.authority option * Lane_addon_lifecycle.resource option, string) result

val failed_in : (string * Yojson.Safe.t) list -> Lane_addon_lifecycle.failed option

val failed_after :
  (string * Yojson.Safe.t) list -> Lane_addon_lifecycle.failure -> Lane_addon_lifecycle.state

val replace_state : (string * Yojson.Safe.t) list -> Lane_addon_lifecycle.state -> Yojson.Safe.t

val owner_concerns : id:string -> source_path:string -> retained_owner -> bool

val owner_is_terminal : retained_owner -> (string * Yojson.Safe.t) list -> bool

val read_authority :
  (string * Yojson.Safe.t) list ->
  (Lane_addon_visibility.visibility, retained_fault_reason) result

val owner_of_fields : (string * Yojson.Safe.t) list -> retained_owner

val fault_of_unreadable : Lane_addon_store.unreadable_binding -> retained_fault

val split_retained : Yojson.Safe.t list -> retained_reading

module Installation_map : Map.S with type key = string * string
(** By world and installation id, the two a cable names an add-on by. *)

val last_observed : retained_binding list -> retained_binding Installation_map.t
(** The record of the latest instance of each declared installation that has
    observed. A record that names no world is a fault of {!split_retained}, so
    a caller looks there for one that could be later. *)

val delivery_origin_field : string
val delivery_origin : configuration_owner -> retained_binding list -> (string, string) result
(** The declaration path used for result storage by the last worker of
    this installation and input revision. The path is never opened. *)

val blocking_faults :
  id:string -> source_path:string -> retained_fault list -> retained_fault list

val blocking_fault_detail : retained_fault -> string

val terminal_fault_records :
  id:string -> source_path:string -> retained_fault list -> Yojson.Safe.t list
