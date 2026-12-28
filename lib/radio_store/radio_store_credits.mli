(** The parts of a cached answer that can accompany a recording. *)

val read :
  whole:bool -> Radio_recording.isrc -> Radio_store_notes.reader ->
  (bool * Radio_store_fields.fields, string) result
(** Return whether at least one required answer is missing, and the
    credits already supported by answers in the same snapshot. *)
