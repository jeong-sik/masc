(** The Keeper fleet reading as events.

    The server measures the fleet while a client is connected and tells each
    connection what changed ([Server_routes_http_routes_fleet_stream]). The
    terminal client reads the frames with [Wire_fleet_stream.decode_fleet_stream_event].

    Times are epoch seconds. No event carries an age: an age changes on every
    read, so two readings of the same fleet would never compare equal. *)

val schema_version : int
(** The [schema] every first event carries. *)

val stream_path : string
(** The path the server answers with Server-Sent Events, one {!event} per
    frame. *)

(** The counts the terminal draws, and whether somebody has to act. No field
    names a Keeper: the caller's own Keeper list says which ones they may see. *)
type fleet =
  { status : Keeper_fleet_grade.t
  ; operator_action_required : bool
  ; bootable_count : int
  ; running_count : int
  ; executable_count : int
  ; failing_count : int
  ; recovering_count : int
  ; paused_count : int
  }

type degraded_reason =
  | Scan_timed_out
  | Scan_failed

type degradation =
  { since : float
  ; reason : degraded_reason
  }

type event =
  | Snapshot of
      { measured_at : float
      ; fleet : fleet
      }  (** The first reading of a connection. *)
  | Unavailable_snapshot of degradation
  (** The first scan of a connection failed or timed out. *)
  | Changed of
      { measured_at : float
      ; fleet : fleet
      }
  (** A reading that differs from the last one told. It also ends an outage,
      whether or not the reading differs. *)
  | Degraded of degradation
  (** No scan has produced a reading since [since]. The last reading stays
      what the fleet looked like at its [measured_at]. *)

type told
(** What one connection has been told so far. *)

val nothing_told : told

val tell :
  told -> at:float -> (fleet, degraded_reason) result -> (told * event) option
(** The event one scan's outcome owes the connection, or [None] when it already
    knows: the same reading again, or an outage that was already told. *)

val encode : revision:int -> event -> Yojson.Safe.t
(** [revision] is the event's position in its connection, from 1. *)
