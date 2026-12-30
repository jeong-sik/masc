(** Why nothing came of what a person chose on the Models screen, when that is said
    in the panel it was chosen in. The rest stops on the list, in {!Models_save}. *)

open Masc_tui_core
open Masc_tui_protocol

type refused = {
  refusals : Wire_models_answer.refusal list;
  on : string;  (** The revision whose steps the refusals count. *)
}

type not_connected =
  | Refused of refused
  | Not_saved of Say.t option  (** With what went wrong. *)
  | Unconfirmed of Models_save.doubt  (** It can be connected all the same. *)

type t =
  | Change of refused
  | Account of not_connected
      (** The save does not keep the account, whose key only its window has. *)

val newly : Models_save.t -> Models_save.t -> (Models_save.action * t) option
(** What came to nothing between the two. *)

val refused : t -> refused option
