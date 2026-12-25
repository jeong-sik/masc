(** The WebSocket over which {!Radio_voices_dialogue} speaks with the voice service. *)

val connect : Eio_unix.Stdenv.base -> Radio_voices_dialogue.connect
(** The caller limits the time: a connection that goes quiet stays open. *)
