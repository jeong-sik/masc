type account =
  | Login
  | Key of { key_file : string }

type error =
  | Key_missing
  | Key_unreadable of Runtime_api_key_file.unreadable
  | Not_made of Runtime_person_template.error

let ( let* ) = Result.bind

let error_to_string = function
  | Key_missing -> Runtime_api_key_file.read_error_to_string Runtime_api_key_file.Key_missing
  | Key_unreadable why ->
    Runtime_api_key_file.read_error_to_string (Runtime_api_key_file.Key_unreadable why)
  | Not_made error -> Runtime_person_template.error_to_string error
;;

let http_provider_takes_key = Runtime_person_template.http_provider_takes_key
let not_made result = Result.map_error (fun error -> Not_made error) result
let not_materialized reason = Error (Not_made (Runtime_person_template.Not_materialized reason))

(* The credential of the provider of the account. It is never the one of the
   template: a person's account runs on no credential of the workspace. *)
let credentials_of = function
  | Login -> Ok None
  | Key { key_file } ->
    (match Runtime_api_key_file.read key_file with
     | Ok (_ : Runtime_api_key_file.key) -> Ok (Some (Runtime_schema.File key_file))
     | Error Runtime_api_key_file.Key_missing -> Error Key_missing
     | Error (Runtime_api_key_file.Key_unreadable why) -> Error (Key_unreadable why))
;;

let of_template
      (config : Runtime_schema.config)
      ~template
      ~provider_id
      ~account_home
      ~account
      asked
  =
  let* question = Runtime_person_template.question config ~template ~provider_id asked |> not_made in
  let provider = question.template in
  let* credentials = credentials_of account in
  match provider.api_format, account_home, account with
  | ( ( Runtime_schema.Messages_api
      | Runtime_schema.Chat_completions_api
      | Runtime_schema.Ollama_api
      | Runtime_schema.Gemini_api
      | Runtime_schema.Vertex_gemini_api )
    , Some (_ : string)
    , (Login | Key _) ) ->
    not_materialized "HTTP provider account has no account home"
  | ( ( Runtime_schema.Messages_api
      | Runtime_schema.Chat_completions_api
      | Runtime_schema.Ollama_api
      | Runtime_schema.Gemini_api
      | Runtime_schema.Vertex_gemini_api )
    , None
    , Login ) ->
    not_materialized "HTTP provider account requires an API key"
  | Runtime_schema.Vertex_gemini_api, None, Key _ ->
    not_materialized
      "vertex-gemini uses Google Application Default Credentials and cannot run as a person API \
       key account"
  | ( ( Runtime_schema.Messages_api
      | Runtime_schema.Chat_completions_api
      | Runtime_schema.Ollama_api
      | Runtime_schema.Gemini_api )
    , None
    , Key _ ) ->
    (match
       Authz_types.Provider_account_id.of_string provider_id,
       Authz_types.Integration_id.of_string template
     with
     | Error _, _ -> not_materialized "person HTTP account provider_id is invalid"
     | _, Error _ -> not_materialized "person HTTP account integration_id is invalid"
     | Ok provider_account_id, Ok integration_id ->
       let* runtime =
         Runtime_person_template.materialize_person_binding
           config
           question
           ~provider_account_id
           ~integration_id
           ~account_home:None
         |> not_made
       in
       (* Execution stays strictly [seal_person_api] without credentials; preserve
          the verified key-file path on the metadata provider field for callers
          inspecting [of_template]'s account binding. *)
       Ok { runtime with provider = { runtime.provider with credentials } })
  | ( ( Runtime_schema.Codex_app_server_runtime
      | Runtime_schema.Claude_code_runtime
      | Runtime_schema.Acp_runtime )
    , None
    , (Login | Key _) ) ->
    not_materialized "official client account requires an account home"
  | ( ( Runtime_schema.Codex_app_server_runtime
      | Runtime_schema.Claude_code_runtime
      | Runtime_schema.Acp_runtime )
    , Some (_ : string)
    , (Login | Key _) ) ->
    let provider = { provider with id = provider_id; account_home; credentials; enabled = true } in
    Runtime_instance.of_binding { config with providers = [ provider ] } question.binding
    |> Runtime_person_template.checked config question
    |> not_made
;;
