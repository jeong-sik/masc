open Keeper_chat_types
open Result.Syntax
module Names = Set_util.StringMap

type t = Yojson.Safe.t Names.t

(* The last binding of a name wins in [of_list], so the reversed list keeps the
   first. *)
let of_list fields = Names.of_list (List.rev fields)
let json name row = Names.find_opt name row

let text name row =
  match json name row with
  | Some (`String text) -> text
  | Some _ | None -> ""
;;

let string name row =
  match json name row with
  | Some (`String text) -> Some text
  | Some _ | None -> None
;;

let nonblank name row =
  match json name row with
  | Some (`String text) when not (String_util.is_blank text) -> Some text
  | Some _ | None -> None
;;

let float name row =
  match json name row with
  | Some (`Float value) -> Some value
  | Some _ | None -> None
;;

let optional read = function
  | None -> Ok None
  | Some value -> Result.map Option.some (read value)
;;

(* [refusal] is the text before the label in the error. *)
let labelled ~refusal of_label label =
  match of_label label with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s %S" refusal label)
;;

let audio row =
  match json "audio" row with
  | Some (`Assoc fields) ->
    let clip = of_list fields in
    (match string "token" clip, string "mime" clip with
     | Some token, Some mime ->
       Ok
         (Some
            { token
            ; mime
            ; audio_url = string "audio_url" clip
            ; duration_sec = float "duration_sec" clip
            ; message_text = text "message_text" clip
            ; device_id = string "device_id" clip
            ; expired =
                (match json "expired" clip with
                 | Some (`Bool expired) -> expired
                 | Some _ | None -> false)
            })
     | None, _ | _, None -> Error "audio field missing token/mime")
  | Some _ | None -> Ok None
;;

let attachment = function
  | `Assoc fields ->
    let file = of_list fields in
    let integer name =
      match json name file with
      | Some (`Int value) -> Some value
      | Some _ | None -> None
    in
    let pixels name = Option.bind (integer name) (fun n -> if n >= 0 then Some n else None) in
    (match
       ( text "id" file
       , text "data" file
       , Option.bind (string "type" file) Attachment_store.media_kind_of_string )
     with
     | "", _, _ | _, "", _ | _, _, None -> None
     | id, data, Some att_type ->
       Some
         { id
         ; att_type
         ; name = text "name" file
         ; size = Option.value (integer "size") ~default:0
         ; mime_type = text "mime_type" file
         ; data
         ; width = pixels "width"
         ; height = pixels "height"
         })
  | _ -> None
;;

let attachments row =
  match json "attachments" row with
  | Some (`List entries) ->
    (match List.filter_map attachment entries with
     | [] -> None
     | attachments -> Some attachments)
  | Some _ | None -> None
;;

let mention = function
  | `String name ->
    labelled ~refusal:"empty mention entry" Keeper_identity.Keeper_id.of_string name
  | _ -> Error "non-string mention entry"
;;

let mentions row =
  match json "mentions" row with
  | None -> []
  | Some (`List entries) -> List.map mention entries
  | Some _ -> [ Error "mentions field is not a list" ]
;;

let blocks row =
  json "blocks" row
  |> optional (fun blocks ->
    Keeper_chat_blocks.blocks_of_yojson blocks |> Option.to_result ~none:"invalid blocks field")
;;

let turn_ref row =
  nonblank "turn_ref" row
  |> optional (labelled ~refusal:"invalid turn_ref" Ids.Turn_ref.of_string)
;;

let failure_kind ~role row =
  json "failure_kind" row
  |> optional (function
    | `String kind ->
      (match role with
       | Some Role.Request_failure ->
         labelled
           ~refusal:"unknown failure_kind"
           Keeper_request_failure.Failure_kind.of_wire
           kind
       | Some (Role.User | Role.Assistant | Role.System | Role.Tool) | None ->
         Error "failure_kind present on non-request_failure chat row")
    | _ -> Error "failure_kind field is not a string")
;;

let stream_lifecycle row =
  let rec events read = function
    | [] -> Ok (Some (List.rev read))
    | `String label :: rest ->
      let* event =
        labelled
          ~refusal:"unknown stream_lifecycle event"
          stream_lifecycle_event_of_label
          label
      in
      events (event :: read) rest
    | _ :: _ -> Error "stream_lifecycle contains non-string event"
  in
  match json "stream_lifecycle" row with
  | None | Some (`List []) -> Ok None
  | Some (`List labels) -> events [] labels
  | Some _ -> Error "stream_lifecycle field is not a list"
;;

let artifact_ref json =
  match Tool_output.normalized_artifact_ref_of_json json with
  | Decoded_normalized_artifact_ref artifact -> Ok artifact
  | Not_normalized_artifact_ref ->
    Error "approval lifecycle artifact_ref is not a normalized reference"
  | Invalid_normalized_artifact_ref { detail } -> Error detail
;;

let phase_has_artifact = function
  | Keeper_approval_lifecycle.Approval_requested
  | Approval_resolved_approved
  | Approval_resolved_rejected
  | Approval_continuation_recorded
  | Approval_continuation_failed -> false
  | Approval_replay_applied
  | Approval_replay_applied_with_warning
  | Approval_replay_failed
  | Approval_replay_indeterminate -> true
;;

let approval_of_fields fields =
  let approval = of_list fields in
  match nonblank "approval_id" approval, nonblank "phase" approval with
  | None, _ | _, None -> Error "approval lifecycle is missing approval_id or phase"
  | Some approval_id, Some phase ->
    let* phase =
      labelled
        ~refusal:"unknown approval lifecycle phase"
        Keeper_approval_lifecycle.approval_lifecycle_phase_of_label
        phase
    in
    let* artifact_ref = optional artifact_ref (json "artifact_ref" approval) in
    let* decided_by =
      nonblank "decided_by" approval
      |> optional
           (labelled
              ~refusal:"unknown approval decision source"
              Keeper_approval_lifecycle.decision_source_of_string)
    in
    if phase_has_artifact phase <> Option.is_some artifact_ref
    then Error "approval lifecycle artifact_ref does not match its phase"
    else
      Ok
        { approval_id
        ; tool_name = nonblank "tool_name" approval
        ; held_tool = nonblank "held_tool" approval
        ; phase
        ; artifact_ref
        ; call_summary = nonblank "call_summary" approval
        ; decided_by
        }
;;

let approval_lifecycle row =
  json "approval_lifecycle" row
  |> optional (function
    | `Assoc fields -> approval_of_fields fields
    | _ -> Error "approval_lifecycle field is not an object")
;;
