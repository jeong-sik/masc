type external_speaker =
  { channel : string
  ; user_id : string option
  ; user_name : string option
  }

type person =
  | Owner
  | Owner_account of external_speaker
  | Keeper of Keeper_identity.Keeper_id.t
  | External of external_speaker
  | Guest of external_speaker
  | Agent_session of string

type request_prefix =
  { bytes : int
  ; digest : Agent_core_sha256.t
  }

type host_prompt =
  | Autonomous_wake of { answered_asks : person list }
  | Official_client_resume
  | Request_sent_again of { requested_by : person; request : request_prefix option }

type t =
  | Host_prompt of host_prompt
  | Person of person

type classification =
  | Absent
  | Present of t
  | Invalid of string
  | Duplicate

let equal_external_speaker left right =
  String.equal left.channel right.channel
  && Option.equal String.equal left.user_id right.user_id
  && Option.equal String.equal left.user_name right.user_name
;;

let equal_person left right =
  match left, right with
  | Owner, Owner -> true
  | Owner_account left, Owner_account right -> equal_external_speaker left right
  | Keeper left, Keeper right -> Keeper_identity.Keeper_id.equal left right
  | External left, External right -> equal_external_speaker left right
  | Guest left, Guest right -> equal_external_speaker left right
  | Agent_session left, Agent_session right -> String.equal left right
  | Owner, (Owner_account _ | Keeper _ | External _ | Guest _ | Agent_session _)
  | Owner_account _, (Owner | Keeper _ | External _ | Guest _ | Agent_session _)
  | Keeper _, (Owner | Owner_account _ | External _ | Guest _ | Agent_session _)
  | External _, (Owner | Owner_account _ | Keeper _ | Guest _ | Agent_session _)
  | Guest _, (Owner | Owner_account _ | Keeper _ | External _ | Agent_session _)
  | Agent_session _, (Owner | Owner_account _ | Keeper _ | External _ | Guest _) -> false
;;

let equal_prefix left right =
  Int.equal left.bytes right.bytes && Agent_core_sha256.equal left.digest right.digest
;;

let equal_host_prompt left right =
  match left, right with
  | Autonomous_wake { answered_asks = left }, Autonomous_wake { answered_asks = right } ->
    List.equal equal_person left right
  | Official_client_resume, Official_client_resume -> true
  | Request_sent_again left, Request_sent_again right ->
    equal_person left.requested_by right.requested_by
    && Option.equal equal_prefix left.request right.request
  | Autonomous_wake _, (Official_client_resume | Request_sent_again _)
  | Official_client_resume, (Autonomous_wake _ | Request_sent_again _)
  | Request_sent_again _, (Autonomous_wake _ | Official_client_resume) -> false
;;

let equal left right =
  match left, right with
  | Person left, Person right -> equal_person left right
  | Host_prompt left, Host_prompt right -> equal_host_prompt left right
  | Person _, Host_prompt _ | Host_prompt _, Person _ -> false
;;

let external_speaker_to_json ~kind { channel; user_id; user_name } =
  `Assoc
    [ "kind", `String kind
    ; "channel", `String channel
    ; "user_id", Json_encode.string_opt user_id
    ; "user_name", Json_encode.string_opt user_name
    ]
;;

let person_to_json = function
  | Owner -> `Assoc [ "kind", `String "owner" ]
  | Owner_account speaker -> external_speaker_to_json ~kind:"owner_account" speaker
  | Keeper keeper_id ->
    `Assoc
      [ "kind", `String "keeper"
      ; "keeper_id", `String (Keeper_identity.Keeper_id.to_string keeper_id)
      ]
  | External speaker -> external_speaker_to_json ~kind:"external" speaker
  | Guest speaker -> external_speaker_to_json ~kind:"guest" speaker
  | Agent_session name ->
    `Assoc [ "kind", `String "agent_session"; "name", `String name ]
;;

let sent_again ~requested_by ~request =
  let prefix =
    { bytes = String.length request; digest = Agent_core_sha256.digest_string request }
  in
  Host_prompt (Request_sent_again { requested_by; request = Some prefix })
;;

(* The original input and the host's answer share a Text in the turn store.
   The checkpoint may keep the answer in further blocks. No delimiter in the
   text says who wrote it. Only a prefix bound at admission can be a request. *)
let split_request request (blocks : Agent_core.Types.content_block list) =
  match request, blocks with
  | Some { bytes; digest }, Agent_core.Types.Text text :: rest
    when bytes <= String.length text
         && Agent_core_sha256.equal digest (Agent_core_sha256.digest_string ~len:bytes text) ->
    let suffix =
      if bytes = String.length text then rest
      else Agent_core.Types.Text (String.sub text bytes (String.length text - bytes)) :: rest
    in
    Some (String.sub text 0 bytes, suffix)
  | ( None, _
    | Some _, []
    | ( Some _
      , Agent_core.Types.(
          ( Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
          | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ ))
        :: _ ) ) -> None
;;

let to_json = function
  | Person person -> person_to_json person
  | Host_prompt (Autonomous_wake { answered_asks }) ->
    `Assoc
      [ "kind", `String "host_prompt"
      ; "host_prompt", `String "autonomous_wake"
      ; "answered_asks", `List (List.map person_to_json answered_asks)
      ]
  | Host_prompt Official_client_resume ->
    `Assoc
      [ "kind", `String "host_prompt"; "host_prompt", `String "official_client_resume" ]
  | Host_prompt (Request_sent_again { requested_by; request }) ->
    let boundary =
      match request with
      | None -> []
      | Some { bytes; digest } ->
        [ "request_bytes", `Int bytes; "request_sha256", `String (Agent_core_sha256.to_hex digest) ]
    in
    `Assoc
      ([ "kind", `String "host_prompt"
       ; "host_prompt", `String "request_sent_again"
       ; "requested_by", person_to_json requested_by
       ]
       @ boundary)
;;

open Result.Syntax

type decode_error =
  | Unknown_kind of string
  | Malformed of string

let decode_error_to_string = function
  | Unknown_kind detail | Malformed detail -> detail
;;

let malformed format = Printf.ksprintf (fun detail -> Error (Malformed detail)) format

let field name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> malformed "input speaker %s is missing" name
;;

let string_field name fields =
  let* value = field name fields in
  match value with
  | `String value -> Ok value
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    malformed "input speaker %s must be a string" name
;;

let tag name fields =
  Json_util.require_field_string ~surface:"input speaker" name fields
  |> Result.map_error (fun detail -> Malformed detail)
;;

let tagged_object = function
  | `Assoc fields ->
    let* kind = tag "kind" fields in
    Ok (kind, fields)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    malformed "input speaker must be a JSON object"
;;

(* Known tags go through [check_fields]. For an unrecognized tag we do not
   know the field set, but a duplicate key is still a broken record. *)
let unknown_kind fields detail =
  let names = List.map fst fields in
  if List.compare_lengths names (List.sort_uniq String.compare names) <> 0
  then malformed "input speaker has duplicate fields"
  else Error (Unknown_kind detail)
;;

(* Every required field is read by its decoder. Reject any additional ones. *)
let check_fields allowed fields =
  Json_util.reject_unknown_fields ~surface:"input speaker" ~allowed fields
  |> Result.map_error (fun detail -> Malformed detail)
;;

let string_option_field name fields =
  let* value = field name fields in
  match value with
  | `Null -> Ok None
  | `String value -> Ok (Some value)
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    malformed "input speaker %s must be a string or null" name
;;

let external_speaker_of_fields fields =
  let* () = check_fields [ "kind"; "channel"; "user_id"; "user_name" ] fields in
  let* channel = string_field "channel" fields in
  let* user_id = string_option_field "user_id" fields in
  let* user_name = string_option_field "user_name" fields in
  Ok { channel; user_id; user_name }
;;

let person_of_fields kind fields =
  match kind with
  | "owner" ->
    let* () = check_fields [ "kind" ] fields in
    Ok Owner
  | "owner_account" ->
    let* speaker = external_speaker_of_fields fields in
    Ok (Owner_account speaker)
  | "keeper" ->
    let* () = check_fields [ "kind"; "keeper_id" ] fields in
    let* raw = string_field "keeper_id" fields in
    (match Keeper_identity.Keeper_id.of_string raw with
     | Some keeper_id when String.equal (Keeper_identity.Keeper_id.to_string keeper_id) raw ->
       Ok (Keeper keeper_id)
     | Some _ | None -> malformed "input speaker keeper_id is not a canonical Keeper id")
  | "external" ->
    let* speaker = external_speaker_of_fields fields in
    Ok (External speaker)
  | "guest" ->
    let* speaker = external_speaker_of_fields fields in
    Ok (Guest speaker)
  | "agent_session" ->
    let* () = check_fields [ "kind"; "name" ] fields in
    let* name = string_field "name" fields in
    Ok (Agent_session name)
  | "host_prompt" -> malformed "a host prompt is not a person"
  | other -> unknown_kind fields (Printf.sprintf "input speaker kind %S is unknown" other)
;;

let answered_asks_of_fields fields =
  let* value = field "answered_asks" fields in
  (* An unrecognized answer makes the whole attribution unavailable. Still
     validate the remaining answers so corruption wins in either order. *)
  let rec loop acc = function
    | [] -> Result.map List.rev acc
    | json :: rest ->
      let* kind, fields = tagged_object json in
      (match person_of_fields kind fields with
       | Ok person -> loop (Result.map (List.cons person) acc) rest
       | Error (Unknown_kind _ as err) -> loop (Error err) rest
       | Error (Malformed _ as err) -> Error err)
  in
  match value with
  | `List answers -> loop (Ok []) answers
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
    malformed "input speaker answered_asks must be a list"
;;

let request_prefix_of_fields fields =
  match List.assoc_opt "request_bytes" fields, List.assoc_opt "request_sha256" fields with
  | None, None -> Ok None
  | Some (`Int bytes), Some (`String raw) when bytes >= 0 ->
    (match Agent_core_sha256.consistent_of_hex_opt raw with
     | Some digest when String.equal raw (Agent_core_sha256.to_hex digest) ->
       Ok (Some { bytes; digest })
     | Some _ | None -> malformed "invalid request_sha256 in input speaker")
  | _ -> malformed "input speaker needs both a nonnegative request_bytes and request_sha256"
;;

let of_json json =
  let* kind, fields = tagged_object json in
  match kind with
  | "host_prompt" ->
    let* host_prompt = tag "host_prompt" fields in
    (match host_prompt with
     | "official_client_resume" ->
       let* () = check_fields [ "kind"; "host_prompt" ] fields in
       Ok (Host_prompt Official_client_resume)
     | "autonomous_wake" ->
       let* () = check_fields [ "kind"; "host_prompt"; "answered_asks" ] fields in
       let* answered_asks = answered_asks_of_fields fields in
       Ok (Host_prompt (Autonomous_wake { answered_asks }))
     | "request_sent_again" ->
       let* () =
         check_fields [ "kind"; "host_prompt"; "requested_by"; "request_bytes"; "request_sha256" ] fields
       in
       let* request = request_prefix_of_fields fields in
       let* requester = field "requested_by" fields in
       let* person_kind, person_fields = tagged_object requester in
       let* requested_by = person_of_fields person_kind person_fields in
       Ok (Host_prompt (Request_sent_again { requested_by; request }))
     | other ->
       unknown_kind fields (Printf.sprintf "input speaker host prompt %S is unknown" other))
  | person_kind ->
    let* person = person_of_fields person_kind fields in
    Ok (Person person)
;;

let metadata speaker = [ Agent_core.Types.Input_speaker.entry (to_json speaker) ]

let classify metadata =
  match Agent_core.Types.Input_speaker.classify metadata with
  | Agent_core.Types.Input_speaker.Absent -> Absent
  | Agent_core.Types.Input_speaker.Duplicate -> Duplicate
  | Agent_core.Types.Input_speaker.Present json ->
    (match of_json json with
     | Ok speaker -> Present speaker
     | Error error -> Invalid (decode_error_to_string error))
;;

let of_ask_responder (responder : Keeper_ask.responder) =
  let account surface =
    { channel = Surface_ref.lane_label surface
    ; user_id = responder.Keeper_ask.actor_id
    ; user_name = responder.Keeper_ask.display_name
    }
  in
  match responder.Keeper_ask.surface with
  | Surface_ref.Dashboard _ -> Owner
  (* [record_exact] in proofs/connector: a press on Slack is recorded only for
     the Keeper's owner. On Discord it is whoever opened the turn. *)
  | Surface_ref.Slack _ as surface -> Owner_account (account surface)
  | ( Surface_ref.Discord _
    | Surface_ref.Webhook _
    | Surface_ref.Agent
    | Surface_ref.Broadcast
    | Surface_ref.Gate _ ) as surface ->
    External (account surface)
;;

let external_speaker_header_value ~kind { channel; user_id; user_name } =
  let optional name = function
    | None -> []
    | Some value -> [ Printf.sprintf "%s=%S" name value ]
  in
  Printf.sprintf
    "%s{%s}"
    kind
    (String.concat
       ","
       ((Printf.sprintf "channel=%S" channel :: optional "user_id" user_id)
        @ optional "user_name" user_name))
;;

let person_header_value = function
  | Owner -> "owner"
  | Owner_account speaker -> external_speaker_header_value ~kind:"owner_account" speaker
  | Keeper keeper_id ->
    Printf.sprintf "keeper:%S" (Keeper_identity.Keeper_id.to_string keeper_id)
  | External speaker -> external_speaker_header_value ~kind:"external" speaker
  | Guest speaker -> external_speaker_header_value ~kind:"guest" speaker
  | Agent_session name -> Printf.sprintf "agent_session:%S" name
;;

let header_value = function
  | Absent -> "unknown"
  | Present (Person person) -> person_header_value person
  | Present (Host_prompt (Autonomous_wake { answered_asks = [] })) ->
    "host:autonomous_wake"
  | Present (Host_prompt (Autonomous_wake { answered_asks })) ->
    Printf.sprintf
      "host:autonomous_wake(answered_asks=%s)"
      (String.concat "," (List.map person_header_value answered_asks))
  | Present (Host_prompt Official_client_resume) -> "host:official_client_resume"
  | Present (Host_prompt (Request_sent_again { requested_by; _ })) ->
    Printf.sprintf
      "host:request_sent_again(requested_by=%s)"
      (person_header_value requested_by)
  | Invalid detail -> Printf.sprintf "invalid(%S)" detail
  | Duplicate -> "duplicate"
;;
