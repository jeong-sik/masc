(** What the server did for one Keeper process, by call id.

    A call is recorded before it runs and again with its answer, so the same
    call sent again, after a lost connection or a new server, is answered from
    the record and never run twice. The process says when it holds an answer,
    and its record goes. *)

type t

val open_ : base_path:string -> keeper_name:string -> t

val forget_all : t -> unit
(** When a new process starts: the one that could ask again has ended. *)

type asked =
  | Run_it  (** Never seen. It is recorded as started. *)
  | Under_way  (** It runs in this server and will be answered. *)
  | Known of Keeper_process_wire.call_answer
  | Not_a_call_id of string

val ask : t -> Keeper_process_wire.call_id -> asked
val answer : t -> Keeper_process_wire.call_id -> Keeper_process_wire.call_answer -> unit
val kept : t -> Keeper_process_wire.call_id -> unit
