(** One sentence of the Models screen. *)

open Masc_tui_core

type t = {
  urgent : bool;
      (** Something is wrong right now, or a person has something to do. *)
  says : Say.t;
}

val calm : ko:string -> en:string -> t
val urgent : ko:string -> en:string -> t
