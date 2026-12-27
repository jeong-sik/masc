(** What the account window says, row by row.

    {!Overlay_account} draws these rows. Nothing here knows how tall or wide
    the window is. *)

open Masc_tui_core
open Masc_tui_store

(** What a key does in the window now. *)
type input =
  | Typing_token
  | Confirming_clear  (** One [c] was pressed. A second one lets the token go. *)
  | Choosing_account

val input : Account_store.t -> input

type tone =
  | Strong
  | Body
  | Label
  | Quiet
  | Accent
  | Status of Theme.status_token

type field = {
  name : string;
  value : string;
  tone : tone;  (** Of the value. *)
}

type row =
  | Text of tone * string
  | Fields of field list  (** Side by side. *)
  | Section of string
  | Token_editor of string
      (** The prompt and the draft as bullets. The cursor stands after it. *)
  | Account of { selected : bool; text : string }

(** The rows of [list] that the window keeps in view. *)
type cursor = {
  first : int;
  last : int;
}

type t = {
  head : row list;
      (** Who is signed in, and what waits for the person. It does not scroll. *)
  list : row list;
      (** The accounts of this person, what they can connect, and what they are
          allowed to do. *)
  cursor : cursor option;
      (** The account that keys act on, with the result of its last check. The
          last account takes the rows after it along, as no key moves further.
          [None] without an account, and while the token is typed. *)
}

val of_model : Model.t -> t
