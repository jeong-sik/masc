(** Operator readback. No task text, credentials, private prompts,
    replies, model diagnostics or original routing data. *)

val inspect :
  directory:string -> keeper:string ->
  before:int64 option -> limit:int -> (Yojson.Safe.t, Keeper_fork_store.error) result
(** Outstanding counts cover the entire Keeper, including previous
    lifetimes. Rows are newest admissions first. Use settlement sequence
    to order completed work. *)

type view = Recent | Outstanding

type opening = { fork:string; receipt:string; trace:string; turn:int; at:float }
type evidence =
  | Unavailable
  | Sample of { from_start:bool; partial:bool; openings:opening list }

val dashboard :
  directory:string -> keeper:string ->
  before:int64 option -> limit:int -> view:view -> trace:string option ->
  evidence:(unit -> evidence) -> now:(unit -> float) ->
  (Yojson.Safe.t, Keeper_fork_store.error) result
(** Both views count all outstanding work in the same read transaction.
    [evidence] is a separate bounded sample of this Keeper's turn log, read
    only for a page with a settlement. A matching opening means the turn
    took this exact input. It cannot establish model use or delivery. *)

val for_parent :
  directory:string -> keeper:string -> trace:string -> parent:string ->
  before:int64 option -> limit:int -> evidence:(unit -> evidence) ->
  (Yojson.Safe.t, Keeper_fork_store.error) result
(** A bounded view of an originating turn. [first_opening] is the earliest
    opening in the available sample. Its clock is independent of the
    journal's acknowledgement time. *)
