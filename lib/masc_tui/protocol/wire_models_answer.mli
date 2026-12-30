(** What the server answers to {!Wire_models_write}: saved, or why not. *)

open Wire_models
open Wire_models_write

type place = {
  owner : owner option;
      (** [None] when the server names no list of steps. *)
  step : int option;
}

(** What a name is of. *)
type named =
  | Order_name
  | Account_name
  | Model_name of { service : string }

type places = {
  orders : string list;
  jobs : string list;
  seats : media_seat list;
}
(** Where something is called. A job that follows the default order is not
    among the jobs: it is called from that order. *)

val owners : places -> owner list

type refusal =
  | Unknown_service of { place : place; service : string }
  | Unknown_window of { place : place; service : string; model : string }
  | Effort_not_taken of { place : place; takes : effort list }
  | Window_too_small of { place : place; window : int; floor : int }
  | Request_refused of { place : place; detail : string }
  | Nobody_answers of { place : place }
  | Count_missing of { account : string }
      (** The account does not say how many calls it takes at once, and an
          internal job calls only one that does. *)
  | Deadline_missing of { account : string }
      (** The same for how long an answer may take. The Models screen does not
          set it. *)
  | Limit_missing of { job : string }
      (** The job runs only once the length of its answers is set. *)
  | Answer_form_unstated of { place : place; service : string; model : string }
      (** Nothing says that the model answers in a set form, as an internal job
          needs. *)
  | Service_does_no_jobs of { place : place; service : string; model : string }
  | Cannot_judge of { place : place; service : string; model : string }
      (** The model answers, and the job that checks work needs more. *)
  | Reads_no_images of { place : place; model : string }
  | Makes_no_images of { place : place; model : string }
  | Accounts_undecided of { service : string; accounts : string list }
  | Order_in_use of {
      order : string;
      keepers : string list;
      decisions : string list;
      default : bool;
      spare : bool;
    }
  | Order_exists of { order : string }
  | Order_absent of { order : string }
  | Model_in_use of { service : string; model : string; places : places }
  | Differs_only_in_case of {
      named : named;
      name : string;
      known : string;  (** The one the settings had, or the earlier of two new ones. *)
    }
  | Already_connected of { account : string }
      (** The login, the key or the address belongs to this account. *)
  | Login_not_finished
  | Not_on_this_computer of { missing : string }
      (** A client, a variable or a login that was here is gone. *)
  | Not_a_key
  | Key_refused  (** The server does not take the key, or asks for one. *)
  | Not_a_model_server of { detail : string }
  | Invalid of { message : string }

type connected = {
  account : string;
  places : places;  (** What calls it from now on. *)
}

type answer =
  | Saved of {
      revision : string;
      undo : undo option;
          (** [None] when no change can take the save back. *)
      keys_left : string list;
          (** The accounts that are gone while their key is still in its file. *)
      warnings : string list;  (** The server's own sentences. *)
      connected : connected option;  (** Of a [Connect]. *)
    }
  | Refused of refusal list
  | Revision_conflict  (** The file is not the one the change was made on. *)

val renumber : (owner -> int -> int) -> refusal -> refusal
(** The server numbers the steps of the lists it was sent. This gives the step it means
    another number. *)

val decode_saved : submission -> status:int -> Yojson.Safe.t -> (answer, string) result
(** A 200 must confirm the save. A connection must also match the request
    identity, source file and number of accounts. *)

val refusal : Yojson.Safe.t -> (refusal, string) result

val efforts : Yojson.Safe.t -> string -> (effort list, string) result
(** The list under this key. *)

val decode_declined : status:int -> Yojson.Safe.t -> (answer, string) result
(** The body of a refusal or a conflict. Any other body is an [Error], so the
    caller reports the response it came in. *)
