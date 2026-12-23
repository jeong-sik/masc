(** Runtime_params — Typed runtime parameter store.

    Provides a layer above env_config defaults that can be changed at runtime
    through the authenticated runtime-settings API. Writes, {!persist} and
    {!registry} hold one Eio.Mutex; {!get} takes no lock.

    Override values persist to [.masc/runtime_params.json] via atomic rename.
    Changes are logged to [.masc/param_audit.jsonl].

    @since 2.96.0 *)

(** {1 Metadata} *)

(** Optional metadata for UI display and validation hints. *)
type param_meta = {
  description : string;
  value_type : string;
  min_value : Yojson.Safe.t option;
  max_value : Yojson.Safe.t option;
  (* The closed set of values a picker may offer, spelled the way
     [serialize] writes them. Empty means the value is not drawn from a
     closed set and the reader types it. A param whose domain is partly
     closed (a few names plus one parameterized form) lists the closed
     names here and still accepts the rest through [deserialize]. *)
  choices : string list;
}

(** {1 Parameter Handle} *)

(** Opaque typed parameter handle.  Obtained from {!register}. *)
type 'a param

(** Canonical registered key for a typed parameter handle.  Callers that need
    to route a string-keyed API side effect can compare against this value
    without duplicating the key literal. *)
val key : 'a param -> string

(** {1 Initialization} *)

(** Set the workspace base path used for automatic persistence and audit.
    Call once during server bootstrap before the first [set]/[clear].
    Per-call [?base_path] overrides this value. *)
val initialize : base_path:string -> unit

(** {1 Registration} *)

(** Register a named parameter with default thunk, validation, and serialization.
    Optional [meta] provides UI hints (description, type, bounds).
    [restore_rejected] optionally recovers an existing override rejected by
    the current decoder or validator during {!restore} only. [None] keeps
    the rejection. A recovered value must be safe to read and serialize
    as is. All new writes still use [validate].
    [default] is called from any Domain, with or without the registry lock, so
    it must be safe to call concurrently and must not perform Eio operations;
    reading the environment is the intended use.
    Raises [Invalid_argument] if [key] is already registered. *)
val register :
  key:string ->
  default:(unit -> 'a) ->
  validate:('a -> (unit, string) result) ->
  serialize:('a -> Yojson.Safe.t) ->
  deserialize:(Yojson.Safe.t -> ('a, string) result) ->
  ?restore_rejected:(Yojson.Safe.t -> 'a option) ->
  ?meta:param_meta ->
  unit ->
  'a param

(** {1 Read / Write} *)

type json_change =
  { old_value : Yojson.Safe.t
  ; new_value : Yojson.Safe.t
  }
(** Values captured in the same mutex transaction as a string-keyed
    mutation. Callers must use this snapshot for ordered side effects instead
    of re-reading the registry after the write. *)

(** Get current value.  Returns the override if set, otherwise the default.
    Takes no lock, so it can be called from any execution context, including a
    raw Domain after [Eio_guard.enable]. It raises only what [default] raises. *)
val get : 'a param -> 'a

(** Set override.  Runs validation; persists and audits on success when a
    base path is available via [initialize] or [?base_path]. *)
val set : ?base_path:string -> ?actor:string -> 'a param -> 'a -> (unit, string) result

val check_by_key : string -> Yojson.Safe.t -> (unit, string) result
(** What {!set_by_key} would refuse, without setting anything. *)

(** Set override by string key and JSON value.
    Persists and audits on success when a base path is available. *)
val set_by_key :
  ?base_path:string -> ?actor:string -> string -> Yojson.Safe.t -> (unit, string) result

val install_change_observer : (key:string -> unit) -> unit
(** Install the process-wide observer every override set or clear calls with
    the parameter's key, after the in-memory value changed and before it is
    persisted (RFC-0480 §3.4). It must not yield and must not raise. *)

val set_by_key_with_change :
  ?base_path:string ->
  ?actor:string ->
  string ->
  Yojson.Safe.t ->
  (json_change, string) result
(** As [set_by_key], returning the prior and committed serialized values from
    the same mutex transaction. *)

val set_by_key_if_current :
  ?base_path:string ->
  ?actor:string ->
  expected:Yojson.Safe.t option ->
  string ->
  Yojson.Safe.t ->
  (json_change option, string) result
(** As [set_by_key_with_change] when the override is still [expected], [None]
    being no override. [Ok None] means another one is there and nothing was
    set. The comparison and the change are one mutex transaction. *)

(** Clear override; reverts to the registered default.  Persists and audits the
    reversion when a base path is available. *)
val clear : ?base_path:string -> ?actor:string -> 'a param -> unit

(** Clear override by string key. Returns [Error] if key is unknown.
    Persists and audits the reversion when a base path is available. *)
val clear_by_key : ?base_path:string -> ?actor:string -> string -> (unit, string) result

val clear_by_key_with_change :
  ?base_path:string -> ?actor:string -> string -> (json_change, string) result
(** As [clear_by_key], returning the prior and committed default values from
    the same mutex transaction. *)

(** {1 Introspection} *)

(** [(key, current_json, default_json, has_override, meta)] for every registered param. *)
val registry : unit -> (string * Yojson.Safe.t * Yojson.Safe.t * bool * param_meta option) list

(** {1 Persistence} *)

(** Persist current overrides to [.masc/runtime_params.json].
    Called after each successful [set] or [set_by_key]. *)
val persist : base_path:string -> unit

val saved : base_path:string -> string -> (Yojson.Safe.t option, string) result
(** The override of this key in [.masc/runtime_params.json]. {!persist} only
    logs a failed write, so a caller that has to know reads it back here. *)

(** Restore overrides from [.masc/runtime_params.json].
    Call once during server startup. Readers do not wait for it, so a [get]
    from another Domain can see some restored keys and not others. *)
val restore : base_path:string -> unit

(** {1 Audit} *)

(** Record a change to the audit log with an optional correlation id. *)
val record_audit :
  base_path:string ->
  key:string ->
  old_value:Yojson.Safe.t ->
  new_value:Yojson.Safe.t ->
  ?correlation_id:string ->
  actor:string ->
  unit ->
  unit

(** Read the most recent [n] audit entries. *)
val recent_audit : base_path:string -> int -> Yojson.Safe.t list

val params_filename : string
(** The parameter file below [<base>/.masc]. *)

val audit_filename : string
(** The parameter change audit below [<base>/.masc]. *)
