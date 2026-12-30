(* See keeper_tool_call_row.mli for module rationale. *)

let max_output_len = 4000

type record_kind =
  | Tool_call
  | Lifecycle_event
[@@deriving enumerate]

let record_kind_to_string = function
  | Tool_call -> "tool_call"
  | Lifecycle_event -> "lifecycle_event"
;;

let record_kind_of_string raw =
  List.find_opt
    (fun kind -> String.equal (record_kind_to_string kind) raw)
    all_of_record_kind
;;

let record_kind_field json =
  match Safe_ops.json_member_opt "record_kind" json with
  | None -> Ok Tool_call
  | Some (`String name) ->
    (match record_kind_of_string name with
     | Some kind -> Ok kind
     | None -> Error (Printf.sprintf "record_kind %S is not a record kind" name))
  | Some _ -> Error "record_kind must be a string"
;;

let batch_field = function
  | Agent_core.Tool_contract.Batch_unknown -> None
  | Direct_call -> Some ("direct_call", `Bool true)
  | Scheduled_batch id -> Some ("batch_id", `String (Agent_core.Tool_contract.Batch_id.to_string id))
;;

let batch_of_json json =
  let open Agent_core.Tool_contract in
  match Json_util.assoc_member_opt "direct_call" json, Json_util.assoc_member_opt "batch_id" json with
  | Some (`Bool true), None -> Direct_call
  | None, Some (`String id) ->
    (match Batch_id.of_string id with Some id -> Scheduled_batch id | None -> Batch_unknown)
  | None, (None | Some _) | Some _, (None | Some _) -> Batch_unknown
;;

type call =
  { keeper_name : string
  ; tool_name : string
  ; input : Yojson.Safe.t
  ; output_text : string
  ; duration_ms : float
  ; wire_outcome : Tool_result.tool_call_outcome
  ; record_kind : record_kind
  ; model : string
  ; agent_name : string option
  ; turn_kind : Turn_record.turn_kind option
  ; lane : string option
  ; tool_choice : string option
  ; thinking_enabled : bool option
  ; prompt_fingerprint : string option
  ; execution_id : Ids.Execution_id.t option
  ; tool_observation : Tool_observation.t option
  ; physical_execution_id : Ids.Execution_id.t option
  ; tool_use_id : string option
  ; planned_index : int option
  ; batch : Agent_core.Tool_contract.batch_observation
  ; batch_index : int option
  ; batch_size : int option
  ; execution_mode : Agent_core.Tool_contract.execution_mode option
  ; typed_result : Tool_result.result option
  ; disposition :
      (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition option
  ; file_change_evidence : Keeper_file_change_evidence.t option
  ; file_target : Keeper_file_target.t option
  ; board_action_evidence : (Board_tool_evidence.t, string) result option
  ; execution_evidence : Yojson.Safe.t option
  ; artifact_refs : Tool_output.artifact_ref list
  ; mcp_view : Keeper_mcp_view.t option
  ; mcp_images : Tool_output.artifact_ref list
  ; made_attachments : Agent_core_sha256.t list
  ; trace_id : string option
  ; session_id : string option
  ; turn : int option
  ; keeper_turn_id : int option
  ; task_id : string option
  ; sandbox_profile : string option
  ; endpoint : string option
  ; sandbox_root : string option
  ; sandbox_roots : string list option
  ; network_mode : Keeper_types_profile_sandbox.network_mode option
  ; runtime_profile : string option
  ; answer_source_ids : string list
  ; result_bytes : int option
  ; input_fingerprint : string option
  ; output_fingerprint : string option
  }

(* {1 Optional fields} *)

(* A row leaves out what the call did not say. No field falls back to a turn
   context kept somewhere else: it could name another run of the same keeper,
   and an absent field is the honest one. *)
let field key (encode : _ -> Yojson.Safe.t) value =
  Option.map (fun value -> key, encode value) value
;;

let text key value = field key (fun value -> `String value) value
let count key value = field key (fun value -> `Int value) value

let list key encode = function
  | [] -> None
  | items -> Some (key, `List (List.map encode items))
;;

let nonblank value =
  Option.bind value (fun value ->
    if String.equal (String.trim value) "" then None else Some value)
;;

(* {1 Input and output} *)

(* Each string is cut by itself, and a [masc:blob ...] marker is kept whole.
   Cutting the serialized input went through a marker inside a nested string
   and left its hash, size and type halfway. *)
let mask_and_preview json =
  Observability_redact.redact_input_json json
  |> Observability_redact.preview_json_strings ~max_len:max_output_len
;;

let bound json =
  let serialized = Yojson.Safe.to_string json in
  if String.length serialized > max_output_len
  then `String (Observability_redact.redact_preview ~max_len:max_output_len serialized)
  else json
;;

(* An output that went to the blob store is a marker with JSON inside it.
   Writing that as a string escapes the JSON a second time, so the row holds
   the reference as an object. Other outputs stay strings. *)
let output_json output =
  match Tool_output.decode_from_agent_core output with
  | Tool_output.Decoded reference -> Tool_output.normalized_artifact_ref_to_json reference
  | Tool_output.Not_marker | Tool_output.Invalid_marker _ -> `String output
;;

type input_form =
  | Arguments_input
  | Artifact_reference_input

let input_form_key = "input_form"

let input_form_to_string = function
  | Arguments_input -> "arguments"
  | Artifact_reference_input -> "artifact_reference"
;;

let input_form_of_string = function
  | "arguments" -> Some Arguments_input
  | "artifact_reference" -> Some Artifact_reference_input
  | _ -> None
;;

(* Decided on the raw input. [bound] turns an oversized object into a preview
   string, after which a reserved [_blob] key beside large fields can no longer
   be read off the row. *)
let input_form_field input =
  let form =
    match Tool_output.normalized_artifact_ref_of_json input with
    | Tool_output.Not_normalized_artifact_ref -> Arguments_input
    | Tool_output.Decoded_normalized_artifact_ref _
    | Tool_output.Invalid_normalized_artifact_ref _ -> Artifact_reference_input
  in
  input_form_key, `String (input_form_to_string form)
;;

let recorded_input_form row =
  Option.bind (Safe_ops.json_string_opt input_form_key row) input_form_of_string
;;

(* {1 How the call ended} *)

let disposition call
  : (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition option
  =
  match call.typed_result with
  | Some (Tool_result.Completed _) -> Some (Tool_result.Completed ())
  | Some (Tool_result.Deferred _) -> Some (Tool_result.Deferred ())
  | Some (Tool_result.Failed { Tool_result.class_; _ }) -> Some (Tool_result.Failed class_)
  | None -> call.disposition
;;

(* What failed (a dependency, a policy, the runtime, the workflow, the
   operator), so that nobody has to read it out of the prose. *)
let failure_class = function
  | Tool_result.Failed class_ -> Some class_
  | Tool_result.Completed () | Tool_result.Deferred () -> None
;;

let has_completed call disposition =
  match disposition with
  | Some (Tool_result.Completed ()) -> Some true
  | Some (Tool_result.Deferred () | Tool_result.Failed _) -> Some false
  | None ->
    (match call.wire_outcome with
     | Tool_result.Ok -> Some true
     | Tool_result.Error -> Some false
     | Tool_result.Unknown -> None)
;;

(* {1 Stored artifacts} *)

let artifact_reference reference =
  Tool_output.normalized_artifact_ref_to_json (Tool_output.with_preview reference "")
;;

(* The blob collector keeps what a row names for as long as the row lives. Each
   reference is named once, without its preview. *)
let artifact_refs call =
  let in_result =
    match call.typed_result with
    | None -> []
    | Some result ->
      Tool_result.retained_artifacts result
      @ Tool_output.normalized_artifact_refs_in_json (Tool_result.data result)
  in
  (* A result that went to the model inline is logged as its envelope text, and
     a long one is cut. The manifest is read from the text before the cut, so
     the row names it whatever the length. *)
  let in_output =
    match Tool_output.decode_structured_reference call.output_text with
    | Tool_output.Result_envelope_manifest reference -> [ reference ]
    | Tool_output.No_structured_reference
    | Tool_output.Invalid_structured_handle _
    | Tool_output.Structured_handle _
    | Tool_output.Invalid_result_envelope_manifest _ -> []
  in
  call.artifact_refs @ in_output @ in_result
  |> List.map (fun reference ->
    let json = artifact_reference reference in
    Yojson.Safe.to_string json, json)
  |> List.sort_uniq (fun (left, _) (right, _) -> String.compare left right)
  |> List.map snd
;;

(* Only the host's own carrier of one invocation fills the viewer fields. They
   are never inferred from the output's text, the model's artifacts, remote JSON
   or private receipts. *)
let is_an_invocation call =
  match call.record_kind with
  | Tool_call -> Option.is_some call.execution_id
  | Lifecycle_event -> false
;;

let mcp_view call =
  Option.bind call.mcp_view (fun view ->
    let may_be_shown =
      match call.wire_outcome with
      | Tool_result.Ok -> true
      | Tool_result.Error -> Keeper_mcp_view.mask_only view
      | Tool_result.Unknown -> false
    in
    if is_an_invocation call && may_be_shown then Some view else None)
;;

let mcp_images call =
  match call.wire_outcome with
  | Tool_result.Ok when is_an_invocation call -> call.mcp_images
  | Tool_result.Ok | Tool_result.Error | Tool_result.Unknown -> []
;;

let made_attachments_key = "made_attachments"

let made_attachments_of_row row =
  let id = function
    | `String raw -> Attachment_store.parse_id raw
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
      Error (made_attachments_key ^ " holds an entry that is not an attachment id")
  in
  match row with
  | `Assoc fields ->
    (match List.assoc_opt made_attachments_key fields with
     | None -> Ok []
     | Some (`List items) ->
       List.fold_right
         (fun item acc ->
            Result.bind acc (fun ids -> Result.map (fun id -> id :: ids) (id item)))
         items
         (Ok [])
     | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) ->
       Error (made_attachments_key ^ " is not a list"))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "a tool call row is not an object"
;;

(* {1 Evidence} *)

(* Only the built-in post's completed, Gate-wrapped result can name the
   one-shot approval for that exact tool call. The approval itself and
   the producer metadata stay out of the ledger. *)
let post_fields call =
  match call.record_kind, call.tool_name, call.typed_result with
  | Tool_call, "keeper_surface_post", Some (Tool_result.Completed { tool_name = "keeper_surface_post"; metadata = Some metadata; _ }) ->
      let gate = Safe_ops.json_member_opt "gate" metadata in
      let field key = Option.bind gate (Safe_ops.json_string_opt key) in
      (match field "decision", field "authorization_source", field "approval_id" with
       | Some "allow", Some "one_shot_resolution", Some id when String.trim id <> "" ->
           ["post_approval_ref", `String (Agent_core_sha256.hex id)]
       | _ -> [])
  | Tool_call, "keeper_surface_post", Some (Tool_result.Failed { tool_name = "keeper_surface_post"; effect_disposition; _ }) ->
      ["post_failure_effect", `String (Tool_result.failure_effect_disposition_to_string effect_disposition)]
  | (Tool_call | Lifecycle_event), _, (None | Some (Tool_result.Completed _
      | Tool_result.Failed _ | Tool_result.Deferred _)) -> []
;;

let board_action_evidence call =
  let given =
    match call.board_action_evidence with
    | Some _ as given -> given
    | None ->
      Option.bind call.typed_result (fun result ->
        Board_tool_evidence.of_metadata (Tool_result.metadata result))
  in
  Option.map (Board_tool_evidence.for_tool ~tool_name:call.tool_name) given
;;

let board_evidence_json : _ -> Yojson.Safe.t = function
  | Ok fact -> Board_tool_evidence.to_yojson fact
  | Error _ ->
    `Assoc [ "schema", `String Board_tool_evidence.schema; "kind", `String "invalid" ]
;;

let route_evidence_json_of_tool_io =
  Keeper_tool_call_log_route_evidence.route_evidence_json_of_tool_io ~max_output_len
;;

let runtime_contract call =
  Keeper_runtime_contract.runtime_observability_contract_json_from_fields
    ~keeper_name:call.keeper_name
    ?trace_id:call.trace_id
    ?session_id:call.session_id
    ?keeper_turn_id:call.keeper_turn_id
    ?task_id:call.task_id
    ?sandbox_profile:call.sandbox_profile
    ?sandbox_root:call.sandbox_root
    ?sandbox_roots:call.sandbox_roots
    ?network_mode:call.network_mode
    ?runtime_profile:call.runtime_profile
    ()
;;

(* What the call reached. The endpoint and target name the requested scope even
   when the whole argument object is too large or the call did not settle, so a
   call with an endpoint is read from its unbounded input. *)
let action_radius call ~completed ~input ~unbounded_input ~output =
  if Option.is_none completed && Option.is_none call.endpoint
  then None
  else (
    let error =
      match completed with
      | Some false -> Some output
      | Some true | None -> None
    in
    Some
      (Keeper_runtime_contract.action_radius_json
         ~tool_name:call.tool_name
         ~input:(if Option.is_some call.endpoint then unbounded_input else input)
         ~duration_ms:call.duration_ms
         ?error
         ?sandbox_target:call.sandbox_profile
         ?endpoint:call.endpoint
         ()))
;;

let truncated_to call =
  match call.result_bytes with
  | Some bytes when bytes > max_output_len -> Some max_output_len
  | Some _ | None -> None
;;

(* {1 The row} *)

let names_what_must_last call =
  let holds_artifacts result = not (List.is_empty (Tool_result.retained_artifacts result)) in
  Option.is_some call.tool_observation
  || (not (List.is_empty call.artifact_refs))
  || Option.is_some call.mcp_view
  || (not (List.is_empty call.mcp_images))
  || (not (List.is_empty call.made_attachments))
  || Option.exists holds_artifacts call.typed_result
  || Option.exists Result.is_ok (board_action_evidence call)
;;

let to_json ~ts call : Yojson.Safe.t =
  let unbounded_input = mask_and_preview call.input in
  let input = bound unbounded_input in
  let shown_output = Keeper_mcp_view.observed_text ~recorded:call.output_text call.mcp_view in
  let output =
    Observability_redact.truncate_json_document ~max_len:max_output_len shown_output
  in
  (* Secret-bearing keys are masked before anything reads the evidence. Route
     evidence reads the masked object, which keeps its shape. *)
  let execution_evidence =
    Option.map Observability_redact.redact_input_json call.execution_evidence
  in
  (* One large SSH receipt can turn the diagnostic object into a string
     preview. The process status must still be readable on the next turn. *)
  let command_result, execution_evidence =
    Keeper_command_result.split ~tool:call.tool_name execution_evidence
  in
  let disposition = disposition call in
  let string_of to_string value = `String (to_string value) in
  let answer_source_ids =
    match call.record_kind with
    | Tool_call -> List.sort_uniq String.compare call.answer_source_ids
    | Lifecycle_event -> []
  in
  (* The tool's name stays before the long fields: a reader that wants the rows
     of some tools parses the others no further than their name. *)
  `Assoc
    ([ "ts", `Float ts
     ; "record_kind", `String (record_kind_to_string call.record_kind)
     ; "keeper", `String call.keeper_name
     ; "tool", `String call.tool_name
     ; "input", input
     ; input_form_field call.input
     ; "output", output_json output
     ; "duration_ms", `Float call.duration_ms
     ; "runtime_contract", runtime_contract call
     ]
     @ post_fields call
     @ List.filter_map
         Fun.id
         [ field
             "action_radius"
             Fun.id
             (action_radius
                call
                ~completed:(has_completed call disposition)
                ~input
                ~unbounded_input
                ~output)
         ; field
             "route_evidence"
             Fun.id
             (route_evidence_json_of_tool_io
                ~tool_name:call.tool_name
                ~input
                ~output_text:shown_output
                ~execution_evidence)
           (* At the top, beside the keeper, because every reader looks there:
              none goes down into [runtime_contract] for it. *)
         ; text "agent_name" (nonblank call.agent_name)
         ; (if String.equal call.model ""
            then None
            else
              Some
                ( "model"
                , `String
                    (Boundary_redaction.to_string Boundary_redaction.runtime_model_label) ))
         ; text "runtime_profile" (nonblank call.runtime_profile)
         ; field "turn_kind" (string_of Turn_record.turn_kind_to_string) call.turn_kind
         ; text "lane" call.lane
         ; text "tool_choice" call.tool_choice
         ; field "thinking_enabled" (fun value -> `Bool value) call.thinking_enabled
         ; text "prompt_fingerprint" call.prompt_fingerprint
         ; field "execution_id" (string_of Ids.Execution_id.to_string) call.execution_id
         ; field "tool_observation" Tool_observation.to_yojson call.tool_observation
         ; field
             "physical_execution_id"
             Ids.Execution_id.to_yojson
             call.physical_execution_id
         ; text "tool_use_id" call.tool_use_id
         ; count "planned_index" call.planned_index
         ; batch_field call.batch
         ; count "batch_index" call.batch_index
         ; count "batch_size" call.batch_size
         ; field
             "execution_mode"
             Agent_core.Tool_contract.execution_mode_to_yojson
             call.execution_mode
         ; Some
             ( "wire_outcome"
             , `String (Tool_result.string_of_tool_call_outcome call.wire_outcome) )
         ; field "disposition" (string_of Tool_result.string_of_disposition) disposition
         ; field
             "failure_class"
             (string_of Tool_result.tool_failure_class_to_string)
             (Option.bind disposition failure_class)
         ; field "board_action_evidence" board_evidence_json (board_action_evidence call)
         ; list "artifact_refs" Fun.id (artifact_refs call)
         ; field "mcp_view" Keeper_mcp_view.to_json (mcp_view call)
         ; list "mcp_images" artifact_reference (mcp_images call)
         ; field
             "file_change_evidence"
             Keeper_file_change_evidence.to_yojson
             call.file_change_evidence
         ; field "file_target" Keeper_file_target.to_yojson call.file_target
         ; list
             made_attachments_key
             (string_of Attachment_store.id_of_sha256)
             call.made_attachments
         ; command_result
         ; field
             "execution_evidence"
             (fun evidence ->
                bound
                  (Observability_redact.preview_json_strings
                     ~max_len:max_output_len
                     evidence))
             execution_evidence
         ; text "trace_id" call.trace_id
         ; list "answer_source_ids" (string_of Fun.id) answer_source_ids
         ; text "session_id" call.session_id
         ; count "turn" call.turn
         ; count "keeper_turn_id" call.keeper_turn_id
         ; text "task_id" call.task_id
         ; text "sandbox_profile" call.sandbox_profile
         ; field
             "network_mode"
             (string_of Keeper_types_profile_sandbox.network_mode_to_string)
             call.network_mode
         ; count "result_bytes" call.result_bytes
         ; count "truncated_to" (truncated_to call)
         ; text "input_fingerprint" call.input_fingerprint
         ; text "output_fingerprint" call.output_fingerprint
         ])
;;
