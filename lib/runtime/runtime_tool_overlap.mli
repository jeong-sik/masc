(** Runs the tool calls of one vendor turn while the vendor's frames are still
    being read.

    A client that sends several calls at once waits for all of them. A host
    that runs a call inside its read loop answers the first before it reads
    the second, so the calls form a queue. Here each call has its own fiber.

    The calls keep the order their producers declared. A [Concurrent] call
    waits for the last [Serial] call admitted before it. A [Serial] call waits
    for every call admitted before it.

    One fiber owns a value of this type: it admits calls, takes events, and
    writes the answers to the client. A call never writes to the client. *)

type ('frame, 'error, 'answer) t

type ('frame, 'error, 'answer) event =
  | Frame of 'frame
  | Reading_ended of 'error
  | Answer of 'answer

val create :
  sw:Eio.Switch.t ->
  read:(unit -> ('frame, 'error) result) ->
  ('frame, 'error, 'answer) t
(** [read] is called by one fiber at a time and not again after an [Error]. An
    exception it raises fails [sw]. *)

val admit :
  ('frame, 'error, 'answer) t ->
  Agent_core.Tool_contract.execution_mode ->
  (unit -> 'answer) ->
  unit
(** Take the next place in the order and run the call when the calls it waits
    for have answered. The function always runs, so a caller that no longer
    wants the call decides so inside it. An exception it raises fails the
    switch of {!create}. *)

val unanswered : ('frame, 'error, 'answer) t -> int
(** The admitted calls whose answer has not been taken yet. *)

val next : ('frame, 'error, 'answer) t -> ('frame, 'error, 'answer) event
(** The next event, in arrival order. A read starts only when a caller asks
    for an event and none is under way, so no frame is read past the one that
    was returned last. A read that is under way when an answer comes first
    goes on, and a later call returns its frame. After [Reading_ended] the
    answers still to come are returned first; then [Reading_ended] is returned
    again. *)

val next_answer : ('frame, 'error, 'answer) t -> 'answer option
(** The next answer, or [None] once every admitted call has answered. For a
    turn whose frames no longer matter: it starts no read, and a frame that
    was already being read is dropped. *)
