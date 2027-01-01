(** The Models screen as it stands: the settings the server gave, the line the
    person is on, what is open over it, and the change that is on its way. *)

open Masc_tui_core
open Masc_tui_protocol

type setback = {
  what : Models_setback.t;
  is_earlier : bool;  (** Of something chosen before the panel was opened. *)
}

type connected = {
  account : string;
  target : [ `Service of string | `Label of string ];
  saved_as : string;
  places : Wire_models_answer.places;
  put : Models_save.put;
  suggested : Wire_model_connections.suggestion option;
}
(** Enough to match the account after a delayed read, without retaining a key. *)

type t = private {
  settings : Wire_models.t Observed.t;
  settings_generation : int;
  pending_settings_generation : int option;
  read_at : float option;
      (** When the settings that are shown arrived, in Unix seconds. *)
  wake_at : float option;
      (** When the first resting thing comes back, in Unix seconds. No notice
          comes then, so the settings are read once. *)
  place : Models_place.t;
  panel : Models_panel.t option;
  setback : setback option;
      (** Said in [panel] and gone with it. Without a panel to say it in, the
          change stops in [save]. *)
  told : Say.t option;  (** Why the last key changed nothing. *)
  save : Models_save.t;
  asked : Models_asked.t;
      (** The changes that are not on the screen yet. *)
  unseen : connected option;
      (** The account that was connected last, while the settings that have it
          could not be read. *)
  key_revision_check : (int * string) option;
  numbered : int;
      (** The number of the last login, key or request for an answer. What comes
          for an earlier one is late. *)
  workspace : Wire_common.workspace_identity option;
      (** Whose settings these are, whichever process of its server answers. *)
}

val empty : t

val in_workspace : Wire_common.workspace_identity -> t -> t
(** The server is one of this workspace. What stands here from another one is
    dropped: a change that waits to be sent and the key in it, and what takes the
    last one back. *)

(** {1 Reading} *)

val key_revision_check : (int * string) option -> t -> t
val reserve : generation:int -> Observed.read -> t -> t
val discard_settings_reply : generation:int -> t -> t
val invalidate : t -> t
(** A notice may also concern usage or provider availability. Keep pending
    attempts but defer their answers until the settings are current again. *)

val before_listing : t -> (t * Models_request.t list) option
(** Wait for the outstanding settings read or request one if stale.
    [None] when a listing can be requested. *)

val revision_conflict : t -> t
(** Retire listing-dependent drafts and supersede any read started before
    this conflict. The caller requests the new settings. *)

val arrived :
  ?after_key_save:bool ->
  now:float ->
  observed_at:Clock.Mono.t ->
  Wire_models.t ->
  t ->
  t * Models_request.t list
(** When an account was just connected, its window opens and it is asked for an
    answer, unless something else is open by then. *)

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
  t * Models_request.t list

val line_refused :
  Wire_models.t ->
  Models_save.action ->
  on:string ->
  Wire_models_answer.refusal ->
  Models_rows.spot option
(** Where the refusal is in the list. [None] when it is of nothing there, or of
    settings that have changed since. *)

val lost : reason:Say.t -> t -> t
val ask : Models_save.action -> t -> t * Models_request.t list

val ask_from :
  Models_panel.t option -> Models_save.action -> t -> t * Models_request.t list
(** Closes what is open and saves what was chosen in it. The panel is what is
    opened again when that is refused.

    An account takes as long to connect as its server takes to answer, so a window
    that waits for it stays open meanwhile. The panel is opened again whatever
    keeps the account from being connected, with all that was written in it. *)

val read_in : t -> t * Models_request.t list
(** {!Models_save.read_in}, whether or not the settings were read before. *)

val go_on : t -> t * Models_request.t list
val let_go : t -> t * Models_request.t list

(** {1 Asking for an answer} *)

val number : t -> int * t
(** The number of something that is asked for now. *)

val try_out :
  Models_check.since -> Models_check.about -> t -> t * Models_request.t list
(** Opens the window that says whether an answer comes, and asks for it. *)

val sign_in :
  Models_entry.into -> behind:Models_connect.t option -> t -> t * Models_request.t list
(** Opens the window of a login, and has the server begin it. *)

(** {1 Where the person is} *)

(** {!Models_place} on the settings that were read last. *)

val rows : t -> Models_rows.t list
val near : t -> Models_rows.t option
val stand_on : Models_rows.spot -> t -> t

val go_to : Models_rows.spot -> t -> t
(** The person goes there, so what they changed before no longer takes them back to
    its line when it is saved. {!move}, {!jump} and {!next} do the same. *)

val move : int -> t -> t
val jump : int -> t -> t
val next : Models_rows.spot list -> t -> t
val fold : Models_rows.folds -> t -> t

val show : Models_panel.t -> t -> t
(** Opens it. What came to nothing in the panel before it is not said here. *)

val change : Models_panel.t -> t -> t
(** The panel that is open, as the person goes on in it. What was refused of one
    model is not said of the next. *)

val close : t -> t
val tell : Say.t -> t -> t
val hush : t -> t

val over : t -> (Wire_models.t * Models_panel.t) option
(** What is open over the list. [None] while the settings are not read yet. *)

val types_text : t -> bool
(** Whether a letter is text now, not a key. *)

val awaits_login : t -> bool
(** A login is open and nothing is written for its client. *)
