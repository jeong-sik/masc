open Keeper_chat_types
open Keeper_chat_store_paths
open Keeper_chat_store_row_codec
open Keeper_chat_store_delivery_rules
open Result.Syntax
module Fields = Keeper_chat_store_row_fields
module Delivery = Keeper_chat_delivery_identity

type strict_decode_cause =
  | Invalid_surface of string
  | Unknown_speaker_authority of string
  | Missing_speaker_authority
  | Invalid_row_contract of string
  | Unreadable_file of string

type strict_decode_error =
  { location : string
  ; cause : strict_decode_cause
  }

let cause_to_string = function
  | Invalid_surface detail -> Printf.sprintf "invalid surface field: %s" detail
  | Unknown_speaker_authority label -> Printf.sprintf "unknown speaker_authority %S" label
  | Missing_speaker_authority -> "speaker_id/speaker_name without speaker_authority"
  | Invalid_row_contract detail | Unreadable_file detail -> detail
;;

let strict_decode_error_to_string { location; cause } =
  match cause with
  | Unreadable_file detail -> detail
  | Invalid_surface _
  | Unknown_speaker_authority _
  | Missing_speaker_authority
  | Invalid_row_contract _ -> Printf.sprintf "%s %s" location (cause_to_string cause)
;;

type parsed_line =
  { message : chat_message option
  ; strict_decode_error : strict_decode_cause option
  }

let row_contract result =
  Result.map_error (fun detail -> Invalid_row_contract detail) result
;;

let explained what result = Result.map_error (fun detail -> what ^ ": " ^ detail) result

(* The surface is the row's only typed routing identity. One that does not
   decode cannot be read as "no surface": that would move a connector message
   into unscoped global history. *)
let surface_of row =
  Fields.json "surface" row
  |> Fields.optional Surface_ref.of_json
  |> Result.map_error (fun detail -> Invalid_surface detail)
;;

let slack_bot_of ~role ~surface ~speaker row =
  match Fields.json "surface" row with
  | None -> Ok None
  | Some json ->
    let* bot_id = row_contract (slack_bot_id_of_surface json) in
    (match bot_id with
     | None -> Ok None
     | Some _ ->
       let+ () = check_slack_bot ~role ~surface ~speaker
           ~external_message_id:(Fields.nonblank "external_message_id" row) bot_id
         |> row_contract in
       bot_id)
;;

(* Only a single, explicit false can rule out another writer. A
   permissive read of a malformed marker keeps the text unverified. *)
let slack_secondary_content_of row fields =
  let name = "slack_secondary_content" in
  match Fields.json name row with
  | None -> Ok None
  | Some (`Bool present) ->
    (match List.filter (fun (key, _) -> String.equal key name) fields with
     | [_] -> Ok (Some present)
     | [] | _ :: _ :: _ -> Error (Invalid_row_contract "duplicate slack_secondary_content"))
  | Some _ -> Error (Invalid_row_contract "slack_secondary_content requires a boolean")
;;

(* An unknown authority is not guessed, and an id or a name without one never
   comes from our writer. Either way the row stays, without its speaker. *)
let speaker_of row =
  let speaker_id = Fields.nonblank "speaker_id" row in
  let speaker_name = Fields.nonblank "speaker_name" row in
  match Fields.nonblank "speaker_authority" row, speaker_id, speaker_name with
  | None, None, None -> Ok None
  | None, _, _ -> Error Missing_speaker_authority
  | Some label, _, _ ->
    (match authority_of_label label with
     | Some speaker_authority -> Ok (Some { speaker_id; speaker_name; speaker_authority })
     | None -> Error (Unknown_speaker_authority label))
;;

(* Only the stream writes this field, from a parsed user id, on a line its
   route received from a person; any other value is a broken writer. *)
let dashboard_sender_of ~speaker row =
  let refused detail = Error (Invalid_row_contract ("dashboard_sender " ^ detail)) in
  match Fields.json "dashboard_sender" row with
  | None -> Ok None
  | Some (`String person) ->
    (match speaker with
     | Ok (Some { speaker_authority = Owner; _ }) ->
       (match Authz_types.User_id.of_string person with
        | Ok person -> Ok (Some person)
        | Error error -> refused (Authz_id.error_to_string error))
     | Ok (Some { speaker_authority = Keeper | External | Agent_session; _ }) | Ok None ->
       refused "on a line that is not an owner's"
     (* The speaker's own error is reported, and the field goes with it. *)
     | Error (_ : strict_decode_cause) -> Ok None)
  | Some _ -> refused "is not a string"
;;

(* An absent field is an ordinary row. A value that is not known is not read as
   one: that would show a passive row as conversation. *)
let disposition_of ~role ~mentions ~provenance row =
  match Fields.json "disposition" row with
  | None -> Ok Conversation
  | Some (`String "passive") -> Ok Passive_row
  | Some (`String "fork_exchange") ->
    if mentions = [] && Option.exists is_fork_provenance provenance
    then Ok Fork_exchange
    else Error "channel exchange has no exact delivery or carries mentions"
  | Some (`Assoc _ as reaction) ->
    (* The row is not the message the reaction was put on, so it may not carry
       a message id of its own. *)
    (match role, Fields.nonblank "external_message_id" row with
     | Some Role.User, None ->
       Result.map (fun reaction -> Reaction_row reaction) (reaction_of_json reaction)
     | Some Role.User, Some _ -> Error "a reaction row has no message id of its own"
     | ( (Some (Role.Assistant | Role.System | Role.Tool | Role.Request_failure) | None)
       , (Some _ | None) ) -> Error "a reaction row is a user row")
  | Some other ->
    Error (Printf.sprintf "unknown chat row disposition %s" (Yojson.Safe.to_string other))
;;

(* A quote says how far a conversation has been read, so one that cannot be
   trusted is not read as absent. *)
let passive_quote_of ~role ~disposition row =
  Fields.json "passive_quote" row
  |> Fields.optional (fun quote ->
    match disposition, role with
    | Conversation, Some Role.User -> passive_quote_of_json quote
    | ( Conversation
      , (Some (Role.Assistant | Role.System | Role.Tool | Role.Request_failure) | None) )
    | (Passive_row | Fork_exchange | Reaction_row _), (Some _ | None) ->
      Error "passive_quote belongs only to a conversation user row")
;;

let ends_a_turn (provenance : Delivery.delivery_provenance) =
  Delivery.transcript_slot_equal provenance.transcript_slot Delivery.Terminal_result
;;

let repeats_a_name fields =
  let by_name (left, _) (right, _) = String.compare left right in
  List.compare_lengths fields (List.sort_uniq by_name fields) <> 0
;;

let reply_capture_of ~role ~turn_ref ~provenance ~disposition ~fields row =
  Fields.json "reply_capture" row
  |> Fields.optional (fun capture ->
    let is_conversation =
      match disposition with
      | Ok Conversation -> true
      | Ok (Passive_row | Fork_exchange | Reaction_row _) | Error (_ : string) -> false
    in
    if not
         (is_conversation
          && Option.exists ends_a_turn provenance
          && Option.is_some turn_ref
          && Option.exists (Role.equal Role.Assistant) role)
    then Error "reply capture belongs to a terminal assistant row with a turn"
    else if repeats_a_name fields
    then Error "reply capture row contains duplicate fields"
    else
      Keeper_reply_capture.availability_of_json capture
      |> Result.map_error (fun (_ : string) -> "invalid reply capture metadata"))
;;

let execution_id_of ~provenance fields =
  let* () =
    match provenance with
    | None -> Ok ()
    | Some provenance ->
      validate_delivery_fields ~provenance fields |> explained "invalid delivery row identity"
  in
  execution_id_of_fields fields |> explained "invalid execution identity"
;;

let writes_inside_a_turn (provenance : Delivery.delivery_provenance) =
  Delivery.transcript_slot_is_internal provenance.transcript_slot
;;

(* [drop] reports one defect. The strict reader stops at the row for a defect
   that is a [strict_decode_cause]; for any other the row only loses the
   field. *)
let decode_row ~drop fields =
  let row = Fields.of_list fields in
  let kept = function
    | Ok value -> Some value
    | Error detail ->
      drop detail;
      None
  in
  let kept_field field = Option.join (kept field) in
  let checked result =
    Result.iter_error (fun cause -> drop (cause_to_string cause)) result;
    result
  in
  let role_label = Fields.text "role" row in
  let role = Role.of_label role_label in
  let content = Fields.text "content" row in
  let surface = checked (surface_of row) in
  let speaker = checked (speaker_of row) in
  let slack_bot_id = checked (slack_bot_of ~role
    ~surface:(Option.join (Result.to_option surface)) ~speaker:(Option.join (Result.to_option speaker)) row) in
  let dashboard_sender = checked (dashboard_sender_of ~speaker row) in
  let slack_secondary_content = checked (slack_secondary_content_of row fields) in
  let audio = kept_field (Fields.audio row) in
  let attachments = Fields.attachments row in
  let mentions = List.filter_map kept (Fields.mentions row) in
  let blocks = kept_field (Fields.blocks row) in
  let known_fields = checked (row_contract (validate_row_fields fields)) in
  let turn_ref = kept_field (Fields.turn_ref row) in
  let failure_kind = kept_field (Fields.failure_kind ~role row) in
  let stream_lifecycle = kept_field (Fields.stream_lifecycle row) in
  let approval_lifecycle = kept_field (Fields.approval_lifecycle row) in
  (* This reader only renders, so it carries on without a provenance it cannot
     read. [provenance_of_line] fails its transaction instead: a row skipped
     there would answer "not appended yet" for a delivery already on disk. *)
  let delivery_provenance =
    Delivery.delivery_provenance_of_fields fields
    |> explained "invalid delivery provenance"
    |> kept_field
  in
  let disposition = disposition_of ~role ~mentions ~provenance:delivery_provenance row in
  let kind =
    let* disposition = disposition in
    let+ passive_quote = passive_quote_of ~role ~disposition row in
    disposition, passive_quote
  in
  let reply_capture =
    reply_capture_of
      ~role
      ~turn_ref
      ~provenance:delivery_provenance
      ~disposition:(Result.map fst kind)
      ~fields
      row
    |> row_contract
    |> checked
  in
  let execution_id = kept (execution_id_of ~provenance:delivery_provenance fields) in
  let tool_call_name = Fields.nonblank "tool_call_name" row in
  let strict_decode_error =
    let cause result = Result.fold ~ok:(fun _ -> None) ~error:Option.some result in
    List.find_map
      Fun.id
      [ cause known_fields
      ; cause surface
      ; cause speaker
      ; cause slack_bot_id
      ; cause dashboard_sender
      ; cause slack_secondary_content
      ; cause (row_contract kind)
      ; cause reply_capture
      ]
  in
  let shows_something =
    content <> ""
    || Option.is_some audio
    || Option.is_some attachments
    || Option.exists (fun blocks -> blocks <> []) blocks
    || Option.is_some failure_kind
    (* A Gate row has no sentence of its own. Its phase is what it says, and
       it is the durable record of an effect outside. *)
    || Option.is_some approval_lifecycle
    || Option.exists writes_inside_a_turn delivery_provenance
  in
  let message =
    let open Option.Syntax in
    let refused detail =
      drop detail;
      None
    in
    let* disposition, passive_quote = kept kind in
    let* surface = Result.to_option surface in
    let* execution_id = execution_id in
    let* () =
      if role_label <> "" && shows_something
      then Some ()
      else refused "chat row missing role and readable text/structured payload"
    in
    let* () = Result.to_option known_fields in
    let* role =
      match role with
      | None -> refused (Printf.sprintf "unknown chat row role %S" role_label)
      | Some Role.Tool when Option.is_none tool_call_name ->
        refused "tool chat row missing non-empty tool_call_name"
      | Some (Role.User | Role.Assistant | Role.System | Role.Request_failure | Role.Tool) ->
        role
    in
    let* id =
      match Fields.nonblank "id" row with
      | Some _ as id -> id
      | None -> refused "chat row missing nonblank id"
    in
    (* [encode_line] always writes a float [ts]. A row without one cannot be
       ordered, paged or joined. *)
    let* ts =
      match Fields.float "ts" row with
      | Some _ as ts -> ts
      | None -> refused "chat row missing float ts"
    in
    Some
      { id
      ; role
      ; content
      ; ts
      ; attachments
      ; tool_call_id = Fields.nonblank "tool_call_id" row
      ; execution_id
      ; tool_call_name
      ; surface
      ; conversation_id = Fields.nonblank "conversation_id" row
      ; external_message_id = Fields.nonblank "external_message_id" row
      ; workspace_id = Fields.nonblank "workspace_id" row
      ; sender_workspace_id = Fields.nonblank "sender_workspace_id" row
      ; slack_bot_id = Option.join (Result.to_option slack_bot_id)
      ; slack_secondary_content = Option.join (Result.to_option slack_secondary_content)
      ; dashboard_sender = Option.join (Result.to_option dashboard_sender)
      ; speaker = (match slack_bot_id with
          | Ok _ -> Option.join (Result.to_option speaker)
          | Error _ -> None) (* A damaged bot marker cannot speak as a person. *)
      ; audio
      ; blocks
      ; mentions
      ; turn_ref
      ; reply_capture = Option.join (Result.to_option reply_capture)
      ; failure_kind
      ; stream_lifecycle
      ; approval_lifecycle
      ; delivery_provenance
      ; disposition
      ; passive_quote
      }
  in
  { message; strict_decode_error }
;;

let parse_json_decoded ~file_path json =
  let drop detail =
    report_persistence_read_drop
      ~reason:Read_drop_reason.Invalid_payload
      ~path:file_path
      ~detail
  in
  match json with
  | `Assoc fields -> decode_row ~drop fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    let cause = Invalid_row_contract "chat row must be an object" in
    drop (cause_to_string cause);
    { message = None; strict_decode_error = Some cause }
;;

let parse_line_decoded ~file_path line =
  match Yojson.Safe.from_string line with
  | json -> parse_json_decoded ~file_path json
  | exception Yojson.Json_error detail ->
    report_persistence_read_drop
      ~reason:Read_drop_reason.Json_syntax_error
      ~path:file_path
      ~detail;
    { message = None; strict_decode_error = None }
;;

let parse_line ~file_path line = (parse_line_decoded ~file_path line).message
