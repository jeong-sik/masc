(** Which Apple work volume a boot uses, when the operator has to say so.

    {!Keeper_microvm_volume_choice} decides from what is on this machine. When
    it can not, this module writes one question where the operator sees the
    questions of that Keeper, refuses the boot, and carries the answer out on a
    later boot. The answer reaches the Keeper as any other answer does.

    §3.2 of docs/rfc/RFC-a-volume-without-a-known-owner-is-not-guessed.md. *)

val applies_to :
  profile:Keeper_types_profile_sandbox.sandbox_profile ->
  backend:Keeper_microvm_backend.t option ->
  bool
(** Only Apple Container guests use this record. A status read and an
    operator asking again must agree even when the Keeper has changed runtime. *)

type t =
  { run : Keeper_microvm_volume_copying.run
  ; run_helper : string list -> Unix.process_status * string * string
        (** Runs a copy, with no time limit. *)
  ; available_bytes : string -> (int, string) result
  ; in_background : (unit -> unit) -> (unit, string) result
        (** Runs a job that outlives the turn. *)
  ; timeout_sec : float
  ; base_path : string
  ; keeper_name : string
  ; created_at : string  (** When this Keeper was created. *)
  ; image : string
  }

val in_background : (unit -> unit) -> (unit, string) result
(** Under the server's root switch. [Error] when there is none. *)

val for_boot : t -> (string, string) result
(** The work volume to start on. It is there, or the record says that it is
    being made. The Keeper's own guest is stopped.

    An [Error] starts with [microvm_volume_choice_waiting] while a question is
    open, [microvm_volume_copying] while an answered copy runs, and
    [microvm_volume_unknown] when the listing, the record or the marker cannot
    be read. An answer that is not one of the choices, a withdrawn question and
    a copy that failed are each followed by a new question. *)

val choose_again :
  run:Keeper_microvm_volume_copying.run ->
  available_bytes:(string -> (int, string) result) ->
  timeout_sec:float ->
  base_path:string ->
  keeper_name:string ->
  created_at:string ->
  (string, string) result
(** Asks the operator which volume this Keeper is to use from now on, and returns
    the question's id: {!Keeper_microvm_volume_other_choice}. The Keeper goes on
    with the volume it has, and {!for_boot} carries the answer out the next time its
    guest starts. The question that is open already is returned, not asked twice.
    An answer that was not carried out yet is not used once a new question is
    asked. When a copy chosen here stops, the Keeper goes on with the volume it
    has, and a new question says why.

    [Error] starts with [microvm_volume_nothing_to_choose] when no volume in use is
    recorded, and is what {!waiting} says when the Keeper cannot start before
    another answer. *)

val waiting : base_path:string -> keeper_name:string -> string option
(** Why this Keeper's guest does not start until something happens to its
    volume. Reads only what this server wrote. *)
