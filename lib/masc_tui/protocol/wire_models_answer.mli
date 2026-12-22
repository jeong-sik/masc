(** What the server answers to {!Wire_models_write}: saved, or why not. *)

open Wire_models
open Wire_models_write

type place = {
  owner : owner option;
      (** [None] when the server names no list of steps. *)
  step : int option;
}

type refusal =
  | Unknown_service of { place : place; service : string }
  | Unknown_window of { place : place; service : string; model : string }
  | Effort_not_taken of { place : place; takes : effort list }
  | Window_too_small of { place : place; window : int; floor : int }
  | Request_refused of { place : place; detail : string }
  | Nobody_answers of { place : place }
  | Accounts_undecided of { service : string; accounts : string list }
  | Order_in_use of {
      order : string;
      keepers : string list;
      default : bool;
      spare : bool;
      fusion_seats : string list;
    }
  | Order_exists of { order : string }
  | Order_absent of { order : string }
  | Model_in_use of {
      service : string;
      model : string;
      orders : string list;
      jobs : string list;
      seats : media_seat list;
    }
  | Invalid of { path : string; message : string }

type answer =
  | Saved of {
      revision : string;
      undo : undo option;
          (** [None] when no change can take the save back. *)
      warnings : string list;  (** The server's own sentences. *)
    }
  | Refused of refusal list
  | Revision_conflict  (** The file is not the one the change was made on. *)

val decode_saved : Yojson.Safe.t -> (answer, string) result
(** The body of a 200. *)

val decode_declined : Yojson.Safe.t -> (answer, string) result
(** The body of a refusal or a conflict. Any other body is an [Error], so the
    caller reports the response it came in. *)
