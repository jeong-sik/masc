(** Finished turns, taken solely from each closing record and the opening
    record at the byte offset it names. *)
type t =
  { keeper_name : string
  ; opened : int
  ; opened_at : float
  ; closed_at : float
  ; turn_ref : Ids.Turn_ref.t
  ; task : Keeper_turn_log.task_evidence
  ; stimuli : Keeper_turn_log.stimulus list
  ; outcome : Keeper_turn_log.outcome
  }

val path : config:Workspace.config -> keeper_name:string -> string

(** Size of the recent finished-turn window shared by the timeline and
    the first page of a passage lookup. This bounds a display read only. *)
val page_size : int

(** Exclusive upper bound of the tool-call window. *)
val calls_until : opened_at:float -> closed_at:float -> float

(** Fold newest first. An unreadable record stops the scan and is reported
    separately from a scan that reached the beginning. *)
val fold :
  path:string -> keeper_name:string -> init:'a ->
  f:('a -> t -> ('a, 'a) Private_jsonl_scan.step) ->
  'a * string option

(** Like {!fold}, stopping before the newest reset which drops history
    ({!Keeper_turn_log.counts_as_restart}). A turn opened before that
    boundary and closed after it also stays outside this history. *)
val fold_since_restart :
  path:string -> keeper_name:string -> init:'a ->
  f:('a -> t -> ('a, 'a) Private_jsonl_scan.step) ->
  'a * string option
