(** The parts of a cached answer that can accompany a recording. *)

val read :
  whole:bool -> Radio_recording.isrc -> Radio_store_notes.reader ->
  (bool * Radio_store_fields.fields, string) result
(** Return whether at least one required answer is missing, and the
    credits already supported by answers in the same snapshot. *)

val biography :
  Radio_store_notes.reader -> path:(string -> (string option, string) result) ->
  Radio_recording.isrc -> (Yojson.Safe.t option, string) result
(** A public artist profile, with a local address for a retained
    portrait. No storage keys or extended articles are disclosed. *)
