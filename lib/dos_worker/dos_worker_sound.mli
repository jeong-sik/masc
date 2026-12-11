(** A DOS observation's sound, fitted to the reply that carries it. *)

val most_samples : max_reply_bytes:int -> int
(** At least as many samples as a reply of [max_reply_bytes] could carry
    with nothing else in it: a sample costs 16/3 bytes there (two bytes as
    base64, in the text copy and the structured copy). Positive for a
    positive limit. *)

val fit :
  max_reply_bytes:int ->
  reply:(Machine_observation_packet.Sound.t -> (Mcp_protocol.Mcp_types.tool_result, string) result) ->
  Dos_lane.sound_clip ->
  (Dos_lane.sound_clip * Mcp_protocol.Mcp_types.tool_result, string) result
(** [fit ~max_reply_bytes ~reply clip] answers with [reply] of the clip's
    sound. While that reply is longer than [max_reply_bytes] as one JSON-RPC
    line and the sound is a clip, the oldest samples go and [first_sample]
    moves past them, so the next clip no longer follows on and the gap shows.
    Silence and a clip with no samples left are answered as they are: the
    screen still goes, in a reply the sound no longer lengthens. Returns the
    clip it kept with the answer. *)
