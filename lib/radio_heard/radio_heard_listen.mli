(** Hearing the newest episode of a podcast, once. *)

type tools = {
  now : unit -> int;
  newest : string -> (Radio_heard_podcast.episode, string) result;  (** Of the feed at an address. *)
  sound : minutes:int -> string -> (string, string) result;
      (** The first minutes of the recording at an address, small enough to send. *)
  transcribe : Voice_transcription_hints.t -> string -> (string, Voice_transcription_exit.t * string) result;
}

val podcast :
  tools ->
  Radio_heard_records.t ->
  chosen:(unit -> string -> bool) ->
  keep_hours:int ->
  Radio_heard_programmes.programme ->
  (Radio_heard_records.key option, string) result
(** The episode that was heard now, or [None] when the newest one is not to be
    fetched (again). [Error] says why there are no words of it. Every step is
    written down before it is taken. [chosen] is asked again when the words
    arrive: the programme may have left the settings meanwhile. *)
