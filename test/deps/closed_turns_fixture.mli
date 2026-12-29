(** A Keeper's saved history for tests, one closed turn at a time. *)

(** [exchanges ~session_id count] is [count] turns of two messages each: the
    question ["saved question N"], which names turn [N], and the answer
    ["saved answer N"]. *)
val exchanges : session_id:string -> int -> Agent_core.Types.message list

(** [checkpoint ~keeper_name ~session_id ~turn_count messages] is the value that
    [save] stores for a turn that closes after [messages]. *)
val checkpoint
  :  keeper_name:string
  -> session_id:string
  -> turn_count:int
  -> Agent_core.Types.message list
  -> Agent_core.Checkpoint.t

(** [save ~keeper_name ~session_dir ~session_id messages closings] saves the
    history once for each count of [closings], in order: a turn that closes
    after that many of [messages]. The saves take their prefixes of one list,
    as a Keeper's memory holds the messages it saved last; other values of
    the same messages would rewrite the last turn. *)
val save
  :  keeper_name:string
  -> session_dir:string
  -> session_id:string
  -> Agent_core.Types.message list
  -> int list
  -> unit
