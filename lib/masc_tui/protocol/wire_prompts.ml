open Result.Syntax
module G = Prompts_graphql_t

let prompts_catalog_path = Prompts_graphql_query.get_path

type saved_text = {
  node_id : string;
  key : string;
  value : string;
  held_back_reason : string option;
  default_moved : bool;
  revision : string;
}

type prompt_item = {
  node_id : string;
  key : string;
  category : string;
  operator_surface : string;
  description : string;
  effective : string;
  source : G.prompt_source;
  saved : saved_text option;
  revision : string;
  template_variables : string list;
}

type prompts_catalog = {
  prompts : prompt_item list;
  held_back : saved_text list;
}

let prompt_operator_surface_text = function
  | G.PRIMARY -> "primary"
  | G.FRAGMENT -> "fragment"

let prompt_source_text = function
  | G.OVERRIDE -> "override"
  | G.FILE -> "file"
  | G.MISSING -> "missing"

let saved_text_of (row : G.prompt_override) : saved_text =
  {
    node_id = row.id;
    key = row.key;
    value = row.value;
    held_back_reason = row.held_back_reason;
    default_moved = row.default_moved;
    revision = row.revision;
  }

let prompt_item_of (row : G.prompt_item) : prompt_item =
  {
    node_id = row.id;
    key = row.key;
    category = row.category;
    operator_surface = prompt_operator_surface_text row.operator_surface;
    description = row.description;
    effective = row.effective;
    source = row.source;
    saved = Option.map saved_text_of row.override;
    revision = row.revision;
    template_variables = row.template_variables;
  }

let read_answer of_string json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  match of_string (Yojson.Safe.to_string data) with
  | answer -> Ok answer
  | exception Atdgen_runtime.Oj_run.Error msg ->
      Error ("prompts GraphQL decode failed: " ^ msg)
  | exception Yojson.Json_error msg ->
      Error ("prompts GraphQL JSON error: " ^ msg)

let decode_prompts_catalog json =
  let+ (root : G.query_root) =
    read_answer Prompts_graphql_j.query_root_of_string json
  in
  {
    prompts = List.map prompt_item_of root.prompts.prompts;
    held_back =
      List.filter_map (Option.map saved_text_of) root.prompts.held_back;
  }

type write =
  | Save of { prompt : prompt_item; value : string }
  | Clear of saved_text

let write_key = function
  | Save { prompt; _ } -> prompt.key
  | Clear saved -> saved.key

let write_body = function
  | Save { prompt; value } ->
      Save_prompt_override_graphql_mutation.post_body
        ~expected_revision:prompt.revision ~prompt_id:prompt.node_id ~value
  | Clear saved ->
      Delete_prompt_override_graphql_mutation.post_body
        ~expected_revision:saved.revision ~override_id:saved.node_id

type write_outcome =
  | Written
  | Moved of prompt_item option
  | Refused of string

let moved ({ prompt } : G.prompt_override_moved) =
  Ok (Moved (Option.map prompt_item_of prompt))

let decode_write_outcome write json =
  match write with
  | Save _ -> (
      let* (root : G.save_prompt_override_mutation_root) =
        read_answer Prompts_graphql_j.save_prompt_override_mutation_root_of_string
          json
      in
      match root.save_prompt_override with
      | G.PromptOverrideSaved _ -> Ok Written
      | G.PromptOverrideMoved answer -> moved answer
      | G.PromptOverrideRefused { reason } -> Ok (Refused reason))
  | Clear _ -> (
      let* (root : G.delete_prompt_override_mutation_root) =
        read_answer
          Prompts_graphql_j.delete_prompt_override_mutation_root_of_string json
      in
      match root.delete_prompt_override with
      | G.PromptOverrideDeleted _ -> Ok Written
      | G.PromptOverrideMoved answer -> moved answer
      | G.PromptOverrideRefused { reason } -> Ok (Refused reason))
