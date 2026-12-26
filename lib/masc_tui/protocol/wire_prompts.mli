(** The prompt catalog, read by [GET /graphql], and what an operator saves for a
    prompt, sent by [POST /graphql]. *)

val prompts_catalog_path : string

type saved_text = {
  node_id : string;  (** [PromptOverride.id], the id the mutation takes. *)
  key : string;
  value : string;
  held_back_reason : string option;
      (** Why the server does not use the text; [None] when it is in force. *)
  default_moved : bool;
      (** The default is not the one the text was written over. *)
  revision : string;
}
(** What an operator saved for a key. *)

type prompt_item = {
  node_id : string;  (** [PromptItem.id], the id the mutation takes. *)
  key : string;
  category : string;
  operator_surface : string;
  description : string;
  effective : string;
  source : Prompts_graphql_t.prompt_source;
  saved : saved_text option;
  revision : string;
  template_variables : string list;
}

type prompts_catalog = {
  prompts : prompt_item list;
  held_back : saved_text list;
      (** The saved texts the server does not use, those of a key no prompt has
          included. *)
}

val prompt_source_text : Prompts_graphql_t.prompt_source -> string
(** The word the prompt detail shows for the source. *)

val decode_prompts_catalog : Yojson.Safe.t -> (prompts_catalog, string) result

(** What an operator writes, with the prompt or the saved text as it was read. *)
type write =
  | Save of { prompt : prompt_item; value : string }
  | Clear of saved_text

val write_key : write -> string

val write_body : write -> Yojson.Safe.t
(** The body names the revision of what was read, so the server writes nothing
    once the texts are others. *)

type write_outcome =
  | Written
  | Moved of prompt_item option
      (** Nothing was written: the texts are not the ones that were read. The
          prompt as it is now, or [None] when no prompt has the key. *)
  | Refused of string
      (** Nothing was written: the server does not take the text, and says why. *)

val decode_write_outcome :
  write -> Yojson.Safe.t -> (write_outcome, string) result
