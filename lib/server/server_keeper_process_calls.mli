(** What the server did for one Keeper, by the name each call has for good.

    A call is recorded before it runs and again with its answer. So the same
    call asked again, after a lost connection, by the next process of the Keeper
    or of a new server, is answered from the record and never run twice, and a
    call without a record never ran. A record goes when the process says that
    nobody asks for the call again. *)

type t

val open_ : base_path:string -> keeper_name:string -> t

type asked =
  | Run_it  (** Never seen. It is recorded as started. *)
  | Under_way  (** It runs in this server and will be answered. *)
  | Known of Keeper_process_wire.call_answer

val ask : t -> Keeper_process_wire.call_id -> asked

val answer : t -> Keeper_process_wire.call_id -> Keeper_process_wire.call_answer -> unit
(** The answer is kept for this server's life even when it cannot be recorded.
    Nothing is kept of a call that was {!settled} or not kept meanwhile. *)

val settled : t -> Keeper_process_wire.call_id -> unit

val resumable_runs
  :  base_path:string
  -> keeper_name:string
  -> (string list, Keeper_chat_operation_store.error) result
(** The runs whose turn goes on in a next process, as the Keeper's operation
    store has them now. *)

val keep_only : t -> runs:string list -> unit
(** Before a new process starts: no call of another run is asked again, so their
    records go. They are of turns that ended or are not resumed. Raises what
    reading or removing a directory can. *)
