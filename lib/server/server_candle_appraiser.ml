module A = Candle_appraisal
module Intent = Candle_appraisal_intent
module Laws = Candle_payout_laws
module Exact = Lane_addon_exact
module Runs = Exact_lane_run_registry
open Result.Syntax
let tool_name = "candle_appraise"
let resolve ~config ~reserved =
  let snapshot = Lane_addon_exports.tool_export_snapshot ~config
    ~access:Lane_addon_sources.Operator_configuration ~reserved in
  match List.find_opt (fun (conflict : Lane_addon_tool_export.conflict) ->
    String.equal conflict.name tool_name) snapshot.conflicts with
  | Some conflict -> Error (Lane_addon_tool_export.conflict_to_string conflict)
  | None ->
    match List.find_opt (fun (export : Lane_addon_exports.tool_export) ->
      String.equal export.tool.name tool_name) snapshot.exports with
    | Some export -> Ok export
    | None -> Error (match Lane_addon_unready.summary
        (Lane_addon_unready.declaring ~name:tool_name snapshot.unready) with
      | Some reason -> reason
      | None -> "No attached Add-on provides candle_appraise")
let available ~config () =
  Result.map (fun _ -> ())
    (resolve ~config ~reserved:(Unified_tool_registry.reserved_tool_names ()))
let await_decided ~config = Lane_addon_configuration_pass.await_declared_tool ~config ~name:tool_name
let declaration_change_probe ~config () =
  let current () =
    resolve ~config ~reserved:(Unified_tool_registry.reserved_tool_names ())
    |> Result.to_option in
  let previous = ref (current ()) in
  fun () -> match current () with
    | None -> false
    | Some export ->
      let changed = match !previous with
        | None -> true
        | Some prior -> not (Lane_addon_tool_export.equal_owner prior.owner export.owner) in
      previous := Some export;
      changed
let prompt_key = function
  | A.Grade _ -> Prompt_names.candle_appraiser_grade
  | A.Relation _ -> Prompt_names.candle_appraiser_relation
  | A.Weights _ -> Prompt_names.candle_appraiser_weights

type state = Absent | Pending | Finished of Exact.final
let state_of_json intent json =
  let context = "Candle Add-on reply" in
  let* fields = Candle_json.object_fields ~context json in
  let* id, fields = Candle_json.field ~context "request_id" Candle_json.as_non_blank fields in
  let* () = if String.equal id (Intent.request_id intent) then Ok ()
    else Error "Candle Add-on replied for a different original request" in
  let* state, fields = Candle_json.field ~context "state" Candle_json.as_string fields in
  let* state, fields = match state with
    | "absent" -> Ok (Absent, fields)
    | "pending" -> Ok (Pending, fields)
    | "finished" ->
      let* result, fields = Candle_json.field ~context "result"
        (Exact.final_of_json ~schema:(A.schema (Intent.request intent))) fields in
      Ok (Finished result, fields)
    | _ -> Error "Unknown Candle Add-on reply state" in
  let* () = Candle_json.finish ~context fields in
  Ok state
let read_reply intent (reply : Mcp_protocol.Mcp_types.tool_result) =
  match reply.is_error with
  | Some true -> Error (A.Transport_unavailable (Agent_core.Mcp.text_of_tool_result reply))
  | None | Some false ->
    let* json = match reply.structured_content with
      | None -> Error (A.Invalid_response "Candle Add-on reply has no structured content")
      | Some json -> Ok json in
    state_of_json intent json |> Result.map_error (fun detail -> A.Invalid_response detail)
let call_error = function
  | Lane_addon_exports.Unavailable detail | Lane_addon_exports.Outcome_unknown detail ->
    (* A lost RPC is not a lost judgment. A later pass reads the same intent
       first; only an authoritative [absent] permits its idempotent submission. *)
    A.Transport_unavailable detail
  | Lane_addon_exports.Host_refusal refusal ->
    match refusal with
    | Lane_addon_call_context.Unavailable detail | Activity_unobserved detail -> A.Transport_unavailable detail
    | Rejected detail | Activity_disabled detail -> A.Execution_rejected detail
let refusal_detail = function
  | Exact.Input_capacity -> "Candle appraisal input exceeds provider capacity"
  | Context_overflow -> "Candle appraisal context overflow"
  | Invalid_request -> "Candle appraisal input refused"
  | Request_body_refused -> "Candle appraisal request body refused"
let usage (value : Exact.usage) : Runs.usage =
  {input_tokens=value.input_tokens;output_tokens=value.output_tokens;
   cache_creation_input_tokens=0;cache_read_input_tokens=0;cost_usd=None}
(* The Candle worker's host_request projection, from this original snapshot.
   This host-owned lookup never changes the worker request or dispatches. *)
let exact_request intent =
  let snapshot=Intent.to_worker_request intent in
  Exact.request_of_json (`Assoc ["kind",`String "exact_output";
    "request_id",`String (Intent.request_id intent);"output",`String (A.stage (Intent.request intent));
    "messages",`List [`Assoc ["role",`String "user";"text",Yojson.Safe.Util.member "prompt" snapshot]];
    "schema",Yojson.Safe.Util.member "schema" snapshot])
(* Hands a retained attempt over if the worker does not have it, and reads how
   it stands. Whatever keeps its ending from being read leaves it [Unanswered]:
   the next call finds the same attempt. *)
let look_at ~registry ~base_path ~call ~slot_endings ~observe_slots intent =
  let request = Intent.request intent in
  let run_id = Intent.request_id intent in
  let started_at = match Runs.get registry ~run_id with
    | Some run -> run.started_at
    | None ->
      let started_at = Time_compat.now () in
      Runs.register_running registry ~run_id ~lane:Runs.Candle_appraiser ~actor:base_path ~started_at
        ~input:(Runs.Exact_input (Intent.to_worker_request intent));
      started_at in
  let invoke arguments =
    let* reply = call ~arguments |> Result.map_error call_error in
    read_reply intent reply in
  let complete ?usage ~slot outcome result =
    let output = `Assoc ["result", result; "semantic_verification", `String "not_performed"] in
    let same_receipt ~recorded_outcome ~recorded_output ~recorded_slot ~recorded_usage =
      recorded_outcome = outcome && Yojson.Safe.equal recorded_output output
      && recorded_slot = slot && recorded_usage = usage in
    let write elapsed_s =
      let slot_observations=observe_slots intent in
      (match elapsed_s with
       | Some elapsed_s -> Runs.mark_completed registry ~run_id ~outcome ~elapsed_s ~selected_slot:slot ?usage ?slot_observations ~output ()
       | None -> Runs.mark_completed_unmeasured registry ~run_id ~outcome ~selected_slot:slot ?usage ?slot_observations ~output ())
      |> Result.map_error Runs.completion_error_to_string in
    let readable = function
      | Some Runs.Available -> Ok ()
      | Some (Runs.Unavailable error) -> Error (Runs.payload_read_error_to_string error)
      | None | Some Runs.Not_loaded -> Error "Candle terminal receipt output was not observed" in
    let elapsed_now () = max 0. (Time_compat.now () -. started_at) in
    match Runs.get registry ~run_id with
    | None | Some {status=Runs.Running;_} -> write (Some (elapsed_now ()))
    | Some {status=Runs.Completed recorded;output_availability;_} ->
      let* () = readable output_availability in
      (* A retained judgment is read again while later payout stages progress.
         This is no new completion. Compare the whole receipt so a replay-only
         restart marker can still yield to the actual worker's terminal. *)
      if same_receipt ~recorded_outcome:recorded.outcome ~recorded_output:recorded.output
          ~recorded_slot:recorded.selected_slot ~recorded_usage:recorded.usage then Ok ()
      else (match recorded.origin with
        | Runs.Restart_replay -> write None
        | Runs.Producer -> Error "Original Candle producer receipt conflicts with the retained terminal")
    | Some {status=Runs.Completion_persistence_failed recorded;output_availability;_} ->
      let* () = readable output_availability in
      if same_receipt ~recorded_outcome:recorded.intended_outcome ~recorded_output:recorded.output
          ~recorded_slot:recorded.selected_slot ~recorded_usage:recorded.usage then
        write recorded.elapsed_s
      else Error "Original Candle pending producer receipt conflicts with the retained terminal" in
  (* A failed observer write cannot change how the attempt ended. The retained
     worker result remains authoritative. *)
  let receipted ~slot ~code detail result =
    match complete ~slot (Runs.Failed {code;detail}) result with
    | Ok () -> detail
    | Error receipt_error -> detail ^ "; receipt: " ^ receipt_error in
  let state =
    let* state = invoke (Intent.read_arguments intent) in
    match state with
    | Absent -> invoke (Intent.submit_arguments intent)
    | Pending | Finished _ -> Ok state in
  match state with
  | Error (A.Transport_unavailable detail) -> Ok (Laws.Unanswered detail)
  | Error ((A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) as error) ->
    Error error
  | Ok Absent -> Error (A.Invalid_response "Candle Add-on did not retain the submitted intent")
  | Ok Pending -> Ok (Laws.Unanswered "Candle appraisal is retained and awaiting its original host result")
  | Ok (Finished final) ->
    match final with
    (* A judgment keeps the id of the model slot that gave it
       (Candle_appraisal), and a patch walk has none. *)
    | Exact.Call_final (Exact.Answered {output;answered_by=Exact.Patch_walk _;usage=_}) ->
      Ok (Laws.Lost (A.Invalid_response
        (receipted ~slot:None ~code:"candle_appraisal_rejected"
           "a patch walk answered, and a Candle judgment needs the model slot that gave it"
           (Exact.checked_json output))))
    | Exact.Call_final (Exact.Answered {output;answered_by=Exact.Slot slot;usage=reported_usage}) ->
      let raw = Exact.checked_json output in
      let usable =
        let* decision = A.decode request raw in
        let* trace = A.trace_of_json (A.trace_json {run_id;slot_id=slot}) in
        Ok {A.decision;trace} in
      (match usable with
       | Error detail -> Ok (Laws.Lost (A.Invalid_response
           (receipted ~slot:(Some slot) ~code:"candle_appraisal_rejected" detail raw)))
       | Ok answer ->
         match complete ?usage:(Option.map usage reported_usage) ~slot:(Some slot) Runs.Succeeded raw with
         | Ok () -> Ok (Laws.Answered answer)
         | Error detail -> Ok (Laws.Unanswered detail))
    | Exact.Call_final (Exact.Invalid_output {detail} | Exact.Output_limit_reached {detail}) ->
      Ok (Laws.Lost (A.Invalid_response
        (receipted ~slot:None ~code:"candle_appraisal_rejected" detail (Exact.final_to_json final))))
    | Exact.Call_final (Exact.Input_refused refusal) ->
      let detail = receipted ~slot:None ~code:"candle_appraisal_execution_rejected" (refusal_detail refusal)
        (Exact.final_to_json final) in
      (* The result says that one model slot refused the input. The host's proof
         says what became of it at the others, and without the proof nothing
         shows that every slot refused. *)
      Ok (match slot_endings intent with
        | Ok slots -> Laws.without_an_answer slots
            (A.Judgment_refused {appraisal_id=run_id;detail})
            (A.Execution_rejected (detail ^ "; a model slot did not refuse the input itself"))
        | Error unread -> Laws.Lost (A.Execution_rejected
            (detail ^ "; the endings of its model slots cannot be read: " ^ unread)))
    | Exact.Outcome_unknown ->
      Ok (Laws.Lost (A.Execution_rejected
        (receipted ~slot:None ~code:"candle_appraisal_outcome_unknown"
           "Candle appraisal outcome is unknown; the original request will not be dispatched again"
           (Exact.final_to_json final))))
    | Exact.Not_allowed {reason} ->
      Ok (Laws.Lost (A.Execution_rejected
        (receipted ~slot:None ~code:"candle_appraisal_not_allowed" reason
           (Exact.final_to_json final))))
    | Exact.Request_id_reused ->
      Ok (Laws.Lost (A.Execution_rejected
        (receipted ~slot:None ~code:"candle_appraisal_request_id_reused"
           "Candle appraisal request ID already belongs to different input" (Exact.final_to_json final))))
(* [asked] counts the attempts that are retained for one question. Attempts are
   numbered without a gap, so the last one is the one that counts. *)
let run_with ~registry ~base_path ~appraiser ~asked ~retain ~call ~slot_endings ?(observe_slots=(fun _ -> None)) why ~identity request =
  let key = prompt_key request in
  let resolution = Prompt_registry.resolve_prompt key in
  let* prompt = Prompt_registry.render_resolved_prompt_template key resolution
      ["appraisal_input", Yojson.Safe.to_string (A.input request)]
    |> Result.map_error (fun detail -> A.Transport_unavailable detail) in
  let* question = Intent.question ~appraiser ~identity ~prompt request
    |> Result.map_error (fun detail -> A.Execution_rejected detail) in
  let* asked = asked ~request_id_at:(fun number -> Intent.request_id (Intent.attempt question number))
    |> Result.map_error (fun detail -> A.Transport_unavailable detail) in
  let look number learned =
    let intent = Intent.attempt question number in
    let* () = retain ~request_id:(Intent.request_id intent) ~request:(Intent.to_worker_request intent)
      |> Result.map_error call_error in
    let* stands = look_at ~registry ~base_path ~call ~slot_endings ~observe_slots intent in
    learned stands in
  let learned asked_again = function
    | Laws.Answered answer -> Ok answer
    | Laws.Refused error | Laws.Lost error -> Error error
    | Laws.Unanswered detail ->
      Error (if asked_again then A.Asked_again detail else A.Transport_unavailable detail) in
  Laws.judge look learned why asked
let scope = "candle-appraisals"
(* The declaration an attempt was submitted to and the Exact request its worker
   makes of it, which name the host's own record of the call. [None] for an
   Add-on attached by hand: it owns no lane, so the host asks no slot for it. *)
let host_original ~store intent =
  let* owner = Lane_addon_tool_request_owner.load ~store ~scope ~request_id:(Intent.request_id intent)
    |> Result.map_error Lane_addon_tool_request_owner.error_to_string in
  let* owner = Option.to_result ~none:"Candle appraisal has no retained original" owner in
  let* actual = Lane_addon_action.canonical owner.request in
  let* expected = Lane_addon_action.canonical (Intent.to_worker_request intent) in
  let* () = if Yojson.Safe.equal actual expected then Ok ()
    else Error "Candle appraisal's retained original differs" in
  let* installation = Lane_addon_tool_request_owner.installation_of_id owner.installation_id in
  match installation with
  | Lane_addon_tool_request_owner.Manual _ -> Ok None
  | Configuration declaration_id ->
    let* exact = exact_request intent in
    Ok (Some (declaration_id, exact))
(* A call ends with an input refusal only when none of its failures may pass by
   itself (Server_lane_addon_exact). So a client or a local limit that failed
   without a kept reason refused the input too. *)
let slot_ending = function
  | Keeper_exact_walk_failure.Input_refused | May_have_refused -> Laws.Refused_it
  | Not_refused -> Laws.Failed_otherwise
(* How each model slot ended an attempt that came back as refused. A worker
   refuses a request that does not fit its page without handing it to the host:
   then there is no record, and no slot was asked. *)
let slot_endings ~store intent =
  Systhread_host.run (fun () ->
    let* original = host_original ~store intent in
    match original with
    | None -> Ok []
    | Some (declaration_id, exact) ->
      let schema = A.schema (Intent.request intent) in
      let* latest = Exact.read_latest_execution ~store ~declaration_id ~schema exact in
      match latest with
      | Exact.Not_retained -> Ok []
      | Exact.Without_proof -> Error "the host has no proof of its call"
      | Exact.Executed {execution={outcome=Exact.Call_ended (Exact.Input_refused _);receipt};_} ->
        Ok (List.map slot_ending (Keeper_exact_walk_receipt.input_answers receipt))
      | Exact.Executed {execution={outcome=
          (Exact.Call_ended (Exact.Answered _ | Exact.Invalid_output _ | Exact.Output_limit_reached _)
          | Exact.Call_refused _);_};_} ->
        Error "the host's proof holds another ending")
(* The runner looks up the appraiser at its first question and keeps it for the
   rest. A payout takes all its judgments through one runner, so one appraiser
   gave them all, also when another one takes over in between. The payout asks
   one question after the other, so nothing forces the lookup twice at a time. *)
let run ~config why =
  let reserved = Unified_tool_registry.reserved_tool_names () in
  let found = lazy (resolve ~config ~reserved) in
  let store = Lane_addon_store.of_config config in
  let asked ~request_id_at =
    Lane_addon_tool_request_owner.load_chain ~store ~scope ~request_id_at
    |> Result.map List.length
    |> Result.map_error Lane_addon_tool_request_owner.error_to_string in
  let observe_slots intent =
    match Systhread_host.run (fun () ->
      let* original = host_original ~store intent in
      match original with
      | None -> Ok None
      | Some (declaration_id, exact) ->
        Exact.read_latest_slot_observations ~store ~declaration_id
          ~schema:(A.schema (Intent.request intent)) exact) with
    | Ok observations -> observations
    | Error detail -> Log.Misc.warn "Candle slot observations unavailable: %s" detail; None in
  fun ~identity request ->
    let* export = Result.map_error (fun detail -> A.Transport_unavailable detail) (Lazy.force found) in
    let call ~arguments = Lane_addon_tool_call.call_exported_tool_with_principal
      ~principal:(Some Lane_addon_call_context.Operator) ~config
      ~access:Lane_addon_sources.Operator_configuration ~reserved ~export ~arguments in
    (* Candle reads its originals by ID only, so it keeps no summary of them. *)
    let retain ~request_id ~request = Lane_addon_tool_call.retain_tool_request_owner
      ~config ~access:Lane_addon_sources.Operator_configuration ~reserved ~export
      ~scope ~request_id ~summary:`Null ~request in
    run_with ~registry:(Runs.global ()) ~base_path:config.base_path
      ~appraiser:{Intent.installation=Lane_addon_tool_export.installation_id export.owner;
        package=Lane_addon_tool_export.package_id export.owner}
      ~asked ~retain ~call ~slot_endings:(slot_endings ~store) ~observe_slots why ~identity request
module For_testing = struct
  let slot_endings = slot_endings
  let run ~registry ~base_path ~appraiser ~asked ~retain ~call ~slot_endings why ~identity request =
    run_with ~registry ~base_path ~appraiser ~asked ~retain ~call ~slot_endings why ~identity request
end
