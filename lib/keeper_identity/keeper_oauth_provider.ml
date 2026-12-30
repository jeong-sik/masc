(** See keeper_oauth_provider.mli for what this is and what it deliberately
    does not cover. *)

type error =
  | Missing_field of string
  | Empty_field of string
  | Wrong_type of { field : string; expected : string }
  | Unknown_field of string
  | Name_mismatch of { declared : string; file : string }
  | Malformed_toml of string

let error_to_string = function
  | Missing_field field -> Printf.sprintf "%s is required" field
  | Empty_field field -> Printf.sprintf "%s must not be empty" field
  | Wrong_type { field; expected } ->
    Printf.sprintf "%s must be %s" field expected
  | Unknown_field field -> Printf.sprintf "%s is not a field of this file" field
  | Name_mismatch { declared; file } ->
    Printf.sprintf
      "id is %S but the file is named %S; a renamed file must not become a \
       different provider"
      declared
      file
  | Malformed_toml detail -> Printf.sprintf "TOML parse error: %s" detail

type credential_source =
  | Oauth_exchange
  | Github_cli of { hostname : string }
  | No_credential
  | Operator_bearer

type callback =
  | Server_callback
  | Loopback_callback
  | Https_callback
  | Https_or_loopback_callback

type entry =
  | Text of string
  | Callback_url

type setup_step =
  | Type_in of { field : string; button : string option; entry : entry; say : string }
  | Tick of { field : string; say : string }
  | Press of { field : string; say : string }
  | Copy_back of { fields : string list; say : string }

type client_setup = {
  url : string;
  steps : setup_step list;
  limits : string list;
}

type token_endpoint_auth_method =
  | Public_client
  | Client_secret_post
  | Client_secret_basic

type app_requirement = Optional_app | App_id | App_id_and_secret

let app_requirement_fields = function
  | Optional_app -> []
  | App_id -> [ "app_required", `Bool true ]
  | App_id_and_secret -> [ "app_required", `Bool true; "client_secret_required", `Bool true ]
;;

type oauth = {
  app_requirement : app_requirement;
  client_name : string option;
  alternative_client_names : string list;
  token_endpoint_auth_method : token_endpoint_auth_method;
  scopes : string list;
  allow_missing_callback_iss : bool;
}

type category =
  | Communication
  | Planning
  | Documents
  | Design
  | Development
  | Monitoring
  | Data
  | Customers
  | Payments
  | Ai

type t = {
  id : string;
  client_group : string;
  label : string;
  category : category option;
  oauth : oauth;
  keywords : string list;
  mcp_url : string;
  access_token_env : string;
  expires_at_env : string;
  refresh_token_file : string;
  renew_before_sec : int;
  credential_source : credential_source;
  callback : callback;
  client_setup : client_setup option;
  authorize_params : (string * string) list;
  rest : Keeper_rest_surface.t option;
  works_on : Keeper_call_subject.declared list;
  read_tools : string list;
}

open Result.Syntax

(* Every TOML constructor is named once, here. The library's warning 4 asks
   for that at each match; classifying in one place means a new constructor
   is one decision rather than four, and the field readers below match on a
   closed type of our own. *)
type shape =
  | S_string of string
  | S_int of int
  | S_array of Otoml.t list
  | S_other of string

let classify = function
  | Otoml.TomlString value -> S_string value
  | Otoml.TomlInteger value -> S_int value
  | Otoml.TomlArray items -> S_array items
  | Otoml.TomlFloat _ -> S_other "a float"
  | Otoml.TomlBoolean _ -> S_other "a boolean"
  | Otoml.TomlOffsetDateTime _ -> S_other "an offset datetime"
  | Otoml.TomlLocalDateTime _ -> S_other "a local datetime"
  | Otoml.TomlLocalDate _ -> S_other "a local date"
  | Otoml.TomlLocalTime _ -> S_other "a local time"
  | Otoml.TomlTable _ -> S_other "a table"
  | Otoml.TomlInlineTable _ -> S_other "an inline table"
  | Otoml.TomlTableArray _ -> S_other "an array of tables"

let find pairs key = Option.map classify (List.assoc_opt key pairs)

let non_empty ~key value =
  if String.equal (String.trim value) "" then Error (Empty_field key) else Ok value

let string_field pairs key =
  match find pairs key with
  | None -> Error (Missing_field key)
  | Some (S_string value) -> non_empty ~key value
  | Some (S_int _ | S_array _ | S_other _) ->
    Error (Wrong_type { field = key; expected = "a string" })

let int_field pairs key =
  match find pairs key with
  | None -> Error (Missing_field key)
  | Some (S_int value) -> Ok value
  | Some (S_string _ | S_array _ | S_other _) ->
    Error (Wrong_type { field = key; expected = "an integer" })

(* An optional table of plain strings, kept in declaration order so the
   authorize URL a reader sees matches the file they are looking at. *)
let string_table_field pairs key =
  match List.assoc_opt key pairs with
  | None -> Ok []
  | Some (Otoml.TomlTable entries) | Some (Otoml.TomlInlineTable entries) ->
    let rec collect acc = function
      | [] -> Ok (List.rev acc)
      | (name, value) :: rest ->
        (match classify value with
         | S_string text ->
           let* text = non_empty ~key:(key ^ "." ^ name) text in
           collect ((name, text) :: acc) rest
         | S_int _ | S_array _ | S_other _ ->
           Error
             (Wrong_type { field = key ^ "." ^ name; expected = "a string" }))
    in
    collect [] entries
  | Some
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
      | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ) ->
    Error (Wrong_type { field = key; expected = "a table of strings" })

(* An optional array of non-empty strings, absent meaning none. *)
let string_list_field pairs key =
  match find pairs key with
  | None -> Ok []
  | Some (S_array items) ->
    let rec collect acc = function
      | [] -> Ok (List.rev acc)
      | item :: rest ->
        (match classify item with
         | S_string text ->
           let* text = non_empty ~key text in
           collect (text :: acc) rest
         | S_int _ | S_array _ | S_other _ ->
           Error (Wrong_type { field = key; expected = "an array of strings" }))
    in
    collect [] items
  | Some (S_string _ | S_int _ | S_other _) ->
    Error (Wrong_type { field = key; expected = "an array of strings" })

(* A declaration that names another address is a configuration error rather
   than a provider this supports. *)
let https_field pairs key =
  let* value = string_field pairs key in
  match Https_address.of_string value with
  | Some address -> Ok (address :> string)
  | None -> Error (Wrong_type { field = key; expected = Https_address.expected })

(* A server that takes no credential has no token to carry in the clear, and
   one a desktop app opens on this host is reachable only over loopback, where
   nothing sits on the wire between masc and it. Plain http is admitted for
   that case and no other: a non-loopback http server could still have its
   answers replaced on the way. Only these hosts pass, each alone or with a
   port. *)
let is_loopback_http url =
  match Url_text.read_as_written url with
  | None -> false
  | Some uri ->
    (match Uri.scheme uri, Uri.userinfo uri, Uri.host uri with
     | Some "http", None, Some ("127.0.0.1" | "localhost" | "::1") -> true
     | (Some _ | None), (Some _ | None), (Some _ | None) -> false)

(* The id names a file and, through {!t} being private, whatever a caller
   builds from a declaration -- a directory holding the client this provider
   registered, for one. One path component, so that stays true. *)
let single_path_component value =
  not
    (String.equal value ""
     || String.equal value "."
     || String.equal value ".."
     || String.exists (fun c -> Char.equal c '/') value)
;;

(* An optional string, absent meaning the caller's default. *)
let optional_string_field pairs key =
  match find pairs key with
  | None -> Ok None
  | Some (S_string value) -> Result.map Option.some (non_empty ~key value)
  | Some (S_int _ | S_array _ | S_other _) ->
    Error (Wrong_type { field = key; expected = "a string" })

let category_id = function
  | Communication -> "communication"
  | Planning -> "planning"
  | Documents -> "documents"
  | Design -> "design"
  | Development -> "development"
  | Monitoring -> "monitoring"
  | Data -> "data"
  | Customers -> "customers"
  | Payments -> "payments"
  | Ai -> "ai"
;;

let categories =
  [ Communication; Planning; Documents; Design; Development; Monitoring; Data; Customers; Payments; Ai ]
;;

(* A misspelled group is refused: read as absent, it would move the service to
   the end of the list without a word. *)
let category_field pairs =
  let* declared = optional_string_field pairs "category" in
  match declared with
  | None -> Ok None
  | Some id ->
    (match List.find_opt (fun category -> String.equal (category_id category) id) categories with
     | Some category -> Ok (Some category)
     | None ->
       Error
         (Wrong_type
            { field = "category"
            ; expected = "one of " ^ String.concat ", " (List.map category_id categories)
            }))
;;

(* Names a field inside [table] the way the operator sees it in the file. *)
let within table = function
  | Missing_field field -> Missing_field (table ^ "." ^ field)
  | Empty_field field -> Empty_field (table ^ "." ^ field)
  | Wrong_type { field; expected } -> Wrong_type { field = table ^ "." ^ field; expected }
  | Unknown_field field -> Unknown_field (table ^ "." ^ field)
  | (Name_mismatch _ | Malformed_toml _) as err -> err

(* Refuses a key [table] does not read. A top-level key written below the
   table's header lands inside it, so ignoring it would drop that setting
   without a word -- [callback = "https"] there leaves the server callback. *)
let only_fields ~known entries =
  match List.find_opt (fun (name, _) -> not (List.exists (String.equal name) known)) entries with
  | Some (name, _) -> Error (Unknown_field name)
  | None -> Ok ()

(* RFC 6749 section 3.3. A scope-token excludes spaces, quotes and backslashes. *)
let registration_scopes = function
  | None -> Ok []
  | Some value ->
    let tokens = String.split_on_char ' ' value in
    let allowed c = Char.Ascii.is_graphic c && c <> '"' && c <> '\\' in
    if List.for_all (fun s -> s <> "" && String.for_all allowed s) tokens
    then Ok tokens
    else Error (Wrong_type { field = "oauth.scope"; expected = "space-separated OAuth scope tokens" })

let optional_bool_field pairs key =
  match List.assoc_opt key pairs with
  | None -> Ok false
  | Some (Otoml.TomlBoolean b) -> Ok b
  | Some
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
      | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
      | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ) ->
    Error (Wrong_type { field = key; expected = "a boolean" })

(* The name belongs in the RFC 7591 registration body, never in the
   authorization URL. The server advertises only the choices declared by
   the operator, so a login cannot supply arbitrary registration metadata. *)
let registration_keys =
  [ "client_name"
  ; "pre_registered"
  ; "alternative_client_names"
  ; "token_endpoint_auth_method"
  ; "scope"
  ; "allow_missing_callback_iss"
  ]

let registration_fields pairs =
  let* top = optional_string_field pairs "client_name" in
  let* fields =
    match List.assoc_opt "oauth" pairs with
    | None -> Ok []
    | Some (Otoml.TomlTable fields | Otoml.TomlInlineTable fields) -> Ok fields
    | Some
        ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
        | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
        | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
        | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ) ->
      Error (Wrong_type { field = "oauth"; expected = "a table" })
  in
  let in_oauth result = Result.map_error (within "oauth") result in
  let* () = in_oauth (only_fields ~known:registration_keys fields) in
  let* pre_registered = in_oauth (optional_bool_field fields "pre_registered") in
  let* nested = in_oauth (optional_string_field fields "client_name") in
  let* alternatives = in_oauth (string_list_field fields "alternative_client_names") in
  let* method_ = in_oauth (optional_string_field fields "token_endpoint_auth_method") in
  let* token_endpoint_auth_method =
    match method_ with
    | None | Some "none" -> Ok Public_client
    | Some "client_secret_post" -> Ok Client_secret_post
    | Some "client_secret_basic" -> Ok Client_secret_basic
    | Some _ ->
      Error
        (Wrong_type
           { field = "oauth.token_endpoint_auth_method"
           ; expected = "none, client_secret_post or client_secret_basic"
           })
  in
  let* scope = in_oauth (optional_string_field fields "scope") in
  let* scopes = registration_scopes scope in
  let* allow_missing_callback_iss =
    in_oauth (optional_bool_field fields "allow_missing_callback_iss")
  in
  let* name =
    match top, nested with
    | Some _, Some _ ->
      Error (Wrong_type { field = "oauth.client_name"; expected = "absent when client_name is given" })
    | None, None when alternatives <> [] -> Error (Missing_field "oauth.client_name")
    | None, None -> Ok None
    | Some name, None | None, Some name -> Ok (Some (String.trim name))
  in
  let alternatives = List.map String.trim alternatives in
  let names = Option.to_list name @ alternatives in
  if pre_registered && names <> []
  then Error (Wrong_type { field = "oauth.client_name"; expected = "absent for a pre-registered app" })
  else if pre_registered && scopes <> []
  then Error (Wrong_type { field = "oauth.scope"; expected = "scopes saved with the pre-registered app" })
  else if List.exists (String.exists Char.Ascii.is_control) names
  then Error (Wrong_type { field = "oauth.client_name"; expected = "free of control characters" })
  else if List.length names <> List.length (List.sort_uniq String.compare names)
  then Error (Wrong_type { field = "oauth.alternative_client_names"; expected = "distinct names" })
  else
    let app_requirement =
      if not pre_registered then Optional_app
      else match token_endpoint_auth_method with
        | Public_client -> App_id
        | Client_secret_post | Client_secret_basic -> App_id_and_secret
    in
    Ok
      { app_requirement
      ; client_name = name
      ; alternative_client_names = alternatives
      ; token_endpoint_auth_method
      ; scopes
      ; allow_missing_callback_iss
      }

let registration_names (provider : t) =
  Option.to_list provider.oauth.client_name @ provider.oauth.alternative_client_names

let public_mcp_url (provider : t) =
  match provider.credential_source with
  | Github_cli _ -> None
  | Oauth_exchange | No_credential | Operator_bearer ->
    let url = provider.mcp_url in
    (* Only a plain endpoint in the embedded catalog belongs in a copyable
       configuration. Never project a query or fragment, and never a loopback
       http address: it names this host, not a public endpoint. *)
    if Option.is_some (Https_address.of_string url)
       && String.for_all
         (function
           | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' | '/' | ':' -> true
           | _ -> false)
         url
    then Some url
    else None

let registration_name (provider : t) ~default ~requested =
  match requested with
  | None -> Ok (Option.value provider.oauth.client_name ~default)
  | Some name when List.mem name (registration_names provider) -> Ok name
  | Some _ -> Error "Choose a registration client name declared by this provider."

let step_looks = "\"type_in\", \"tick\", \"press\" or \"copy_back\""

(* One [[client_setup.steps]] table. Each look reads only its own keys, so a
   key meant for another look is refused rather than dropped. *)
let setup_step entries =
  let* look = string_field entries "look" in
  let* say = string_field entries "say" in
  let only extra = only_fields ~known:([ "look"; "say" ] @ extra) entries in
  match look with
  | "type_in" ->
    let* () = only [ "field"; "button"; "value"; "value_from" ] in
    let* field = string_field entries "field" in
    let* button = optional_string_field entries "button" in
    let* value = optional_string_field entries "value" in
    let* value_from = optional_string_field entries "value_from" in
    let* entry =
      match value, value_from with
      | Some text, None -> Ok (Text text)
      | None, Some "callback_url" -> Ok Callback_url
      | None, Some _ ->
        Error (Wrong_type { field = "value_from"; expected = "\"callback_url\"" })
      | Some _, Some _ ->
        Error (Wrong_type { field = "value_from"; expected = "absent when value is given" })
      | None, None -> Error (Missing_field "value or value_from")
    in
    Ok (Type_in { field; button; entry; say })
  | "tick" ->
    let* () = only [ "field" ] in
    let* field = string_field entries "field" in
    Ok (Tick { field; say })
  | "press" ->
    let* () = only [ "field" ] in
    let* field = string_field entries "field" in
    Ok (Press { field; say })
  | "copy_back" ->
    let* () = only [ "fields" ] in
    let* fields = string_list_field entries "fields" in
    (match fields with
     | [] -> Error (Missing_field "fields")
     | _ :: _ -> Ok (Copy_back { fields; say }))
  | _ -> Error (Wrong_type { field = "look"; expected = step_looks })

(* [[key]] after [[key]], or an inline array of tables, absent meaning none.
   [read] reads the entries of one table, and what it refuses is told at the
   table's place in the file, [key[1].field]. *)
let table_list_field pairs key read =
  let read_all items =
    let rec collect acc index = function
      | [] -> Ok (List.rev acc)
      | item :: rest ->
        let at = Printf.sprintf "%s[%d]" key index in
        (match item with
         | Otoml.TomlTable fields | Otoml.TomlInlineTable fields ->
           let* one = Result.map_error (within at) (read fields) in
           collect (one :: acc) (index + 1) rest
         | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
         | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
         | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ->
           Error (Wrong_type { field = at; expected = "a table" }))
    in
    collect [] 0 items
  in
  match List.assoc_opt key pairs with
  | None -> Ok []
  | Some (Otoml.TomlTableArray items) | Some (Otoml.TomlArray items) -> read_all items
  | Some
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
      | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) ->
    Error (Wrong_type { field = key; expected = "an array of tables" })

(* An optional [client_setup] table. Its url is the one thing it cannot do
   without; steps alone would tell an operator what to do on a page nobody
   named. *)
let client_setup_field ~read_client_setup ~client_group pairs =
  let key = "client_setup" in
  let declared = List.assoc_opt key pairs in
  let* source =
    match Option.map classify declared with
    | Some (S_string "group") ->
      let path = "identity-client-setup/" ^ client_group ^ ".toml" in
      (match read_client_setup path with
       | Error detail -> Error (Malformed_toml (path ^ ": " ^ detail))
       | Ok None -> Error (Missing_field (key ^ " guide " ^ path))
       | Ok (Some contents) ->
         (match Otoml.Parser.from_string_result contents with
          | Ok table -> Ok (Some table)
          | Error message -> Error (Malformed_toml (path ^ ": " ^ message))))
    | Some (S_string _ | S_array _ | S_int _ | S_other _) | None -> Ok declared
  in
  match source with
  | None -> Ok None
  | Some (Otoml.TomlTable entries) | Some (Otoml.TomlInlineTable entries) ->
    let* () =
      Result.map_error (within key) (only_fields ~known:[ "url"; "steps"; "limits" ] entries)
    in
    let* url = Result.map_error (within key) (https_field entries "url") in
    let* steps = Result.map_error (within key) (table_list_field entries "steps" setup_step) in
    let* limits = Result.map_error (within key) (string_list_field entries "limits") in
    Ok (Some { url; steps; limits })
  | Some
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
      | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ) ->
    Error (Wrong_type { field = key; expected = "a table or \"group\"" })

(* The optional [rest] table. Its errors name a field the way the operator
   sees it, [rest.reads[0].path], and each is one of the declaration's own. *)
let rest_error = function
  | Keeper_rest_surface.Missing_field field -> Missing_field field
  | Keeper_rest_surface.Empty_field field -> Empty_field field
  | Keeper_rest_surface.Wrong_type { field; expected } -> Wrong_type { field; expected }
  | Keeper_rest_surface.Unknown_field field -> Unknown_field field

let rest_field pairs =
  match List.assoc_opt "rest" pairs with
  | None -> Ok None
  | Some table ->
    Result.map Option.some
      (Result.map_error rest_error (Keeper_rest_surface.parse table))

(* One [[works_on]] table. *)
let works_on_table entries =
  let* () = only_fields ~known:[ "label"; "id"; "url"; "opaque" ] entries in
  let* label = string_field entries "label" in
  let* id = string_field entries "id" in
  let* url = optional_string_field entries "url" in
  let* opaque = optional_bool_field entries "opaque" in
  Result.map_error
    (fun { Keeper_call_subject.field; expected } -> Wrong_type { field; expected })
    (Keeper_call_subject.declare ~label ~id ~url ~opaque)

let load_with_setup_reader ~read_client_setup ~file_name ~contents =
  match Otoml.Parser.from_string_result contents with
  | Error message -> Error (Malformed_toml message)
  | Ok (Otoml.TomlTable pairs) ->
    let* () =
      only_fields
        ~known:[ "id"; "client_group"; "label"; "category"; "client_name"; "oauth"; "keywords"
               ; "mcp_url"; "access_token_env"; "expires_at_env"; "refresh_token_file"
               ; "renew_before_sec"; "credential_source"; "credential_source_host"
               ; "callback"; "client_setup"; "authorize_params"; "rest"; "works_on"
               ; "read_tools" ]
        pairs
    in
    let* id = string_field pairs "id" in
    let* () =
      if not (single_path_component id)
      then Error (Wrong_type { field = "id"; expected = "one path component" })
      else if String.equal id file_name
      then Ok ()
      else Error (Name_mismatch { declared = id; file = file_name })
    in
    let* client_group = optional_string_field pairs "client_group" in
    let client_group = Option.value client_group ~default:id in
    let* () =
      if single_path_component client_group
      then Ok ()
      else
        Error (Wrong_type { field = "client_group"; expected = "one path component" })
    in
    let* label = string_field pairs "label" in
    let* category = category_field pairs in
    let* oauth = registration_fields pairs in
    let* keywords = string_list_field pairs "keywords" in
    (* Absent is the OAuth exchange, and every other spelling is an error
       rather than a fallback: a typo here would otherwise send masc looking
       for a token in a place the operator did not name. *)
    let has_oauth_table = Option.is_some oauth.client_name || List.mem_assoc "oauth" pairs in
    let* credential_source =
      let* declared = optional_string_field pairs "credential_source" in
      match declared with
      | None | Some "oauth_exchange" -> Ok Oauth_exchange
      | Some "github_cli" when has_oauth_table ->
        Error (Wrong_type { field = "oauth"; expected = "absent for github_cli" })
      | Some "github_cli" ->
        let* hostname = string_field pairs "credential_source_host" in
        Ok (Github_cli { hostname })
      | Some "no_credential" when has_oauth_table ->
        Error (Wrong_type { field = "oauth"; expected = "absent for no_credential" })
      | Some "no_credential" -> Ok No_credential
      | Some "operator_bearer" when has_oauth_table ->
        Error (Wrong_type { field = "oauth"; expected = "absent for operator_bearer" })
      | Some "operator_bearer" -> Ok Operator_bearer
      | Some _ ->
        Error
          (Wrong_type
             { field = "credential_source"
             ; expected =
                 "\"oauth_exchange\", \"github_cli\", \"no_credential\" or \"operator_bearer\""
             })
    in
    let* mcp_url =
      match credential_source with
      | No_credential ->
        let* url = string_field pairs "mcp_url" in
        if Option.is_some (Https_address.of_string url) || is_loopback_http url
        then Ok url
        else
          Error
            (Wrong_type
               { field = "mcp_url"
               ; expected =
                   Https_address.expected ^ ", or http:// on 127.0.0.1, localhost or [::1]"
               })
      (* A bearer of any origin travels over https only, loopback or not. *)
      | Oauth_exchange | Github_cli _ | Operator_bearer -> https_field pairs "mcp_url"
    in
    let* authorize_params = string_table_field pairs "authorize_params" in
    let* () =
      match List.find_opt (fun (key, _) -> List.mem key registration_keys) authorize_params with
      | None -> Ok ()
      | Some (key, _) -> Error (Wrong_type { field = "authorize_params." ^ key; expected = "under [oauth]" })
    in
    let* client_setup = client_setup_field ~read_client_setup ~client_group pairs in
    (* An unknown policy must not silently use the request scheme. *)
    let* callback =
      let* declared = optional_string_field pairs "callback" in
      match declared with
      | None -> Ok Server_callback
      | Some "loopback" -> Ok Loopback_callback
      | Some "https" -> Ok Https_callback
      | Some "https_or_loopback" -> Ok Https_or_loopback_callback
      | Some _ ->
        Error
          (Wrong_type
             { field = "callback"; expected = "\"loopback\", \"https\", \"https_or_loopback\", or absent" })
    in
    let* access_token_env = string_field pairs "access_token_env" in
    let* expires_at_env = string_field pairs "expires_at_env" in
    let* refresh_token_file = string_field pairs "refresh_token_file" in
    let* renew_before_sec = int_field pairs "renew_before_sec" in
    (* [rest], [works_on] and [read_tools] are read last. A declaration that was
       refused for a reason of its own is refused for that reason still when one
       of them is wrong. *)
    if renew_before_sec < 0
    then Error (Wrong_type { field = "renew_before_sec"; expected = "a non-negative integer" })
    else
      let* rest = rest_field pairs in
      let* works_on = table_list_field pairs "works_on" works_on_table in
      let* read_tools = string_list_field pairs "read_tools" in
      Ok
        { id
        ; client_group
        ; label
        ; category
        ; oauth
        ; keywords
        ; mcp_url
        ; access_token_env
        ; expires_at_env
        ; refresh_token_file
        ; renew_before_sec
        ; credential_source
        ; callback
        ; client_setup
        ; authorize_params
        ; rest
        ; works_on
        ; read_tools
        }
  | Ok
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
      | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
      | Otoml.TomlTableArray _ ) ->
    Error (Wrong_type { field = "top level"; expected = "a table" })

let load ~file_name ~contents =
  load_with_setup_reader
    ~read_client_setup:(fun path -> Ok (Embedded_config.read path))
    ~file_name
    ~contents

type places = {
  token_env : string;
  expiry_env : string;
  refresh_file : string;
}

let places (provider : t) ~account =
  { token_env =
      Keeper_oauth_account.env_name account ~declared:provider.access_token_env
  ; expiry_env = Keeper_oauth_account.env_name account ~declared:provider.expires_at_env
  ; refresh_file =
      Keeper_oauth_account.container_path account ~declared:provider.refresh_token_file
  }

let takes_several_accounts (provider : t) =
  match provider.credential_source with
  (* The operator files one bearer per account, each at its own derived
     place, so accounts stay apart the same way OAuth logins do. *)
  | Oauth_exchange | Operator_bearer -> true
  | Github_cli _ | No_credential -> false
;;

let accepts_account (provider : t) account =
  if takes_several_accounts provider || Keeper_oauth_account.is_default account then Ok ()
  else
    let default = Keeper_oauth_account.to_string Keeper_oauth_account.default in
    match provider.credential_source with
    | Github_cli _ ->
      Error
        (Printf.sprintf "%s uses the Keeper's gh login, which is one account; only %s can attach"
           provider.label default)
    | No_credential ->
      Error
        (Printf.sprintf "%s takes no sign-in, so there is no second account to keep apart; only %s can attach"
           provider.label default)
    | Oauth_exchange | Operator_bearer -> Ok ()
