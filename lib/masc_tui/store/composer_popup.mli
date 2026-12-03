(** Slash commands, arguments and Keeper mentions in the focused chat draft. *)

open Masc_tui_keymap
open Masc_tui_protocol

type candidate_kind =
  | Popup_slash_cmd of Slash.spec
  | Popup_slash_arg of {
      spec : Slash.spec;
      arg : string;
      full_text : string;
    }
  | Popup_mention of Wire_fleet.keeper_summary

type candidate = {
  kind : candidate_kind;
  trigger : string;
  label : string;
  detail : string option;
}

type menu = {
  query : string;
  items : candidate list;
  context : Drafts.popup_context;
  selected : int option;
  navigated : bool;
}

type t =
  | Composer_popup_none
  | Composer_popup_slash of menu
  | Composer_popup_mention of menu

val slash_spec_requires_arg : Slash.spec -> bool

(** What Enter does on a highlighted command popup item. *)
type command_popup_enter =
  | Submit_draft  (** submit the draft as written *)
  | Complete_word of string
      (** put the highlighted command before these arguments and submit
          nothing *)
  | Use_choice
      (** run the highlighted command, or start its required argument *)

val command_popup_enter : navigated:bool -> string -> command_popup_enter
(** [command_popup_enter ~navigated trimmed] decides Enter for the trimmed
    draft. [navigated] says the user moved the popup highlight. Unless the
    user picked an item, a draft with arguments, or one that parses as a
    whole command, is submitted as written. *)

val argument_popup_enter :
  menu -> trimmed:string -> full_text:string -> string
(** The draft to submit for an argument choice. An untouched highlight keeps
    a valid bare command, an exact argument and any text beyond the caret. A choice the
    operator navigated to submits its completed text. *)

val resolve : Model.t -> t
val apply : candidate -> Model.t -> Model.t
