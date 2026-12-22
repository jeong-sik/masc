(** Whether a step of an order gets an answer (RFC
    models-are-accounts-and-orders, D8): one short question to the account it
    calls first. The settings need not hold the step yet. *)

type settings =
  { content : string  (** The text of runtime.toml. *)
  ; config : Runtime_schema.config  (** The text as the loader reads it. *)
  }

val settings : base_path:string -> (settings, string) result
(** The file of the workspace as it stands. *)

val steps_of_body : string -> (Runtime_schema.order_step list, string) result

val run :
  env:Eio_unix.Stdenv.base ->
  say:(Yojson.Safe.t -> unit) ->
  settings ->
  Runtime_schema.order_step list ->
  unit
(** Ask every step and [say] each answer as it comes, with the [step] counted
    from 0. The accounts are asked at the same time, and one account one thing
    at a time: a step that waited for a seat of its account would spend its own
    time there. An answer counts for the account like one a Keeper got, so an
    account that stood as blocked no longer does. *)

val ask_runtime : env:Eio_unix.Stdenv.base -> Runtime_instance.t -> Yojson.Safe.t
(** The same question to one runtime the file already has, and the answer as
    {!run} says that of its first step. *)

val is_usable : Yojson.Safe.t -> bool
(** Whether Keepers can work with the account of an answer, which says so as
    [usable]: it answered, or it has only used up what it may use for now. *)
