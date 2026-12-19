(** One local camera preview (RFC every-add-on-worker-runs-in-ocaml, layer 3).
    A remote request can ask the operator for consent, never grant it: only
    the page served on this computer starts the camera, and camera data never
    reaches the worker. *)

type state =
  | Idle  (** A new worker; no request yet. *)
  | Requested  (** A request waits for the operator, for two minutes. *)
  | Opening  (** The operator allowed it; the browser asks for the device. *)
  | Live  (** The page reported that the video plays. *)
  | Stopping  (** A disconnect waits for the page to release the device. *)
  | Stopped  (** The page released the device after a disconnect. *)
  | Declined  (** The operator declined the request on the page. *)
  | Denied  (** The browser or the system refused the camera. *)
  | Cancelled  (** A disconnect withdrew a request that was still waiting. *)
  | Expired  (** Nobody answered the request in two minutes. *)
  | Unavailable  (** The device could not be opened. *)
  | Lost  (** The video track ended. *)
  | Unconfirmed
      (** The page that held the camera stopped answering for 15 seconds. A
          missing heartbeat does not prove the device stopped. *)

val state_name : state -> string

type t

val create :
  port:int -> monotonic:(unit -> float) -> wall:(unit -> float) -> token:(int -> string) ->
  on_change:(unit -> unit) -> t
(** [token n] is [n] random bytes in lowercase hex. The epoch is a fresh
    token, so a page never resumes a request or a device from an earlier
    worker. [on_change] runs after every state change. *)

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

type request = Request_preview | Disconnect

type asked = Stale_row | Asked of state

val ask : t -> request -> revision:int option -> asked
(** A request from a Keeper, a cable or a result row. A [revision] that is
    not the current one is [Stale_row]. A request never grants the camera:
    [Request_preview] only shows the request on the page, and a request
    that is already waiting is not extended. *)

type report = Denied_report | Unavailable_report | Lost_report | Stopped_report | Playing | Keep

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
