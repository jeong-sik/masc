(** One instrument of a SoundFont, as a SoundFont of its own. *)

val cut :
  slice:(int -> int -> string) ->
  size:int ->
  bank:int ->
  program:int ->
  (string, Soundfont_reading_laws.refusal) result
(** The file with the instrument that [bank] and [program] call in the SoundFont
    of [size] bytes. [slice at length] gives those bytes of it. The instrument
    keeps everything that decides how it sounds, and only the samples that it
    plays. The file holds it under [bank] and [program], also when the SoundFont
    has another one stand in for it. A SoundFont that has none to give makes an
    instrument without a sound.

    What the rules refuse to read is an [Error]. An exception of [slice] goes on
    to the caller. *)
