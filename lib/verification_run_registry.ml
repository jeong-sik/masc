type infrastructure_stage =
  | Review_preparation
  | Lookup_surface

type outcome =
  | Approved of { reason : string }
  | Rejected of { reason : string }
  | Infrastructure_unavailable of
      { stage : infrastructure_stage
      ; detail : string
      }
  | Not_reviewed of
      { gate : string
      ; detail : string
      }
  | Commit_failed of { detail : string }
  | Execution_pending of { detail : string }
  | Execution_repair_required of { detail : string }
  | Raised of { detail : string }
  | Review_cancelled of { detail : string }
  | Superseded_by of { authority : string }

type authority_kind =
  | Human_operator_kind
  | System_llm_agent_kind

let authority_kind_to_string = function
  | Human_operator_kind ->
    Masc_domain.completion_authority_kind (Human_operator { operator_id = "" })
  | System_llm_agent_kind ->
    Masc_domain.completion_authority_kind
      (System_llm_agent { agent_run_id = "" })

let authority_kind_of_string label =
  let witnesses = [ Human_operator_kind; System_llm_agent_kind ] in
  match
    List.find_opt
      (fun kind -> String.equal (authority_kind_to_string kind) label)
      witnesses
  with
  | Some kind -> Ok kind
  | None -> Error (Printf.sprintf "unknown authority kind %S" label)

let authority_kind_of_completion_authority = function
  | Masc_domain.Human_operator _ -> Human_operator_kind
  | Masc_domain.System_llm_agent _ -> System_llm_agent_kind
;;

type tool_observation =
  { tool_name : string
  ; input : Yojson.Safe.t
  ; disposition : (unit, unit, unit) Tool_result.disposition
  ; output_excerpt : string
  ; output_truncated : bool
  ; duration_ms : float
  ; finished_at : float
  }

type run_status =
  | Running
  | Completed of
      { outcome : outcome
      ; evaluator_runtime : string option
      ; elapsed_s : float
      ; tools : tool_observation list
      }

type run =
  { verification_id : string
  ; task_id : string
  ; producer : string
  ; authority_kind : authority_kind
  ; authority_actor : string
  ; started_at : float
  ; status : run_status
  }

let tool_observation_to_yojson tool =
  `Assoc
    [ "tool_name", `String tool.tool_name
    ; "input", tool.input
    ; "disposition", `String (Tool_result.string_of_disposition tool.disposition)
    ; "output_excerpt", `String tool.output_excerpt
    ; "output_truncated", `Bool tool.output_truncated
    ; "duration_ms", `Float tool.duration_ms
    ; "finished_at", `Float tool.finished_at
    ]
;;

let tool_observation_of_yojson json =
  let open Result.Syntax in
  let* fields =
    Json_decode_fields.object_fields
      ~context:"tool observation"
      ~required:
        [ "tool_name"
        ; "input"
        ; "disposition"
        ; "output_excerpt"
        ; "output_truncated"
        ; "duration_ms"
        ; "finished_at"
        ]
      json
  in
  let* tool_name = Run_registry_core.Json.string_field "tool_name" fields in
  let* input =
    match List.assoc_opt "input" fields with
    | Some value -> Ok value
    | None -> Error "missing field input"
  in
  let* disposition_wire =
    Run_registry_core.Json.string_field "disposition" fields
  in
  let* disposition = Tool_result.unit_disposition_of_string disposition_wire in
  let* output_excerpt =
    Run_registry_core.Json.string_field "output_excerpt" fields
  in
  let* output_truncated =
    match List.assoc_opt "output_truncated" fields with
    | Some (`Bool value) -> Ok value
    | Some _ -> Error "field output_truncated must be a boolean"
    | None -> Error "missing field output_truncated"
  in
  let* duration_ms = Run_registry_core.Json.float_field "duration_ms" fields in
  let* finished_at = Run_registry_core.Json.float_field "finished_at" fields in
  Ok
    { tool_name
    ; input
    ; disposition
    ; output_excerpt
    ; output_truncated
    ; duration_ms
    ; finished_at
    }
;;

let outcome_label = function
  | Approved _ -> "approved"
  | Rejected _ -> "rejected"
  | Infrastructure_unavailable _ -> "infrastructure_unavailable"
  | Not_reviewed _ -> "not_reviewed"
  | Commit_failed _ -> "commit_failed"
  | Execution_pending _ -> "execution_pending"
  | Execution_repair_required _ -> "execution_repair_required"
  | Raised _ -> "raised"
  | Review_cancelled _ -> "review_cancelled"
  | Superseded_by _ -> "superseded_by"
;;

module Payload = struct
  let infrastructure_stage_to_string = function
    | Review_preparation -> "review_preparation"
    | Lookup_surface -> "lookup_surface"
  ;;

  let infrastructure_stage_of_string = function
    | "review_preparation" -> Ok Review_preparation
    | "lookup_surface" -> Ok Lookup_surface
    | value -> Error (Printf.sprintf "unknown infrastructure stage %S" value)
  ;;

  type registration =
    { task_id : string
    ; producer : string
    ; authority_kind : authority_kind
    ; authority_actor : string
    }

  type completion =
    { outcome : outcome
    ; evaluator_runtime : string option
    ; elapsed_s : float
    ; tools : tool_observation list
    }

  let name = "verification_run_registry"
  let running_noun = "review(s)"
  let restart_reason = "review fibers do not survive server restart"
  let replayed_running_completion = None
  (* Nothing here is large enough to be worth re-reading from disk: this
     registry's live share is under a megabyte. *)
  let shed_registration r = r
  let shed_completion c = c
  let completed_retention = `Latest 64
  let retention_group = None

  let registration_to_yojson registration =
    `Assoc
      [ "task_id", `String registration.task_id
      ; "producer", `String registration.producer
      ; "authority_kind", `String (authority_kind_to_string registration.authority_kind)
      ; "authority_actor", `String registration.authority_actor
      ]
  ;;

  let registration_fields =
    [ "task_id"; "producer"; "authority_kind"; "authority_actor" ]
  ;;

  let registration_of_yojson json =
    let open Result.Syntax in
    let* fields =
      Json_decode_fields.object_fields
        ~context:"registration"
        ~required:registration_fields
        json
    in
    let* task_id = Run_registry_core.Json.string_field "task_id" fields in
    let* producer = Run_registry_core.Json.string_field "producer" fields in
    let* authority_kind_raw =
      Run_registry_core.Json.string_field "authority_kind" fields
    in
    let* authority_kind = authority_kind_of_string authority_kind_raw in
    let* authority_actor =
      Run_registry_core.Json.string_field "authority_actor" fields
    in
    Ok { task_id; producer; authority_kind; authority_actor }
  ;;

  let outcome_fields = function
    | Approved { reason } | Rejected { reason } -> [ "reason", `String reason ]
    | Commit_failed { detail }
    | Execution_pending { detail }
    | Execution_repair_required { detail }
    | Raised { detail }
    | Review_cancelled { detail } ->
      [ "detail", `String detail ]
    | Superseded_by { authority } -> [ "authority", `String authority ]
    | Infrastructure_unavailable { stage; detail } ->
      [ "stage", `String (infrastructure_stage_to_string stage)
      ; "detail", `String detail
      ]
    | Not_reviewed { gate; detail } ->
      [ "gate", `String gate; "detail", `String detail ]
  ;;

  let completion_to_yojson completion =
    let fields =
      [ "outcome", `String (outcome_label completion.outcome)
      ; "elapsed_s", `Float completion.elapsed_s
      ; "tools", `List (List.map tool_observation_to_yojson completion.tools)
      ]
      @ outcome_fields completion.outcome
      @
      match completion.evaluator_runtime with
      | None -> []
      | Some runtime -> [ "evaluator_runtime", `String runtime ]
    in
    `Assoc fields
  ;;

  let completion_of_yojson json =
    let open Result.Syntax in
    let* label = Json_decode_fields.required_string_field json "outcome" in
    let required_detail_fields =
      match label with
      (* [reason] is optional here, not required: rows written before an
         approval carried one have no such field and must still read back. *)
      | "approved" -> Ok []
      | "rejected" -> Ok [ "reason" ]
      | "infrastructure_unavailable" -> Ok [ "stage"; "detail" ]
      | "execution_pending" | "execution_repair_required" | "commit_failed" | "raised" | "review_cancelled" -> Ok [ "detail" ]
      | "not_reviewed" -> Ok [ "gate"; "detail" ]
      | "superseded_by" -> Ok [ "authority" ]
      | other -> Error (Printf.sprintf "unknown verification outcome %S" other)
    in
    let* required_detail_fields = required_detail_fields in
    let optional_detail_fields =
      match label with
      | "approved" -> [ "reason" ]
      | _ -> []
    in
    let* fields =
      Json_decode_fields.object_fields
        ~context:"completion"
        ~required:([ "outcome"; "elapsed_s"; "tools" ] @ required_detail_fields)
        ~optional:("evaluator_runtime" :: optional_detail_fields)
        json
    in
    let* elapsed_s = Run_registry_core.Json.float_field "elapsed_s" fields in
    let* evaluator_runtime =
      Run_registry_core.Json.optional_string_field "evaluator_runtime" fields
    in
    let* tools_json =
      match List.assoc_opt "tools" fields with
      | Some (`List tools) -> Ok tools
      | Some _ -> Error "field tools must be an array"
      | None -> Error "missing field tools"
    in
    let rec parse_tools acc = function
      | [] -> Ok (List.rev acc)
      | tool :: rest ->
        let* tool = tool_observation_of_yojson tool in
        parse_tools (tool :: acc) rest
    in
    let* tools = parse_tools [] tools_json in
    let* outcome =
      match label with
      | "approved" ->
        let* reason =
          Run_registry_core.Json.optional_string_field "reason" fields
        in
        Ok (Approved { reason = Option.value reason ~default:"" })
      | "rejected" ->
        let* reason = Run_registry_core.Json.string_field "reason" fields in
        Ok (Rejected { reason })
      | "infrastructure_unavailable" ->
        let* stage = Run_registry_core.Json.string_field "stage" fields in
        let* stage = infrastructure_stage_of_string stage in
        let* detail = Run_registry_core.Json.string_field "detail" fields in
        Ok (Infrastructure_unavailable { stage; detail })
      | "not_reviewed" ->
        let* gate = Run_registry_core.Json.string_field "gate" fields in
        let* detail = Run_registry_core.Json.string_field "detail" fields in
        Ok (Not_reviewed { gate; detail })
      | "commit_failed" ->
        let* detail = Run_registry_core.Json.string_field "detail" fields in
        Ok (Commit_failed { detail })
      | "execution_pending" ->
        let* detail = Run_registry_core.Json.string_field "detail" fields in
        Ok (Execution_pending {detail})
      | "execution_repair_required" ->
        let* detail = Run_registry_core.Json.string_field "detail" fields in
        Ok (Execution_repair_required {detail})
      | "raised" ->
        let* detail = Run_registry_core.Json.string_field "detail" fields in
        Ok (Raised { detail })
      | "review_cancelled" ->
        let* detail = Run_registry_core.Json.string_field "detail" fields in
        Ok (Review_cancelled { detail })
      | "superseded_by" ->
        let* authority = Run_registry_core.Json.string_field "authority" fields in
        Ok (Superseded_by { authority })
      | other -> Error (Printf.sprintf "unknown verification outcome %S" other)
    in
    Ok { outcome; evaluator_runtime; elapsed_s; tools }
  ;;

  let retired_registration_of_yojson _ = Ok None
end

module Store = Run_registry_core.Make (Payload)

type t = Store.t

let storage_filename = "verification-runs.jsonl"
let create = Store.create
let replay = Store.replay
let max_completed_retained = Store.max_completed_retained
let cut_replay_log = Store.cut_replay_log

let change_observer_fn = Run_registry_core.Observer.make ()

let notify_changed () =
  Run_registry_core.Observer.notify change_observer_fn ~on_failure:(fun exn ->
      Log.Task.warn
        "verification_run_registry change observer failed: %s"
        (Printexc.to_string exn))
;;

let register_running
      t
      ~verification_id
      ~task_id
      ~producer
      ~authority_kind
      ~authority_actor
      ~started_at
  =
  Store.register
    t
    ~id:verification_id
    ~started_at
    ~registration:{ Payload.task_id; producer; authority_kind; authority_actor };
  notify_changed ()
;;

let register_running_if_absent
      t
      ~verification_id
      ~task_id
      ~producer
      ~authority_kind
      ~authority_actor
      ~started_at
  =
  match
    Store.register_if_absent
      t
      ~id:verification_id
      ~started_at
      ~registration:{ Payload.task_id; producer; authority_kind; authority_actor }
  with
  | `Registered ->
    notify_changed ();
    `Registered
  | `Already_exists -> `Already_exists
;;

let mark_completed t ~verification_id ~outcome ~tools ?evaluator_runtime ~elapsed_s () =
  let completion = { Payload.outcome; evaluator_runtime; elapsed_s; tools } in
  match Store.complete t ~id:verification_id ~completion with
  | `Completed -> notify_changed ()
  | `Unknown -> ()
  | `Persistence_failed failure -> raise (Sys_error failure.detail)
;;

type publication_source_error = Store.current_read_error

type publication_error =
  | Expected_not_completed
  | Conflict
  | Current_source_unavailable of publication_source_error
  | Invalid_change of string
  | Publication_failed of Run_registry_core.persistence_failure

let publication_source_error_to_string error =
  Store.source_error_to_string
    ~volatile:"verification registry"
    ~proper:"Verification registry"
    error
;;

let publication_error_to_string = function
  | Expected_not_completed -> "Terminal publication requires a completed expected run"
  | Conflict -> "Verification registry current row differs from the expected original"
  | Current_source_unavailable error -> publication_source_error_to_string error
  | Invalid_change detail -> "Invalid verification publication: " ^ detail
  | Publication_failed failure ->
    let state =
      match failure.Run_registry_core.state with
      | Run_registry_core.Not_persisted -> "not persisted"
      | Run_registry_core.Durability_unknown -> "durability unknown"
    in
    Printf.sprintf "Verification publication failed (%s): %s" state failure.detail
;;

let publish_terminal_confirmed t ~(expected : run) =
  match expected.status with
  | Running -> Error Expected_not_completed
  | Completed completed ->
    let registration =
      { Payload.task_id = expected.task_id
      ; producer = expected.producer
      ; authority_kind = expected.authority_kind
      ; authority_actor = expected.authority_actor
      }
    in
    let completion =
      { Payload.outcome = completed.outcome
      ; evaluator_runtime = completed.evaluator_runtime
      ; elapsed_s = completed.elapsed_s
      ; tools = completed.tools
      }
    in
    let same_original (entry : Store.entry) =
      String.equal entry.id expected.verification_id
      && entry.started_at = expected.started_at
      && entry.registration = registration
    in
    (match
       Store.reconcile_current t ~id:expected.verification_id ~decide:(function
         | None ->
           Ok
             ( Store.Register_original
                 { started_at = expected.started_at
                 ; registration
                 ; completion = Some completion
                 }
             , () )
         | Some entry ->
           if not (same_original entry)
           then Error Conflict
           else (
             match entry.status with
             | Store.Running -> Ok (Store.Complete_original completion, ())
             | Store.Completed current ->
               if current = completion
               then Ok (Store.Confirm_current, ())
               else Error Conflict))
     with
     | Ok () ->
       notify_changed ();
       Ok ()
     | Error (Store.Decision_refused error) -> Error error
     | Error (Store.Current_source_unavailable error) ->
       Error (Current_source_unavailable error)
     | Error (Store.Invalid_change detail) -> Error (Invalid_change detail)
     | Error (Store.Publication_failed failure) -> Error (Publication_failed failure))
;;

(* A tool call's input as an observation carries it: secrets are redacted and
   long strings are previewed. *)
let preview_input input =
  input
  |> Observability_redact.redact_json_value
  |> Observability_redact.preview_json_strings ~max_len:512
;;

let observe_tool_result ~input ~finished_at (result : Tool_result.result) =
  let disposition =
    match result with
    | Tool_result.Completed _ -> Tool_result.Completed ()
    | Tool_result.Deferred _ -> Tool_result.Deferred ()
    | Tool_result.Failed _ -> Tool_result.Failed ()
  in
  let output_excerpt, output_truncated =
    let redacted = Tool_result.message result |> Observability_redact.redact_text in
    Keeper_text_processing.truncate_utf8_prefix
      ~max_bytes:1024
      redacted
  in
  { tool_name = Tool_result.tool_name result
  ; input = preview_input input
  ; disposition
  ; output_excerpt
  ; output_truncated
  ; duration_ms = Tool_result.duration_ms result
  ; finished_at
  }
;;

let run_of_entry (entry : Store.entry) =
  let status =
    match entry.status with
    | Store.Running -> Running
    | Store.Completed completion ->
      Completed
        { outcome = completion.outcome
        ; evaluator_runtime = completion.evaluator_runtime
        ; elapsed_s = completion.elapsed_s
        ; tools = completion.tools
        }
  in
  { verification_id = entry.id
  ; task_id = entry.registration.task_id
  ; producer = entry.registration.producer
  ; authority_kind = entry.registration.authority_kind
  ; authority_actor = entry.registration.authority_actor
  ; started_at = entry.started_at
  ; status
  }
;;

let list_runs t = List.map run_of_entry (Store.list_entries t)
let get t ~verification_id = Option.map run_of_entry (Store.get_metadata t ~id:verification_id)

let status_label = function
  | Running -> "running"
  | Completed { outcome; _ } -> outcome_label outcome
;;

let infrastructure_stage_label = Payload.infrastructure_stage_to_string

let outcome_detail_fields = function
  | Approved { reason } | Rejected { reason } -> [ "reason", `String reason ]
  | Commit_failed { detail }
  | Execution_pending { detail }
  | Execution_repair_required { detail }
  | Raised { detail }
  | Review_cancelled { detail } ->
    [ "detail", `String detail ]
  | Infrastructure_unavailable { stage; detail } ->
    [ "stage", `String (Payload.infrastructure_stage_to_string stage)
    ; "detail", `String detail
    ]
  | Not_reviewed { gate; detail } ->
    [ "gate", `String gate; "detail", `String detail ]
  | Superseded_by { authority } ->
    [ "authority", `String authority ]
;;

let run_to_yojson run =
  let base =
    [ "verification_id", `String run.verification_id
    ; "task_id", `String run.task_id
    ; "producer", `String run.producer
    ; "authority_kind", `String (authority_kind_to_string run.authority_kind)
    ; "authority_actor", `String run.authority_actor
    ; "started_at", `Float run.started_at
    ; "status", `String (status_label run.status)
    ]
  in
  let completion_fields =
    match run.status with
    | Running -> []
    | Completed { outcome; evaluator_runtime; elapsed_s; tools } ->
      let tool_to_yojson tool =
        `Assoc
          [ "tool_name", `String tool.tool_name
          ; "input", tool.input
          ; "disposition", `String (Tool_result.string_of_disposition tool.disposition)
          ; "output_excerpt", `String tool.output_excerpt
          ; "output_truncated", `Bool tool.output_truncated
          ; "duration_ms", `Float tool.duration_ms
          ; "finished_at", `Float tool.finished_at
          ]
      in
      [ "elapsed_s", `Float elapsed_s
      ; "tools", `List (List.map tool_to_yojson tools)
      ]
      @ outcome_detail_fields outcome
      @
      (match evaluator_runtime with
       | None -> []
       | Some runtime -> [ "evaluator_runtime", `String runtime ])
  in
  `Assoc (base @ completion_fields)
;;

let completed_run_of_yojson json =
  let open Result.Syntax in
  let* fields =
    match json with
    | `Assoc fields -> Ok fields
    | _ -> Error "completed run must be an object"
  in
  (* Check envelope uniqueness before splitting. Unknown fields stay with the
     completion and are rejected by its canonical outcome-specific codec. *)
  let* () =
    Json_decode_fields.object_members
      ~context:"completed run"
      ~required:[ "verification_id"; "started_at"; "status" ]
      ~optional:(List.map fst fields)
      fields
  in
  let* verification_id = Run_registry_core.Json.string_field "verification_id" fields in
  let* started_at = Run_registry_core.Json.float_field "started_at" fields in
  let registration_fields, completion_fields =
    List.partition (fun (key, _) -> List.mem key Payload.registration_fields) fields
  in
  let* registration = Payload.registration_of_yojson (`Assoc registration_fields) in
  let completion_fields =
    List.filter_map
      (fun (key, value) ->
        match key with
        | "verification_id" | "started_at" -> None
        | "status" -> Some ("outcome", value)
        | _ -> Some (key, value))
      completion_fields
  in
  let* completion = Payload.completion_of_yojson (`Assoc completion_fields) in
  Ok
    (run_of_entry
       { Store.id = verification_id
       ; started_at
       ; registration
       ; status = Store.Completed completion
       })
;;

module Global = Run_registry_core.Global (struct
    type nonrec t = t

    let initial = create ()
  end)

type global_install_error = Global.install_error = Already_installed

let global = Global.current
let install_global = Global.install
