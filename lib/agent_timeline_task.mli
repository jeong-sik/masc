(** Task changes observed in a workspace's retained Task ledger. *)

type kind = Claimed | Started | Submitted | Rejected | Completed | Released | Cancelled
val kind_to_string : kind -> string

type event =
  { at : float
  ; stamp : string
  ; kind : kind
  ; detail : Yojson.Safe.t
  }

type t =
  { events : event list
  ; observation : Yojson.Safe.t
  ; more : bool
  ; incomplete : bool
  }

val read :
  Workspace.config ->
  matches:(string -> bool) ->
  since:float ->
  until:float ->
  limit:int ->
  t
(** Scan the selected day files once for the agent, keeping its newest
    [limit] events in time order, then append order. Verdicts belong to the
    producer. A failed scan exposes no prefix. The observation states the
    scope of the read, damaged rows and unsupported transitions separately.
    Matching backlog states without a corresponding row in the interval
    are listed separately, active first. The backlog supplies no events. *)
