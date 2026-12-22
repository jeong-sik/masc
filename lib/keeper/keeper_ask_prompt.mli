(** Shared presentation of the original question to native chat surfaces.
    [single] fails if redaction would change any choice label. *)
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
val single :
  redaction:Keeper_secret_redaction.t -> format:format -> Keeper_ask.ask -> question option
