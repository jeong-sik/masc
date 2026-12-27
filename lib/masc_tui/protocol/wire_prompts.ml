open Json_decode_fields
open Result.Syntax

let prompts_path = "/api/v1/prompts"
let prompts_catalog_path = Prompts_graphql_query.get_path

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

let encode_prompt_set ~key ~value =
  `Assoc
    [
      ("key", `String (String.trim key));
      ("action", `String "set");
      ("value", `String value);
    ]

let encode_prompt_clear ~key =
  `Assoc [ ("key", `String (String.trim key)); ("action", `String "clear") ]

let prompt_operator_surface_text = function
  | Prompts_graphql_t.PRIMARY -> "primary"
  | Prompts_graphql_t.FRAGMENT -> "fragment"

let prompt_source_text = function
  | Prompts_graphql_t.OVERRIDE -> "override"
  | Prompts_graphql_t.FILE -> "file"
  | Prompts_graphql_t.MISSING -> "missing"

let decode_prompt_item (row : Prompts_graphql_t.prompt_item) :
    (prompt_item, string) result =
  let key = String.trim row.key in
  if String.equal key "" then Error "prompts.prompts[].key must not be blank"
  else
    Ok
      {
        key;
        category = row.category;
        operator_surface = prompt_operator_surface_text row.operator_surface;
        description = row.description;
        effective = row.effective;
        file_value = row.file_value;
        override_value = row.override_value;
        file_path =
          (match row.file_path with
          | Some path when not (String.equal (String.trim path) "") -> Some path
          | Some _ | None -> None);
        source = row.source;
        has_override = row.has_override;
        override_default_moved = row.override_default_moved;
        char_count = row.char_count;
        template_variables = row.template_variables;
      }

let decode_prompt_held_back (row : Prompts_graphql_t.prompt_held_back) :
    (prompt_held_back, string) result =
  let key = String.trim row.key in
  if String.equal key "" then Error "prompts.heldBack[].key must not be blank"
  else Ok { key; bytes = row.bytes; reason = row.reason }

let decode_prompts_catalog json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Prompts_graphql_t.query_root) =
    try
      Ok (Prompts_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("prompts GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("prompts GraphQL JSON error: " ^ msg)
  in
  let catalog = root.Prompts_graphql_t.prompts in
  let* prompts =
    List.fold_left
      (fun acc row ->
        let* xs = acc in
        let* decoded = decode_prompt_item row in
        Ok (decoded :: xs))
      (Ok []) catalog.prompts
    |> Result.map List.rev
  in
  let* held_back =
    List.fold_left
      (fun acc row ->
        let* xs = acc in
        let* decoded = decode_prompt_held_back row in
        Ok (decoded :: xs))
      (Ok []) catalog.held_back
    |> Result.map List.rev
  in
  Ok { prompts; held_back }
