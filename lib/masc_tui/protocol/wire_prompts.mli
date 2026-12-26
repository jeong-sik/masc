(** Prompt catalog wire codecs: the prompts, where each comes from, and an override. *)

val prompts_path : string

val prompts_catalog_path : string

type prompt_item = {
  key : string;
  category : string;
  operator_surface : string;
  description : string;
  effective : string;
  file_value : string option;
  override_value : string option;
  file_path : string option;
  source : Prompts_graphql_t.prompt_source;
  has_override : bool;
  override_default_moved : bool;
  char_count : int;
  template_variables : string list;
}

type prompt_held_back = {
  key : string;
  bytes : int;
  reason : string;
}

type prompts_catalog = {
  prompts : prompt_item list;
  held_back : prompt_held_back list;
}

val prompt_source_text : Prompts_graphql_t.prompt_source -> string
(** The word the prompt detail shows for the source. *)

val encode_prompt_set : key:string -> value:string -> Yojson.Safe.t

val encode_prompt_clear : key:string -> Yojson.Safe.t

val decode_prompts_catalog : Yojson.Safe.t -> (prompts_catalog, string) result
