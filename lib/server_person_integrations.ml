module R = Login_routes
module Client = Runtime_setup_login_client

type calls =
  | Allowed
  | Refused of Runtime_account_access.native_refusal

type model =
  { model : string
  ; efforts : Llm_provider.Reasoning_effort.t list option
  ; thinking_switch : bool
  }

type integration =
  { integration_id : string
  ; display_name : string
  ; models : model list
  ; calls : calls
  ; takes_login : bool
  ; takes_key : bool
  }

(* The posture a call of the client starts with, by the name its default
   configuration reads: a verification starts each client with that
   configuration, and the preview Keeper turn starts Claude Code and Codex
   the same way. *)
let call_posture : Client.client -> Runtime_native_tools.posture = function
  | Client.Claude -> Runtime_native_tools.claude_code_default
  | Client.Codex -> Runtime_native_tools.codex_default
  | Client.Mistral_vibe | Client.Kimi_code | Client.Antigravity_acp ->
    Runtime_native_tools.Native_none
;;

let calls_of client =
  match Runtime_account_access.authorize_native (call_posture client) with
  | Ok () -> Allowed
  | Error refusal -> Refused refusal
;;

(* The models a check can pass with: it asks the account for the model and makes
   the model call a tool. The one to ask first is at the head, since a screen
   checks a new account with the first of the list. *)
let models_of (config : Runtime_schema.config) (provider : Runtime_schema.provider) =
  let service = Runtime_schema.service_of_provider provider in
  let first_asked =
    Option.bind (Runtime_model_services.find service) (fun (row : Runtime_model_services.t) ->
      Option.map
        (fun (step : Runtime_model_services.first_step) -> step.model)
        row.first_step)
  in
  (* What a model takes is asked of each account in the config. A person's
     account runs as this provider, whatever other accounts the service has. *)
  let { Runtime_model_offers.models; unknown_model_efforts = _ } =
    Runtime_model_offers.of_service
      (Llm_provider.Catalog_snapshot.current ())
      { config with providers = [ provider ] }
      service
  in
  let can_be_asked model effort =
    Runtime_person_template.question
      config
      ~template:provider.id
      ~provider_id:provider.id
      { model; effort; thinking = None }
    |> Result.is_ok
  in
  (* Where nobody says which efforts a model takes, an official client is handed
     any of them. A request over HTTP is refused until the table of the service
     lists them, and a person cannot write there. *)
  let efforts_of (offer : Runtime_model_offers.t) =
    match Runtime_model_thinking.offered offer.efforts with
    | Some _ as efforts -> efforts
    | None ->
      if List.exists
           (fun effort -> can_be_asked offer.model (Some effort))
           Llm_provider.Reasoning_effort.all
      then None
      else Some []
  in
  let first, others =
    models
    |> List.filter_map (fun (offer : Runtime_model_offers.t) ->
      if offer.takes_tools && can_be_asked offer.model None
      then
        Some
          { model = offer.model
          ; efforts = efforts_of offer
          ; thinking_switch = offer.thinking_switch
          }
      else None)
    |> List.partition (fun { model; _ } -> Option.equal String.equal (Some model) first_asked)
  in
  first @ others
;;

let of_config (config : Runtime_schema.config) =
  List.filter_map
    (fun (provider : Runtime_schema.provider) ->
      let connected ~calls ~takes_login ~takes_key =
        Some
          { integration_id = provider.id
          ; display_name = provider.display_name
          ; models = models_of config provider
          ; calls
          ; takes_login
          ; takes_key
          }
      in
      if Runtime_account_runtime.http_provider_takes_key provider
      then connected ~calls:Allowed ~takes_login:false ~takes_key:true
      else
        (match Person_login_target.person_client config ~integration_id:provider.id with
         | Error (_ : Person_login_target.person_refusal) -> None
         | Ok client ->
           connected ~calls:(calls_of client) ~takes_login:true ~takes_key:(Client.takes_key client)))
    config.providers
;;

let refusal_code : Runtime_account_access.native_refusal -> string = function
  | Runtime_account_access.Native_unpublished -> "native_unpublished"
  | Runtime_account_access.Native_tools_reach_other_homes (_ : Runtime_native_tools.posture) ->
    "native_tools_reach_other_homes"
  | Runtime_account_access.Native_tools_reach_person_homes (_ : Runtime_native_tools.posture) ->
    "native_tools_reach_person_homes"
  | Runtime_account_access.Person_homes_unread _ -> "person_homes_unread"
;;

let calls_fields = function
  | Allowed -> [ "calls", `String "allowed" ]
  | Refused refusal -> [ "calls", `String "refused"; "refusal", `String (refusal_code refusal) ]
;;

let connect_json ~takes_login ~takes_key =
  let entries =
    (if takes_login then [ `String "login" ] else [])
    @ (if takes_key then [ `String "key" ] else [])
  in
  `List entries
;;

let model_json { model; efforts; thinking_switch } =
  let effort level = `String (Llm_provider.Reasoning_effort.to_string level) in
  `Assoc
    [ "model", `String model
    ; "efforts", Option.fold efforts ~none:`Null ~some:(fun levels -> `List (List.map effort levels))
    ; "thinking_switch", `Bool thinking_switch
    ]
;;

let integration_json { integration_id; display_name; models; calls; takes_login; takes_key } =
  `Assoc
    ([ "integration_id", `String integration_id
     ; "display_name", `String display_name
     ; "connect", connect_json ~takes_login ~takes_key
     ; "models", `List (List.map model_json models)
     ]
     @ calls_fields calls)
;;

type start_note =
  | Access_unpublished
  | No_person_provider
  | No_model of string

(* A provider whose calls are refused for its tools gets no note: a model of
   it would still not be called here. Before the publication every provider
   reads as refused, and that is one note of its own, not the silence of a
   table where every provider offers a model. *)
let start_notes = function
  | [] -> [ No_person_provider ]
  | _ :: _ as integrations ->
    let notes =
      List.filter_map
        (fun { integration_id
             ; display_name = (_ : string)
             ; models
             ; calls
             ; takes_login = (_ : bool)
             ; takes_key = (_ : bool)
             } ->
          match calls, models with
          | Refused Runtime_account_access.Native_unpublished, (_ : model list) ->
            Some Access_unpublished
          | Allowed, [] -> Some (No_model integration_id)
          | Allowed, _ :: _ -> None
          | ( Refused
                Runtime_account_access.(
                  ( Native_tools_reach_other_homes (_ : Runtime_native_tools.posture)
                  | Native_tools_reach_person_homes (_ : Runtime_native_tools.posture)
                  | Person_homes_unread
                      { posture = (_ : Runtime_native_tools.posture); unread = (_ : Unix.error) } ))
            , (_ : model list) ) -> None)
        integrations
    in
    if List.mem Access_unpublished notes then [ Access_unpublished ] else notes
;;

let start_note_to_string = function
  | Access_unpublished ->
    "what people may connect was read before this process published its access, so which \
     provider offers people a model is not known"
  | No_person_provider ->
    "runtime.toml declares no provider that a person signs in to, so people can connect nothing"
  | No_model integration_id ->
    Printf.sprintf
      "%s offers people no model: neither the catalog nor the table of its service in runtime.toml \
       has one that calls tools and states its window"
      integration_id
;;

(* [Server_runtime_setup_actions.config] logs unreadable files itself. *)
let start_lines ~base_path =
  match Server_runtime_setup_actions.config ~base_path with
  | Ok config -> List.map start_note_to_string (start_notes (of_config config))
  | Error
      Server_runtime_setup_actions.(
        Configuration_unavailable
          (Unreadable (_ : string) | Unparsable (_ : Runtime_toml.parse_error list))) -> []
  | Error
      (Server_runtime_setup_actions.(
         ( Invalid_request
         | Unsupported_connection
         | Executable_path_unavailable (_ : Runtime_official_cli_install.path_error) )) as error) ->
    [ Printf.sprintf
        "runtime.toml was not read for what people may connect: %s"
        (Server_runtime_setup_actions.error_message error)
    ]
;;

let read ~base_path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Result.map of_config (Server_runtime_setup_actions.config ~base_path))
;;

let path = "/api/v1/auth/integrations"

let answer ~base_path =
  match read ~base_path with
  | Error error ->
    R.json R.Service_unavailable_503 [ "error", `String (Server_runtime_setup_actions.error_message error) ]
  | Ok integrations ->
    R.json R.Ok_200 [ "integrations", `List (List.map integration_json integrations) ]
;;
