(** One local camera preview (RFC every-add-on-worker-runs-in-ocaml, layers 3
    and 10). [Camera_preview_laws], extracted from [proofs/camera_preview],
    decides who opens the camera and what is said about it. This module reads
    the clock, makes the random names and keeps the answer. *)

type state = Camera_preview_laws.state

val state_name : state -> string

type t

val create :
  port:int -> monotonic_ms:(unit -> int) -> wall:(unit -> float) -> token:(int -> string) ->
  on_change:(unit -> unit) -> t
(** [monotonic_ms] reads the milliseconds of a clock that never goes back.
    [token n] is [n] random bytes in lowercase hex. The epoch is a fresh
    token, so a page never resumes a request or a device from an earlier
    worker. [on_change] runs after every change that anyone can see. *)

type snapshot = { epoch : string; revision : int; state : state }

val snapshot : t -> snapshot
(** The current state, after an overdue deadline has moved it. *)

val snapshot_json : snapshot -> Yojson.Safe.t

val remaining : t -> float option
(** Seconds until the current state expires, never below 0; [None] when it
    does not expire. *)

val rows : t -> Yojson.Safe.t list
(** The one [camera/status] row: state, revision and the preview address. A
    heartbeat does not change it, so it wakes no Keeper. *)

type request = Camera_preview_laws.request = Request_preview | Disconnect

type asked = Camera_preview_laws.asked = Stale_row | Asked of state

val ask : t -> request -> revision:int option -> asked
(** A request from a Keeper, a cable or a result row. A [revision] that is
    not the current one is [Stale_row]. A request never grants the camera:
    [Request_preview] only shows the request on the page, and a request
    that is already waiting is not extended. *)

val taken : asked -> state option
(** The state that the request left, or [None] for a stale row. *)

type report = Camera_preview_laws.report =
  | Denied_report | Unavailable_report | Lost_report | Stopped_report | Playing | Keep

type event =
  | Start of { epoch : string; revision : int }
  | Decline of { epoch : string; revision : int }
  | Report of { lease : string; report : report }

val event_of_json : Yojson.Safe.t -> (event, string) result
(** Exactly [{"event": "start" | "decline", "epoch", "revision"}] or
    [{"event": <report>, "lease"}]. *)

type refused = Conflict of snapshot

val event : t -> event -> (Yojson.Safe.t, refused) result
(** An event from the page. [Start] answers the snapshot with a new lease
    that the page sends with every later report. A start or decline for
    another epoch or revision, a second start, or a report with a lease that
    is not the current one is a [Conflict]. *)
