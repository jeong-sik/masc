(** Serves the table's screen on a loopback port. Every request reads and
    nothing here writes. Whose requests are answered is decided by
    [proofs/page_access], and what a stream sends by [proofs/trpg_screen]. *)

type answer = { status : int; mime : string; body : string }

type step =
  | Answer of answer
  | Follow of int  (** A stream of what changes after this many frames. *)

val step :
  Trpg_table_worker_site.t -> Trpg_table_worker_frames.t -> port:int -> reads:bool -> target:string ->
  (string * string) list -> step
(** The answer to one request with these headers. [reads]: it is a GET. *)

val serve :
  Trpg_table_worker_site.t -> Trpg_table_worker_frames.t -> clock:_ Eio.Time.clock -> port:int ->
  _ Eio.Net.listening_socket -> 'a
(** Answers on this socket for as long as it runs. *)
