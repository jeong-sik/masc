(** A page or the server makes a [request] and asks [request_ok] whether it is
    taken. [opening] is where the music starts, [play] gives the next frames,
    [resume] takes a place up under another plan, and [behind] says how much of
    the song lies behind a place. Frames and event numbers are whole numbers
    under the bound that [request_ok] is given, so [nat] becomes [int]. The
    proofs stay out of the extracted module. *)

From Stdlib Require Import ExtrOcamlBasic ExtrOcamlNatInt.
From MascMusicTimeline Require Import MusicTimelineLaws.

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "music_timeline_laws.ml"
  full_speed
  request_ok
  plan_of
  opening
  start_at
  start_of
  play
  resume
  behind.
