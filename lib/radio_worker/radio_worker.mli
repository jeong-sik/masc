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
    channels, replacing and clearing timetables, listener counts, shift
    bookings and replies to listener requests. They cannot consume a webhook grant. A
    direct call to an exported name grants no authority.

    [previous_pending] is the controller's report about the preceding
    operation. An answer of the patch does not wait for that. [id] is the actual JSON-RPC id used to measure a reply. *)

val operator_settings :
  connect:(unit -> (Radio_store.Database.t, string) result) ->
  station:string option -> settings_changed:(unit -> unit) ->
  max_reply_bytes:int -> previous_pending:bool -> ?equipment:Yojson.Safe.t -> ?id:Mcp_protocol.Jsonrpc.id ->
  string -> Yojson.Safe.t option -> Mcp_protocol.Mcp_types.tool_result
(** Serve [lane_operator] requests for [radio_settings] or the [status]
    and [save] actions of [radio_voices] on a trusted host connection.
    Only the latter carry [equipment], reported by the station outside the
    caller's arguments. [station] names station.toml. With [None] the station
    has no data directory and settings requests are refused before file access.
    Only an admitted operator request with valid arguments calls [connect].
    Uses the same admission, live lineup check, write reporting and reply limit
    as {!call}, without starting the other desks. See {!create} for
    [settings_changed]. *)
