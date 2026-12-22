(** Saves the changes of the Models screen, one after another.

    - A change is sent at once. The next one is sent when the settings with
      the one before it have been read, so each is made on what it was seen
      on.
    - When the server says the settings moved on, they are read again and the
      change is made on the new ones. If it still asks for the same it is sent
      again. If it does not, the person decides.
    - A change that was not saved stays with its reason until the person sends
      it again, lets it go or does something else. A job that leaves the
      default order does so without the models that cannot do its work, and
      that is said once it is saved. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models_answer

type joining = {
  connection : Wire_models_write.connection;
  label : string;  (** Of what is connected, as the window called it. *)
  suggested : Wire_model_connections.suggestion option;
      (** What to call on it while nothing does. The first order is made of it
          in the same save, while there is none. *)
}
(** An account to connect. *)

type joined = {
  account : string;
  places : places;
  began : bool;  (** The first order was made with it. *)
}
(** An account that was connected, and what calls it. *)

type action =
  | Change of Models_edit.t
  | Connect of joining
  | Take_back  (** The last save. *)
  | Read_file  (** Has the server read the file that changed outside MASC. *)

type why =
  | Refused of refusal list
  | Overtaken  (** Somebody else changed the same thing meanwhile. *)
  | File_changed
      (** Nothing is saved before the server has read the file. *)
  | Obstacle of Models_edit.obstacle
  | Not_saved of Say.t option  (** With what went wrong. *)
  | Unknown of Say.t
      (** No answer came. The change may have been saved. *)

type sent = {
  action : action;
  changes : Wire_models_write.changes;
  on : string;  (** The revision of the settings it was made on. *)
  says : Say.t;  (** What is said once it is saved. *)
}

type progress =
  | Quiet
  | Sending of sent
  | Rereading of sent  (** The server said the settings moved on. *)
  | Settling of {
      action : action;
      on : string;
      saved_as : string;
      joined : joined option;  (** The account a [Connect] made. *)
    }  (** Saved. The settings that have it are being read. *)
  | Stopped of { action : action; why : why }

type undo = {
  changes : Wire_models_write.undo;
  again : bool;  (** The last save took one back, so this makes it again. *)
  left : string;
      (** The revision the last save left. The changes go back on that one. When
          somebody saved after it the person decides. *)
}

type said = {
  what : Say.t;
  warnings : string list;
}

type t = {
  progress : progress;
  waiting : action list;  (** Asked for while another is on its way. *)
  undo : undo option;
  said : said option;  (** Of the last save. *)
}

type request =
  | Read
  | Write of {
      expected_revision : string;
      changes : Wire_models_write.changes;
    }

type failure = {
  reason : Say.t;
  may_be_saved : bool;
}

val quiet : t

val ask : Wire_models.t -> action -> t -> t * request list
val answered : Wire_models.t -> (answer, failure) result -> t -> t * request list

val read : Wire_models.t -> t -> t * request list
(** The settings were read. *)

val read_failed : t -> t

val lost : reason:Say.t -> t -> t
(** The connection the last request went out on is gone. *)

val go_on : Wire_models.t -> t -> t * request list
(** Sends what stopped once more, where that can help. *)

val let_go : t -> t
