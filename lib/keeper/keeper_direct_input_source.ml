type host_cue = Autonomous_wake | Official_client_resume
type source =
  | Keeper of Keeper_identity.Keeper_id.t
  | Local_request
  | Owner_account of Keeper_input_speaker.external_speaker
  | External of Keeper_input_speaker.external_speaker
  | Guest of Keeper_input_speaker.external_speaker
  | Agent_session of string
  | Host_cue of host_cue
type t =
  { operation_id : Keeper_chat_operation.Operation_id.t
  ; source : source
  ; input_marker : Keeper_input_marker.t
  }

let of_person = function
  | Keeper_input_speaker.Keeper keeper_id -> Keeper keeper_id
  | Keeper_input_speaker.Owner -> Local_request
  | Keeper_input_speaker.Owner_account speaker -> Owner_account speaker
  | Keeper_input_speaker.External speaker -> External speaker
  | Keeper_input_speaker.Guest speaker -> Guest speaker
  | Keeper_input_speaker.Agent_session name -> Agent_session name
;;

let of_admitted_input ~operation_id ~speaker ~input_marker =
  let source = match speaker with
    | Keeper_input_speaker.Person person
    | Keeper_input_speaker.Host_prompt
        (Keeper_input_speaker.Request_sent_again { requested_by = person; _ }) -> of_person person
    | Keeper_input_speaker.Host_prompt (Keeper_input_speaker.Autonomous_wake _) -> Host_cue Autonomous_wake
    | Keeper_input_speaker.Host_prompt Keeper_input_speaker.Official_client_resume -> Host_cue Official_client_resume in
  { operation_id; source; input_marker }
;;

let source_json = function
  | Keeper keeper_id ->
    Keeper_input_speaker.to_json (Keeper_input_speaker.Person (Keeper_input_speaker.Keeper keeper_id))
  | Local_request -> `Assoc [ "kind", `String "local_request" ]
  | Owner_account speaker ->
    Keeper_input_speaker.to_json
      (Keeper_input_speaker.Person (Keeper_input_speaker.Owner_account speaker))
  | External speaker ->
    Keeper_input_speaker.to_json (Keeper_input_speaker.Person (Keeper_input_speaker.External speaker))
  | Guest speaker ->
    Keeper_input_speaker.to_json (Keeper_input_speaker.Person (Keeper_input_speaker.Guest speaker))
  | Agent_session name ->
    Keeper_input_speaker.to_json (Keeper_input_speaker.Person (Keeper_input_speaker.Agent_session name))
  | Host_cue cue ->
    `Assoc
      [ "kind", `String "host_prompt"
      ; "host_prompt", `String (match cue with
          | Autonomous_wake -> "autonomous_wake"
          | Official_client_resume -> "official_client_resume")
      ]
;;

let render source =
  let source_json =
    `Assoc
      [ "operation_id", `String (Keeper_chat_operation.Operation_id.to_string source.operation_id)
      ; "speaker", source_json source.source
      ; "input_marker", `String (Keeper_input_marker.to_string source.input_marker)
      ]
    |> Yojson.Safe.to_string
  in
  let key = Prompt_names.keeper_context_direct_input_source in
  match Prompt_registry.render_prompt_template key [ "source_json", source_json ] with
  | Ok text -> text
  | Error detail -> key ^ ": " ^ detail
;;
