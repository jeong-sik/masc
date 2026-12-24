type category = Starter | Tools_addons | Operations | Pipeline
[@@deriving enumerate]

type output_binding = Chosen_installation [@@deriving enumerate]

type t = {
  order : int;
  category : category;
  short_label : string;
  summary : string;
  output_binding : output_binding option;
}

type error = Invalid_toml of string | Invalid_schema of string

let file_name = "card.toml"

let error_to_string = function
  | Invalid_toml msg -> "invalid_toml: " ^ msg
  | Invalid_schema msg -> "invalid_schema: " ^ msg

(* The names a card file writes for a category and a binding. *)
let category_name = function
  | Starter -> "starter"
  | Tools_addons -> "tools_addons"
  | Operations -> "operations"
  | Pipeline -> "pipeline"

let output_binding_name = function Chosen_installation -> "chosen_installation"

let card_table = "card"
let order_key = "order"
let category_key = "category"
let short_label_key = "short_label"
let summary_key = "summary"
let output_binding_key = "output_binding"

let card_keys =
  [ order_key; category_key; short_label_key; summary_key; output_binding_key ]

let value_kind = function
  | Otoml.TomlString _ -> "string"
  | Otoml.TomlInteger _ -> "integer"
  | Otoml.TomlFloat _ -> "float"
  | Otoml.TomlBoolean _ -> "boolean"
  | Otoml.TomlOffsetDateTime _ -> "offset datetime"
  | Otoml.TomlLocalDateTime _ -> "local datetime"
  | Otoml.TomlLocalDate _ -> "local date"
  | Otoml.TomlLocalTime _ -> "local time"
  | Otoml.TomlArray _ -> "array"
  | Otoml.TomlTable _ -> "table"
  | Otoml.TomlInlineTable _ -> "inline table"
  | Otoml.TomlTableArray _ -> "array of tables"

let schema fmt = Printf.ksprintf (fun msg -> Error (Invalid_schema msg)) fmt
let ( let* ) = Result.bind

let wrong_type key expected value =
  schema "[card].%s must be %s, got %s" key expected (value_kind value)

let expect_string key = function
  | Otoml.TomlString raw -> Ok raw
  | ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
    | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ) as
    other ->
      wrong_type key "a string" other

let expect_text key value =
  let* raw = expect_string key value in
  let text = String.trim raw in
  if String.equal text "" then schema "[card].%s must not be blank" key
  else Ok text

let expect_integer key = function
  | Otoml.TomlInteger value -> Ok value
  | ( Otoml.TomlString _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
    | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ) as
    other ->
      wrong_type key "an integer" other

(* A value of a closed type, read back by the names its type lists. The name
   is compared as written: only free text is trimmed. *)
let expect_one_of ~name all key value =
  let* raw = expect_string key value in
  match List.find_opt (fun v -> String.equal (name v) raw) all with
  | Some v -> Ok v
  | None ->
      schema "[card].%s must be one of %s, got '%s'" key
        (String.concat ", " (List.map name all))
        raw

(* Otoml refuses a key written twice, so a key is only checked against the
   ones a card has. *)
let check_keys entries =
  match
    List.find_opt
      (fun (key, _) -> not (List.exists (String.equal key) card_keys))
      entries
  with
  | Some (key, _) -> schema "unknown key '%s' in [card]" key
  | None -> Ok ()

let parse_card entries =
  let* () = check_keys entries in
  let required key read =
    match List.assoc_opt key entries with
    | None -> schema "missing required key [card].%s" key
    | Some value -> read key value
  in
  let* order = required order_key expect_integer in
  let* category =
    required category_key (expect_one_of ~name:category_name all_of_category)
  in
  let* short_label = required short_label_key expect_text in
  let* summary = required summary_key expect_text in
  let* output_binding =
    match List.assoc_opt output_binding_key entries with
    | None -> Ok None
    | Some value ->
        Result.map Option.some
          (expect_one_of ~name:output_binding_name all_of_output_binding
             output_binding_key value)
  in
  Ok { order; category; short_label; summary; output_binding }

let card_of_value = function
  | Otoml.TomlTable entries -> parse_card entries
  | ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
    | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
    | Otoml.TomlArray _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ) as
    other ->
      schema "[card] must be a table, got %s" (value_kind other)

let parse_toml content =
  match Otoml_strings.parse content with
  | Error msg -> Error (Invalid_toml msg)
  | Ok (Otoml.TomlTable pairs) -> (
      match
        List.find_opt (fun (key, _) -> not (String.equal key card_table)) pairs
      with
      | Some (key, _) ->
          schema "unexpected top-level key '%s'; a card file holds [card] only"
            key
      | None -> (
          match List.assoc_opt card_table pairs with
          | None -> schema "missing required [card] table"
          | Some value -> card_of_value value))
  | Ok
      (( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
       | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
       | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
       | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
       | Otoml.TomlTableArray _ ) as other) ->
      schema "TOML root must be a table, got %s" (value_kind other)
