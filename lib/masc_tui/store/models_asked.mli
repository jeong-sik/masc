(** Where each change of the Models screen was asked for, until the settings that
    have it are on the screen. *)

open Masc_tui_protocol

type origin = {
  chosen_in : Models_panel.t option;
      (** Open again, as it was, when nothing comes of the change. Gone once it is
          saved. *)
  follows : bool;
      (** The cursor goes along with the change. Not once the person moved it. *)
}

type t = (Models_save.action * origin) list
(** Each {!Models_save.afresh}. *)

val add : Models_panel.t option -> Models_save.action -> t -> t
val origin_of : Models_save.action -> t -> origin option
val follows : Models_save.action -> t -> bool

val left_behind : t -> t
(** The person goes somewhere else, so the cursor follows none of them. *)

val retire_listings : t -> t
(** Keep drafts and their origins consistent after a revision conflict. *)

val follow : before:Wire_models.t -> after:Wire_models.t -> t -> t
(** What opens again goes by the settings that were read last. *)

val still_asked : Models_save.t -> t -> t
(** Without what is saved and shown, and what was let go. *)

val take_away : Models_edit.at -> t -> bool
(** Whether one of them can have taken this step off its list. *)
