(** Shared presentation of a recorded question to native chat surfaces. Its
    secrets were masked before it was recorded, so it is shown as it is.
    [single] is [None] for more than one question. *)
val fallback : Keeper_ask.ask -> string

type format =
  | Markdown
  | Plain  (** Where Markdown marks would show as characters. *)

type question = {
  labels : string list;
  multiple : bool;
  free_text : bool;
  content : string;
}
val single : format:format -> Keeper_ask.ask -> question option
