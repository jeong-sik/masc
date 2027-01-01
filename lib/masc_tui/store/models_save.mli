(** Saves the changes of the Models screen, one after another.

    - A change is sent at once. The next one is sent when the settings with
      the one before it have been read, so each is made on what it was seen
      on.
    - When the server says the settings moved on, they are read again and the
      change is made on the new ones. If it still asks for the same it is sent
      again. If it does not, the person decides.
    - When no answer comes, the settings are read first. They say whether the
      change was saved, and nothing is sent again until then.
    - A change that was not saved stays with its reason until the person sends
      it again, lets it go or does something else. What was asked for after it
      is saved then, in the order it was asked for. A job that leaves the default
      order does so without the models that cannot do its work, and that is said
      once it is saved.
    - An account writes over nothing, so nobody is asked before it is sent
      again: a file that changed is read first. When it is not connected the
      caller puts it down at once, because its window has all that was
      written, and a key with it.
    - What is taken back is what was asked for last. Asking for that again before
      it is done does nothing more, and once it is done takes back the save before
      it. When the save itself did not happen, taking it back is dropped.
    - What was taken back can be made again until something else is saved. A save
      that nothing takes back ends the way back.
    - An order that reads less with a change, with an account or with what is taken
      back is said with it once the settings that save left are read. When somebody
      saved after it nothing is said: it could be their doing. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models_answer

type joining = {
  connection : Wire_models_write.connection;
  label : string;  (** Of what is connected, as the window called it. *)
  suggested : Wire_model_connections.suggestion option;
      (** What to call on it. It makes {!Models_edit.begun_with} in the same
          save. *)
}
(** An account to connect. *)

type put =
  | Began  (** The first order was made with it. *)
  | At_the_end_of of string  (** A step for it was added to this order. *)
  | Nowhere  (** It calls for no step of its own. *)

type joined = {
  account : string;
  places : places;
  put : put;
}
(** An account that was connected, and what calls it. *)

type way =
  | Back  (** Takes the last save back. *)
  | Again  (** Makes the save again that was taken back last. *)

type action =
  | Change of Models_edit.t
  | Connect of joining
  | Go of way
  | Read_file  (** Has the server read the file that changed outside MASC. *)

type sent = {
  action : action;
  changes : Wire_models_write.changes;
  on : string;  (** The revision it was sent for. *)
  before : Wire_models.t;  (** The settings it was made on. *)
  says : Say.t;  (** What is said once it is saved. *)
  did : Say.t;  (** What is said of it once it is taken back. *)
}

(** What the settings say of a change that nobody answered. *)
type since =
  | Not_read  (** They were not read after it. *)
  | As_before  (** They are still those it was made on, so it is not saved. *)
  | Moved_on  (** They have changed, and do not say all that was asked for. *)

(** Why nobody knows whether it was saved. *)
type doubt =
  | No_reply
  | Existing_account
      (** The reply to a [Connect] named an account that was there before it. *)

type why =
  | Refused of {
      refusals : refusal list;
      on : string;
          (** The revision whose steps the refusals of a {!Change} count. Those of
              anything else count steps nobody sees. *)
    }
  | Overtaken  (** Somebody else changed the same thing meanwhile. *)
  | File_changed
      (** Nothing is saved before the server has read the file. *)
  | Obstacle of Models_edit.obstacle
  | Not_saved of Say.t option  (** With what went wrong. *)

type progress =
  | Quiet
  | Sending of sent
  | Rereading of sent  (** The server said the settings moved on. *)
  | Settling of {
      action : action;
      on : string;
      before : Wire_models.t;
      saved_as : string;
      joined : joined option;  (** The account a [Connect] made. *)
    }  (** Saved. The settings that have it are being read. *)
  | Stopped of { action : action; why : why }
  | Unanswered of {
      sent : sent;
      since : since;
      doubt : doubt;
    }  (** What was sent may have been saved, and no answer says so. *)

type kept = {
  changes : Wire_models_write.undo;
  left : string;
      (** The revision the changes go on: what the save left, and then what each save
          of this screen on top of it left. When somebody else saved in between it stays
          behind, and the person decides about this one once it is its turn. *)
  did : Say.t;  (** What goes back, or is made again. *)
}

type history = {
  back : kept list;  (** The last save first. *)
  again : kept list;  (** What was taken back last first. *)
}

type said = {
  what : Say.t;
  warnings : Say.t list;
}

type t = {
  progress : progress;
  waiting : action list;  (** Asked for while another is on its way. *)
  history : history;
  said : said option;
      (** Of the last save, or that it was not taken back as its file was not read. *)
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

val ahead : way -> t -> kept list
(** What can be done that way, the nearest first. *)

val ask : Wire_models.t -> action -> t -> t * request list
val answered : Wire_models.t -> (answer, failure) result -> t -> t * request list

val read : Wire_models.t -> t -> t * request list * action option
(** The settings were read. With the change they have since this read. *)

val read_in : t -> t * request list
(** Reads the settings. Only a server that does not run, as it waits for its file, takes
    in a changed one with that. *)

val read_failed : t -> t

val lost : reason:Say.t -> t -> t
(** The connection the last request went out on is gone. *)

val put_down : t -> t
(** Gives up what stopped, with the wish to take it back. What waits goes on when the
    settings are read. *)

val resume : Wire_models.t -> t -> t * request list
(** Goes on with what waits, unless something is on its way or stopped. *)

val go_on : Wire_models.t -> t -> t * request list
(** Sends what stopped once more, where that can help, or reads the settings to see
    whether it was saved. *)

val let_go : Wire_models.t -> t -> t * request list
(** {!put_down}, and goes on with what waits. *)

val retire_listings : t -> t
(** A revision conflict retires descriptions even before the next read. *)

val follow_action : Wire_models.t option -> action -> action
(** Keep the origin of an action in step with its saved description. *)

val afresh : action -> action
(** As the person asked for it: a change is {!Models_edit.afresh}. *)

val unsaved : t -> action list
(** What can still be refused: the change that is out or stopped, and what
    waits behind it. *)
