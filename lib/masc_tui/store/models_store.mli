(** The Models screen as it stands: the settings the server gave, the line the
    person is on, what is open over it, and the change that is on its way. *)

open Masc_tui_core
open Masc_tui_protocol

type origin = {
  chosen_in : Models_panel.t option;
      (** Open again, as it was, when the change is refused. Gone once the change
          is saved. *)
  follows : bool;
      (** The cursor goes along with the change. Not once the person moved it. *)
}
(** Where a change was asked for. *)

type refused = {
  refusals : Wire_models_answer.refusal list;
  is_earlier : bool;  (** Of a change made before the panel was opened. *)
}

type t = private {
  settings : Wire_models.t Observed.t;
  read_at : float option;
      (** When the settings that are shown arrived, in Unix seconds. *)
  wake_at : float option;
      (** When the first resting thing comes back, in Unix seconds. No notice
          comes then, so the settings are read once. *)
  place : Models_place.t;
  panel : Models_panel.t option;
  refused : refused option;
      (** What the server refused, said in [panel] and gone with it. Without a
          panel to say it in, the change stops in [save]. *)
  told : Say.t option;  (** Why the last key changed nothing. *)
  save : Models_save.t;
  asked : (Models_save.action * origin) list;
      (** The changes that are not on the screen yet. *)
  workspace : Wire_common.workspace_identity option;
      (** Whose settings these are, whichever process of its server answers. *)
}

val empty : t

val in_workspace : Wire_common.workspace_identity -> t -> t
(** The server is one of this workspace. What stands here from another one is
    dropped: a change that waits to be sent, and what takes the last one back. *)

(** {1 Reading} *)

val reserve : Observed.read -> t -> t
val invalidate : t -> t

val arrived :
  now:float ->
  observed_at:Clock.Mono.t ->
  Wire_models.t ->
  t ->
  t * Models_save.request list

val failed : Observed.failure -> t -> t

val could_not_read : t -> bool
(** The settings that are shown are from before a read that failed. *)

val why_not_read : t -> string option
(** What went wrong with that read. *)

val due : now:float -> t -> t option
(** The settings are due to be read again because something comes back. [None]
    before then, and once it was said. *)

(** {1 Saving} *)

val answered :
  (Wire_models_answer.answer, Models_save.failure) result ->
  t ->
  t * Models_save.request list

val line_refused :
  Wire_models.t ->
  Models_save.action ->
  on:string ->
  Wire_models_answer.refusal ->
  Models_rows.spot option
(** Where the refusal is in the list. [None] when it is of nothing there, or of
    settings that have changed since. *)

val lost : reason:Say.t -> t -> t
val ask : Models_save.action -> t -> t * Models_save.request list

val save_from :
  Models_panel.t -> Models_edit.t -> t -> t * Models_save.request list
(** Closes the panel and saves what was chosen in it. *)

val go_on : t -> t * Models_save.request list
val let_go : t -> t * Models_save.request list

(** {1 Where the person is} *)

(** {!Models_place} on the settings that were read last. *)

val rows : t -> Models_rows.t list
val near : t -> Models_rows.t option
val stand_on : Models_rows.spot -> t -> t
val move : int -> t -> t
val jump : int -> t -> t
val fold : Models_rows.folds -> t -> t
val show : Models_panel.t -> t -> t
val close : t -> t
val tell : Say.t -> t -> t
val hush : t -> t

val over : t -> (Wire_models.t * Models_panel.t) option
(** What is open over the list. [None] while there is no list: the settings
    are not read yet, or no account is connected. *)

val types_text : t -> bool
(** Whether a letter is text now, not a key. *)
