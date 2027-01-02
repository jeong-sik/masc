(** The tool [radio_shifts]: who presents which programme of a day, and how a
    presenter books a shift, invites another one, answers, or lets it go.
    The worker also serves closed shift reports and the presenter's private
    review. The current roster governs access to both. *)

type trouble = Radio_store_command.trouble =
  | Refused of { code : string; reason : string }  (** Nothing was changed. *)
  | Failed of string  (** The records could not be read or written. *)

type request

val request : Yojson.Safe.t -> (request, trouble) result
(** An [action] with its fields:
    - [list]: the programmes of a [date] ([2026-12-25], today when left out), of
      one [channel] and with one [host] if they are given;
    - [book]: the [slot_index] of a programme of the [channel] on that [date],
      for a [host], and a [note];
    - [accept], [decline] and [release] take a [shift_id] and a [note].
    - [report] takes [shift_id], optional [channel], [offset] and [limit].
    - [reflect] takes [shift_id], optional [channel], [reflection_revision]
      and [self_review]. Use zero-padded [YYYY-MM-DD] for calendar dates. *)

val reads_only : request -> bool

val answer :
  Radio_store_database.t -> Radio_station.Config.t -> by:string option -> mic:(string -> string) ->
  returns:(string -> string option) -> now:(unit -> float) -> request -> (Yojson.Safe.t, trouble) result
(** [by] is the presenter who asks, or [None] for the operator. Without a channel
    or a host a booking is for their own. Somebody whom another presenter books
    is invited over their output [mic]: they have the shift when they accept it.
    [returns] gives the return line of an output. [now] returns Unix seconds
    and is sampled once. A booking or a change takes the write lock first. *)

val invoke :
  Radio_store_database.t -> load:(unit -> (Radio_station.Config.t, string) result) ->
  by:string option -> mic:(string -> string) -> returns:(string -> string option) ->
  now:(unit -> float) -> fits:(Yojson.Safe.t -> bool) -> mark_effect:(unit -> unit) ->
  request -> (Yojson.Safe.t, trouble) result
(** The worker entry point. Establish membership in the live roster before
    reading or changing any shift, inside the same transaction. *)

val invoke_wired :
  Radio_store_database.t -> load:(unit -> (Radio_station.Config.t, string) result) ->
  by:string option -> outputs:string list -> now:(unit -> float) ->
  fits:(Yojson.Safe.t -> bool) -> mark_effect:(unit -> unit) ->
  signal_ready:(unit -> unit) -> request -> (Yojson.Safe.t, trouble) result
(** Resolve the invitation and return lines against the roster used for
    the booking. An empty [outputs] means no installed lines were reported.
    Check the actual receipt before committing a booking or change.
    [mark_effect] precedes the commit attempt. Call [signal_ready] once
    after a successful commit if the sender has a new invitation to handle. *)
