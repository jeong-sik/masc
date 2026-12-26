(** What the server did for one Keeper process, by the number the process gave
    the call.

    A call is recorded before it runs and again with its answer, so the same
    call sent again, after a lost connection or a new server, is answered from
    the record and never run twice. A record goes only once a durable mark says
    that no call up to it runs any more, so an absent record above the mark means
    that the call never ran, and nothing below it is ever run. *)

type t

val open_ : base_path:string -> keeper_name:string -> t
(** The records of the process that runs now. Raises what reading a file can. *)

val start_over : t -> t
(** When a new process starts, which counts from 0 again. The earlier value
    takes no more answers: a call of the process that ended can still run. *)

val of_running_process : t -> bool
(** [false] once {!start_over} made the next value. *)

type asked =
  | Run_it  (** Never seen. It is recorded as started. *)
  | Under_way  (** It runs in this server and will be answered. *)
  | Known of Keeper_process_wire.call_answer
  | Settled  (** The process said that it waits for no such call. *)

val ask : t -> Keeper_process_wire.call_id -> asked

val answer : t -> Keeper_process_wire.call_id -> Keeper_process_wire.call_answer -> unit
(** The answer is kept for this server's life even when it cannot be recorded. *)

val settled : t -> below:Keeper_process_wire.call_id -> unit
