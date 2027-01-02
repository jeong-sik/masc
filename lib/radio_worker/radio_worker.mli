(** The radio's private MASC control ports. These handlers are for a trusted
    host connection only. The caller cannot select an identity in tool arguments. *)

module Configure = Radio_worker_configure
module Intake = Radio_worker_intake
module Questions = Radio_worker_questions

type t

val create :
  Eio_unix.Stdenv.base -> sw:Eio.Switch.t ->
  db:Radio_store.Database.t -> station:string -> configuration:Configure.t ->
  voices:Radio_voices.Reading.t -> live:Radio_voices_laws.choice option ->
  audience:(unit -> Radio_store.Audience.t) -> now:(unit -> float) ->
  mic:(string -> string) -> returns:(string -> string option) ->
  settings_changed:(unit -> unit) -> max_reply_bytes:int -> t
(** [voices] is the station's on-air reader, shared with its voice desk. [station] names station.toml.
    The roster is read again under the lock that protects a change to the
    radio's records. [settings_changed] invalidates the cached settings
    whenever a save reached the write, including an uncertain outcome.
    A channel edit invalidates it after the database commit. A preview
    and an unchanged file leave the cache alone. *)

val call :
  t -> previous_pending:bool -> ?id:Mcp_protocol.Jsonrpc.id ->
  string -> Yojson.Safe.t option -> Mcp_protocol.Mcp_types.tool_result
(** Handle the host's serialized connection: [lane_operator], [lane_call] and the
    two tools of {!Questions}. The desks of the first two cover settings, voices, configuration status and reload, opening
    channels, replacing and clearing timetables, listener counts, press pages,
    shift bookings and replies to listener requests. They cannot consume a webhook grant. A
    direct call to an exported name grants no authority.

    [previous_pending] is the controller's report about the preceding
    operation. An answer of the patch does not wait for that. [id] is the actual JSON-RPC id used to measure a reply. *)

val host_protocol : Yojson.Safe.t
(** Greeting of the station's private connection to [radio-patchbay]. *)

val exchange :
  connect:(unit -> (Radio_store.Database.t, string) result) ->
  station:string option -> ?standalone_roster:string -> now:(unit -> float) -> max_reply_bytes:int ->
  question:(Questions.tool -> Yojson.Safe.t -> Mcp_protocol.Mcp_types.tool_result) ->
  string -> Yojson.Safe.t
(** Read one frame from the station. The two host question tools use
    [question]. An operator can read and update station settings and
    voice profiles, open a pop-up and replace or clear a channel timetable.
    Both authenticated ports handle shifts, replies to listener requests
    and press pages. A press read or listener reply takes neither a webhook grant nor
    a station attachment. Only the station can supply voice equipment or
    the installed output names. Check admission and parse the request before
    opening records. Read the current roster and clock under the writer
    lock before changing a timetable, a shift or a listener request. Only a station
    started without settings uses [standalone_roster]. That roster cannot
    be edited through this connection.

    A failed shift or listener reply before the desk marks its effect
    reports a runtime failure before any change. A write failure after
    the marker leaves the outcome unknown.

    The reply reports two independent facts. [settings_changed] means
    the file editor reached replacement or the timetable transaction
    committed. [signals_ready] means this request
    committed a signal that wakes the sender. A lost reply authorizes no
    second attempt. Neither flag is supplied by the caller. *)
