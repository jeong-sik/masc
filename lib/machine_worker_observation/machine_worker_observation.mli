(** Replies carrying a machine screen and optional mono PCM. *)

val json_response : Yojson.Safe.t -> Mcp_protocol.Mcp_types.tool_result
(** One JSON value as both text and structured content. *)

val most_samples : max_reply_bytes:int -> int
(** An upper bound on pending mono samples, before the observation's
    screen, header and metadata are known. *)

module type Machine = sig
  type change_mark = { count : int; incarnation : string }
  type sound_clip = { origin : int; first_sample : int; rate : int; pcm : string }

  val sound_samples : sound_clip -> int
  val sound_wav : sound_clip -> string
end

module Make (M : Machine) : sig
  type fitted = (M.sound_clip * Mcp_protocol.Mcp_types.tool_result, string) result

  val create :
    max_reply_bytes:int ->
    run:((unit -> fitted) -> fitted) ->
    screen:Machine_observation_packet.Screen.t option ->
    Yojson.Safe.t ->
    (M.change_mark * M.sound_clip) option ->
    (Mcp_protocol.Mcp_types.tool_result, string) result
  (** Partially apply through [run] once per worker. Only fitting the
      sound runs on the supplied executor. On success remember the newest
      suffix for this incarnation and change count. Another read of the
      same mark can shorten it further if the rest of the packet grew.
      A different mark starts with its own recording. Returns an error
      when no valid observation fits, even with no WAV attachment. *)
end
