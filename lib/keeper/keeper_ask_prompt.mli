(** Shared presentation of the original question to native chat surfaces.
    [single] fails if redaction would change any choice label. *)
val fallback : Keeper_ask.ask -> string
type question = {
  labels : string list;
  multiple : bool;
  free_text : bool;
  content : string;
}
val single : redaction:Keeper_secret_redaction.t -> Keeper_ask.ask -> question option
