open Result.Syntax

type event_wake_kind =
  | Board_signal
  | Board_attention
  | Bootstrap
  | Tool_result_ready
  | Connector_attention
  | Hitl_resolved
  | Ask_answered
  | Task_cancelled
  | Workspace_message
  | Fork_completed
  | Check_run_finished

let all_event_wake_kinds =
  [ Board_signal
  ; Board_attention
  ; Bootstrap
  ; Tool_result_ready
  ; Connector_attention
  ; Hitl_resolved
  ; Ask_answered
  ; Task_cancelled
  ; Workspace_message
  ; Fork_completed
  ; Check_run_finished
  ]

let event_wake_kind_to_string = function
  | Board_signal -> "board_signal"
  | Board_attention -> "board_attention"
  | Bootstrap -> "bootstrap"
  | Tool_result_ready -> "tool_result_ready"
  | Connector_attention -> "connector_attention"
  | Hitl_resolved -> "hitl_resolved"
  | Ask_answered -> "ask_answered"
  | Task_cancelled -> "task_cancelled"
  | Workspace_message -> "workspace_message"
  | Fork_completed -> "fork_completed"
  | Check_run_finished -> "check_run_finished"

let event_wake_kind_of_string = function
  | "board_signal" -> Ok Board_signal
  | "board_attention" -> Ok Board_attention
  | "bootstrap" -> Ok Bootstrap
  | "tool_result_ready" -> Ok Tool_result_ready
  | "connector_attention" -> Ok Connector_attention
  | "hitl_resolved" -> Ok Hitl_resolved
  | "ask_answered" -> Ok Ask_answered
  | "task_cancelled" -> Ok Task_cancelled
  | "workspace_message" -> Ok Workspace_message
  | "fork_completed" -> Ok Fork_completed
  | "check_run_finished" -> Ok Check_run_finished
  | other ->
    Error (Printf.sprintf "causal_origin: unknown wake_kind %S" other)

let equal_event_wake_kind a b =
  String.equal (event_wake_kind_to_string a) (event_wake_kind_to_string b)

type t =
  | Direct_message of
      { channel : string
      ; operation_id : string option
      }
  | Delegated_turn of
      { parent_keeper : string
      ; origin_turn_ref : Ids.Turn_ref.t option
      ; operation_id : string option
      }
  | Patchbay_passage of
      { event_id : string
      ; patch_id : string option
      ; cable_id : string option
      ; origin_turn_ref : Ids.Turn_ref.t option
      }
  | Scheduled of
      { schedule_id : string
      ; occurrence_id : string
      }
  | Verification_followup of
      { task_id : string
      ; verification_id : string
      ; origin_turn_ref : Ids.Turn_ref.t option
      }
  | Delegate_completion of
      { child_keeper : string
      ; operation_id : string
      }
  | Event_wake of
      { wake_kind : event_wake_kind
      ; event_id : string
      }
  | Autonomous_cadence

let equal_opt eq a b =
  match a, b with
  | None, None -> true
  | Some x, Some y -> eq x y
  | Some _, None | None, Some _ -> false

let equal a b =
  match a, b with
  | Direct_message a, Direct_message b ->
    String.equal a.channel b.channel
    && equal_opt String.equal a.operation_id b.operation_id
  | Delegated_turn a, Delegated_turn b ->
    String.equal a.parent_keeper b.parent_keeper
    && equal_opt Ids.Turn_ref.equal a.origin_turn_ref b.origin_turn_ref
    && equal_opt String.equal a.operation_id b.operation_id
  | Patchbay_passage a, Patchbay_passage b ->
    String.equal a.event_id b.event_id
    && equal_opt String.equal a.patch_id b.patch_id
    && equal_opt String.equal a.cable_id b.cable_id
    && equal_opt Ids.Turn_ref.equal a.origin_turn_ref b.origin_turn_ref
  | Scheduled a, Scheduled b ->
    String.equal a.schedule_id b.schedule_id
    && String.equal a.occurrence_id b.occurrence_id
  | Verification_followup a, Verification_followup b ->
    String.equal a.task_id b.task_id
    && String.equal a.verification_id b.verification_id
    && equal_opt Ids.Turn_ref.equal a.origin_turn_ref b.origin_turn_ref
  | Delegate_completion a, Delegate_completion b ->
    String.equal a.child_keeper b.child_keeper
    && String.equal a.operation_id b.operation_id
  | Event_wake a, Event_wake b ->
    equal_event_wake_kind a.wake_kind b.wake_kind
    && String.equal a.event_id b.event_id
  | Autonomous_cadence, Autonomous_cadence -> true
  | ( Direct_message _
    | Delegated_turn _
    | Patchbay_passage _
    | Scheduled _
    | Verification_followup _
    | Delegate_completion _
    | Event_wake _
    | Autonomous_cadence ),
    ( Direct_message _
    | Delegated_turn _
    | Patchbay_passage _
    | Scheduled _
    | Verification_followup _
    | Delegate_completion _
    | Event_wake _
    | Autonomous_cadence ) -> false

let kind_to_string = function
  | Direct_message _ -> "direct_message"
  | Delegated_turn _ -> "delegated_turn"
  | Patchbay_passage _ -> "patchbay_passage"
  | Scheduled _ -> "scheduled"
  | Verification_followup _ -> "verification_followup"
  | Delegate_completion _ -> "delegate_completion"
  | Event_wake _ -> "event_wake"
  | Autonomous_cadence -> "autonomous_cadence"

let origin_turn_ref = function
  | Delegated_turn { origin_turn_ref; _ }
  | Patchbay_passage { origin_turn_ref; _ }
  | Verification_followup { origin_turn_ref; _ } -> origin_turn_ref
  | Direct_message _
  | Scheduled _
  | Delegate_completion _
  | Event_wake _
  | Autonomous_cadence -> None

let opt_field name encode = function
  | Some value -> [ name, encode value ]
  | None -> []

let to_yojson origin : Yojson.Safe.t =
  let kind_field = [ "kind", `String (kind_to_string origin) ] in
  let fields =
    match origin with
    | Direct_message { channel; operation_id } ->
      kind_field
      @ [ "channel", `String channel ]
      @ opt_field "operation_id" (fun v -> `String v) operation_id
    | Delegated_turn { parent_keeper; origin_turn_ref; operation_id } ->
      kind_field
      @ [ "parent_keeper", `String parent_keeper ]
      @ opt_field "origin_turn_ref" Ids.Turn_ref.to_yojson origin_turn_ref
      @ opt_field "operation_id" (fun v -> `String v) operation_id
    | Patchbay_passage { event_id; patch_id; cable_id; origin_turn_ref } ->
      kind_field
      @ [ "event_id", `String event_id ]
      @ opt_field "patch_id" (fun v -> `String v) patch_id
      @ opt_field "cable_id" (fun v -> `String v) cable_id
      @ opt_field "origin_turn_ref" Ids.Turn_ref.to_yojson origin_turn_ref
    | Scheduled { schedule_id; occurrence_id } ->
      kind_field
      @ [ "schedule_id", `String schedule_id
        ; "occurrence_id", `String occurrence_id
        ]
    | Verification_followup { task_id; verification_id; origin_turn_ref } ->
      kind_field
      @ [ "task_id", `String task_id
        ; "verification_id", `String verification_id
        ]
      @ opt_field "origin_turn_ref" Ids.Turn_ref.to_yojson origin_turn_ref
    | Delegate_completion { child_keeper; operation_id } ->
      kind_field
      @ [ "child_keeper", `String child_keeper
        ; "operation_id", `String operation_id
        ]
    | Event_wake { wake_kind; event_id } ->
      kind_field
      @ [ "wake_kind", `String (event_wake_kind_to_string wake_kind)
        ; "event_id", `String event_id
        ]
    | Autonomous_cadence -> kind_field
  in
  `Assoc fields

let require name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "causal_origin: missing field %S" name)

let as_nonempty_string name = function
  | `String value when not (String.equal (String.trim value) "") -> Ok value
  | `String _ -> Error (Printf.sprintf "causal_origin: field %S is empty" name)
  | _ -> Error (Printf.sprintf "causal_origin: field %S is not a string" name)

let opt_nonempty_string name fields =
  match List.assoc_opt name fields with
  | None -> Ok None
  | Some value ->
    let* decoded = as_nonempty_string name value in
    Ok (Some decoded)

let opt_turn_ref name fields =
  match List.assoc_opt name fields with
  | None -> Ok None
  | Some value ->
    (match Ids.Turn_ref.of_yojson value with
     | Ok turn_ref -> Ok (Some turn_ref)
     | Error detail ->
       Error (Printf.sprintf "causal_origin: field %S: %s" name detail))

let of_yojson (json : Yojson.Safe.t) : (t, string) result =
  match json with
  | `Assoc fields ->
    let* kind_json = require "kind" fields in
    let* kind = as_nonempty_string "kind" kind_json in
    let check ~required ~optional =
      Json_decode_fields.object_members
        ~context:("causal_origin." ^ kind)
        ~required:("kind" :: required)
        ~optional
        fields
    in
    (match kind with
     | "direct_message" ->
       let* () = check ~required:[ "channel" ] ~optional:[ "operation_id" ] in
       let* channel_json = require "channel" fields in
       let* channel = as_nonempty_string "channel" channel_json in
       let* operation_id = opt_nonempty_string "operation_id" fields in
       Ok (Direct_message { channel; operation_id })
     | "delegated_turn" ->
       let* () =
         check ~required:[ "parent_keeper" ]
           ~optional:[ "origin_turn_ref"; "operation_id" ]
       in
       let* parent_json = require "parent_keeper" fields in
       let* parent_keeper = as_nonempty_string "parent_keeper" parent_json in
       let* origin_turn_ref = opt_turn_ref "origin_turn_ref" fields in
       let* operation_id = opt_nonempty_string "operation_id" fields in
       Ok (Delegated_turn { parent_keeper; origin_turn_ref; operation_id })
     | "patchbay_passage" ->
       let* () =
         check ~required:[ "event_id" ]
           ~optional:[ "patch_id"; "cable_id"; "origin_turn_ref" ]
       in
       let* event_id_json = require "event_id" fields in
       let* event_id = as_nonempty_string "event_id" event_id_json in
       let* patch_id = opt_nonempty_string "patch_id" fields in
       let* cable_id = opt_nonempty_string "cable_id" fields in
       let* origin_turn_ref = opt_turn_ref "origin_turn_ref" fields in
       Ok (Patchbay_passage { event_id; patch_id; cable_id; origin_turn_ref })
     | "scheduled" ->
       let* () = check ~required:[ "schedule_id"; "occurrence_id" ] ~optional:[] in
       let* schedule_json = require "schedule_id" fields in
       let* schedule_id = as_nonempty_string "schedule_id" schedule_json in
       let* occurrence_json = require "occurrence_id" fields in
       let* occurrence_id = as_nonempty_string "occurrence_id" occurrence_json in
       Ok (Scheduled { schedule_id; occurrence_id })
     | "verification_followup" ->
       let* () =
         check ~required:[ "task_id"; "verification_id" ]
           ~optional:[ "origin_turn_ref" ]
       in
       let* task_json = require "task_id" fields in
       let* task_id = as_nonempty_string "task_id" task_json in
       let* verification_json = require "verification_id" fields in
       let* verification_id =
         as_nonempty_string "verification_id" verification_json
       in
       let* origin_turn_ref = opt_turn_ref "origin_turn_ref" fields in
       Ok (Verification_followup { task_id; verification_id; origin_turn_ref })
     | "delegate_completion" ->
       let* () = check ~required:[ "child_keeper"; "operation_id" ] ~optional:[] in
       let* child_json = require "child_keeper" fields in
       let* child_keeper = as_nonempty_string "child_keeper" child_json in
       let* op_json = require "operation_id" fields in
       let* operation_id = as_nonempty_string "operation_id" op_json in
       Ok (Delegate_completion { child_keeper; operation_id })
     | "event_wake" ->
       let* () = check ~required:[ "wake_kind"; "event_id" ] ~optional:[] in
       let* wake_json = require "wake_kind" fields in
       let* wake_raw = as_nonempty_string "wake_kind" wake_json in
       let* wake_kind = event_wake_kind_of_string wake_raw in
       let* event_id_json = require "event_id" fields in
       let* event_id = as_nonempty_string "event_id" event_id_json in
       Ok (Event_wake { wake_kind; event_id })
     | "autonomous_cadence" ->
       let* () = check ~required:[] ~optional:[] in
       Ok Autonomous_cadence
     | other ->
       Error (Printf.sprintf "causal_origin: unknown kind %S" other))
  | _ -> Error "causal_origin: expected a JSON object"
