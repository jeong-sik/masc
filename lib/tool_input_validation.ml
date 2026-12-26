(** Telemetry and pre-hook boundary for shared input validation. *)
include Tool_input_contract

let emit_validation_telemetry ~tool ~result ~reason =
  Otel_metric_store.inc_counter
    Otel_metric_store.metric_tool_input_validation
    ~labels:[ "tool", tool; "result", result; "reason", reason ]
    ();
  Otel_spans.add_event
    ~name:"tool.param.validation"
    ~attrs:
      [ "tool.name", `String tool
      ; "tool.param.validation.result", `String result
      ; "tool.param.validation.reason", `String reason
      ]
    ()
;;

let checked ~contract ~schema ~name ~args =
  try
    check_arguments ~contract ~schema ~name ~args
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    let exception_text = Printexc.to_string exn in
    Error
      { tool_name = name
      ; schema
      ; violation = Validation_raised { exception_text }
      ; message =
          Printf.sprintf
            "Tool '%s' parameter validation failed before dispatch: %s"
            name
            exception_text
      }
;;

(* [name] is the name the caller used, and the message shows it. The
   rejection, its telemetry and its log line belong to [internal_name]: a
   Keeper calls [tool_execute] as [Execute], and every tool counter is keyed
   by the internal name. *)
let validate_with_contract ~contract ?internal_name ~schema ~name ~args () =
  let tool = Option.value internal_name ~default:name in
  match checked ~contract ~schema ~name ~args with
  | Ok (prepared_args, accepted) ->
    emit_validation_telemetry ~tool ~result:"pass" ~reason:(accepted_reason accepted);
    (match accepted with
     | Accepted_normalized ->
       Log.Tool_validation.debug "tool_input_validation normalized args for %s" tool
     | Accepted_empty_schema | Accepted_valid | Accepted_external_subset -> ());
    Ok prepared_args
  | Error rejection ->
    let rejection = { rejection with tool_name = tool } in
    emit_validation_telemetry
      ~tool
      ~result:"fail"
      ~reason:(violation_reason rejection.violation);
    (match rejection.violation with
     | Validation_raised _ -> Log.Tool_validation.error "%s" rejection.message
     | Schema_declares_required_without_properties
     | Schema_unusable _
     | Schema_bound_malformed _ ->
       Log.Tool_validation.error
         "tool_input_validation rejected %s (server schema defect): %s"
         tool
         rejection.message
     | Retired_transition_alias _ ->
       Log.Tool_validation.warn
         "tool_input_validation rejected %s (retired field): %s"
         tool
         rejection.message
     | Arguments_for_fieldless_schema
     | Arguments_did_not_arrive
     | Unsupported_fields _
     | No_one_of_branch_matches
     | Several_one_of_branches_match
     | Field_errors _
     | Argument_out_of_range _ ->
       Log.Tool_validation.info
         "tool_input_validation rejected %s: %s"
         tool
         rejection.message);
    Error rejection
;;

let validate ?internal_name ~schema ~name ~args () =
  validate_with_contract ~contract:Host_tool ?internal_name ~schema ~name ~args ()
;;

let validate_args ?internal_name ~schema ~name ~args () =
  let start_time = Tool_timing.start () in
  match validate ?internal_name ~schema ~name ~args () with
  | Ok prepared_args -> Ok prepared_args
  | Error rejection -> Error (rejection_result ~start_time rejection)
;;

let check_registered ~name args =
  match Tool_dispatch.lookup_schema name with
  | None -> Error (Printf.sprintf "%s is not a registered tool" name)
  | Some schema -> validate_args ~schema ~name ~args () |> Result.map_error Tool_result.message
;;

let check_args ~internal_name ~schema ~name ~args =
  let start_time = Tool_timing.start () in
  match checked ~contract:Host_tool ~schema ~name ~args with
  | Ok (prepared_args, (_ : accepted)) -> Ok prepared_args
  | Error rejection ->
    Error (rejection_result ~start_time { rejection with tool_name = internal_name })
;;

let validation_action ~schema ~name ~args : Tool_dispatch.pre_hook_action =
  let start_time = Tool_timing.start () in
  let contract, schema = match schema with
    | Tool_dispatch.Host_schema selected -> Host_tool, selected
    | Tool_dispatch.External_schema selected -> External_export, selected in
  match validate_with_contract ~contract ~schema ~name ~args () with
  | Ok prepared_args when Yojson.Safe.equal prepared_args args -> Tool_dispatch.Pass
  | Ok prepared_args -> Tool_dispatch.Proceed prepared_args
  | Error rejection -> Tool_dispatch.Reject (rejection_result ~start_time rejection)
;;

let register_pre_hook () =
  Tool_dispatch.register_pre_hook validation_action
;;
