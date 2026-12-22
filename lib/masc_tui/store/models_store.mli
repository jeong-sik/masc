(** The Models screen as it stands: the settings the server gave, the line the
    person is on, what is open over it, and the change that is on its way. *)

open Masc_tui_core
open Masc_tui_protocol

type t = private {
  settings : Wire_models.t Observed.t;
  read_at : float option;
      (** When the settings that are shown arrived, in Unix seconds. *)
  wake_at : float option;
      (** When the first resting thing comes back, in Unix seconds. No notice
          comes then, so the settings are read once. *)
  folds : Models_rows.folds;
  row : Models_rows.t option;  (** [None] on a list with no line. *)
  index : int;  (** Where [row] is, for when it is gone. *)
  panel : Models_panel.t option;
  told : Say.t option;  (** Why the last key changed nothing. *)
  save : Models_save.t;
  sent_from : Models_panel.t option;
      (** What the change on its way was made in. It is opened again, as it
          was, when the change is refused. *)
  numbered : int;
      (** The number of the last login, or of the last time models were asked
          for an answer. What comes for an earlier one is late. *)
}

val empty : t

(** {1 Reading} *)

val reserve : Observed.read -> t -> t
val invalidate : t -> t

val arrived :
  now:float ->
  observed_at:Clock.Mono.t ->
  Wire_models.t ->
  t ->
  t * Models_request.t list
(** When an account was just connected, its window opens and it is asked for an
    answer, unless something else is open by then. *)

val failed : Observed.failure -> t -> t

val due : now:float -> t -> t option
(** The settings are due to be read again because something comes back. [None]
    before then, and once it was said. *)

(** {1 Saving} *)

val answered :
  (Wire_models_answer.answer, Models_save.failure) result ->
  t ->
  t * Models_request.t list

val lost : reason:Say.t -> t -> t
val ask : Models_save.action -> t -> t * Models_request.t list

val ask_from :
  Models_panel.t option -> Models_save.action -> t -> t * Models_request.t list
(** Closes what is open and saves what was chosen in it. The panel is what is
    opened again when that is refused. *)

val go_on : t -> t * Models_request.t list
val let_go : t -> t

val try_out :
  Models_check.since -> Models_check.about -> t -> t * Models_request.t list
(** Opens the window that says whether an answer comes, and asks for it. *)

val sign_in :
  Models_entry.into -> behind:Models_connect.t option -> t -> t * Models_request.t list
(** Opens the window of a login, and has the server begin it. *)

(** {1 Where the person is} *)

val rows : t -> Models_rows.t list
val stand_on : Models_rows.t -> t -> t
val move : int -> t -> t

val jump : int -> t -> t
(** To the first line so many parts of the screen on, going around. *)

val fold : Models_rows.folds -> t -> t
val show : Models_panel.t -> t -> t
val close : t -> t
val tell : Say.t -> t -> t
val hush : t -> t

val over : t -> (Wire_models.t * Models_panel.t) option
(** What is open over the list. [None] while the settings are not read yet.
    Without an account only the windows that connect one are open. *)

val types_text : t -> bool
(** Whether a letter is text now, not a key. *)

val awaits_login : t -> bool
(** A login is open and nothing is written for its client. *)
