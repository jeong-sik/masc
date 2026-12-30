(** Whether a step of an order gets an answer (RFC
    models-are-accounts-and-orders, D8): one short question to the account it
    calls first. The settings need not hold the step yet. *)

type settings =
  { content : string  (** The text of runtime.toml. *)
  ; config : Runtime_schema.config  (** The text as the loader reads it. *)
  }

val settings : base_path:string -> (settings, string) result
(** The file of the workspace as it stands. *)

type guard =
  | Unpinned
  | Pinned of
      { check_id : string
      ; expected_revision : Runtime_config_projection.config_source_revision
      }

type request = private
  { steps : Runtime_schema.order_step list
  ; guard : guard
  }

val request_of_body : string -> (request, string) result
(** [check_id] and [expected_revision] are a pair. Older clients send neither. *)

type prepared

val prepare : settings -> request -> prepared option
(** [None] if the request names a different file revision. Compare once, before
    starting the stream or spending an account's allowance. Every step uses
    that same snapshot. The revision covers the file, not the keyring. *)

val run :
  env:Eio_unix.Stdenv.base ->
  say:(Yojson.Safe.t -> unit) ->
  prepared ->
  unit
(** Ask every step and [say] each answer as it comes, with the [step] counted
    from 0. A pinned check also sends its [check_id] and the file's
    [source_revision] on each event, including refusals. The accounts are asked at the same time, and one account one thing
    at a time: a step that waited for a seat of its account would spend its own
    time there. An answer counts for the account like one a Keeper got, so an
    account that stood as blocked no longer does. *)

val ask_runtime : env:Eio_unix.Stdenv.base -> Runtime_instance.t -> Yojson.Safe.t
(** The same question to one runtime the file already has, and the answer as
    {!run} says that of its first step. *)

val is_usable : Yojson.Safe.t -> bool
(** Whether Keepers can work with the account of an answer, which says so as
    [usable]: it answered, or it has only used up what it may use for now. *)
