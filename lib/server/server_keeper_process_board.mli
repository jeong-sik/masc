(** The Board reads of a Keeper process, both ends. *)

val answer
  :  config:Workspace.config
  -> keeper_name:string
  -> Keeper_process_wire.board_read
  -> Keeper_process_wire.board_answer
(** In the server: read the Board it keeps. *)

exception Board_not_read of string
(** The server's read raised, or its answer does not fit the question. *)

val reads
  :  (Keeper_process_wire.board_read -> Keeper_process_wire.board_answer)
  -> Keeper_board_reads.t
(** In the Keeper process: the reads that ask the server. *)
