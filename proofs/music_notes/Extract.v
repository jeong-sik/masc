(** The sound thread starts with [silence], turns the bytes of a message into
    one with [read] and gives it to [hear]. [pass] says that frames have sounded.
    [hear_silently] finds out how a moment of the song is without playing up to
    it, [take_up] goes on from there, and [stop_all] stops. Numbers are small, so
    [nat] becomes [int]. The proofs stay out of the extracted module. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascMusicNotes Require Import MusicNotesLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "music_notes_laws.ml"
  read
  silence
  hear
  pass
  hear_silently
  take_up
  without_notes
  stop_all.
