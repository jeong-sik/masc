(** See keeper_identity_gate.mli. *)

open Keeper_meta_contract
module Provider = Keeper_oauth_provider

open Result.Syntax

let gate_operation = Keeper_gate.identity_call_gate_operation

(* The account is written only when it is not the default one, and then
   whatever the number of accounts. A call to the default account keeps the
   input it had before accounts existed, so the rules already granted still
   match it. A field that came and went with the number of accounts would
   let a rule granted to one account match another's call once the first
   was detached. *)
let gate_input ~provider ~account ~remote_name ~arguments ~input_schema ~read_only =
  `Assoc
    ([ "provider_id", `String provider.Provider.id
     ; "provider_authority_sha256", `String (Keeper_identity_tools.provider_authority_sha256 provider)
     ]
     @ (if Keeper_oauth_account.is_default account then []
        else [ "account", `String (Keeper_oauth_account.to_string account) ])
     @ [ "remote_name", `String remote_name
       ; "arguments", arguments
       ; "input_schema", input_schema
       ; "read_only", (match read_only with Some value -> `Bool value | None -> `Null)
       ])
;;

type replay_call = {
  input : Yojson.Safe.t;
  provider_id : string;
  account : Keeper_oauth_account.t;
  provider_authority_sha256 : string option;
  remote_name : string;
  arguments : Yojson.Safe.t;
  input_schema : Yojson.Safe.t option;
  read_only : bool option;
}

let replay_of_gate_input input =
  let field key fields =
    List.filter_map
      (fun (name, value) -> if String.equal name key then Some value else None)
      fields
  in
  let required_string key fields =
    match field key fields with
    | [ `String value ] when not (String.equal (String.trim value) "") ->
      Ok value
    | [ `String _ ] ->
      Error (Printf.sprintf "approved identity_call %s is blank" key)
    | [ _ ] ->
      Error (Printf.sprintf "approved identity_call %s must be a string" key)
    | [] -> Error (Printf.sprintf "approved identity_call is missing %s" key)
    | _ -> Error (Printf.sprintf "approved identity_call repeats %s" key)
  in
  let required key fields =
    match field key fields with
    | [ value ] -> Ok value
    | [] -> Error (Printf.sprintf "approved identity_call is missing %s" key)
    | _ -> Error (Printf.sprintf "approved identity_call repeats %s" key)
  in
  let reject_unknown ~allowed fields =
    match
      fields
      |> List.filter_map (fun (name, _) ->
        if List.mem name allowed then None else Some name)
      |> List.sort_uniq String.compare
    with
    | [] -> Ok ()
    | names ->
      Error
        (Printf.sprintf
           "approved identity_call has unknown field(s): %s"
           (String.concat ", " names))
  in
  match input with
  | `Assoc fields ->
    let* provider_id = required_string "provider_id" fields in
    let* provider_authority_sha256 =
      match field "provider_authority_sha256" fields with
      | [] -> Ok None
      | [ `String value ]
        when String_util.is_lowercase_sha256_hex value -> Ok (Some value)
      | [ _ ] -> Error "approved identity_call provider_authority_sha256 is invalid"
      | _ -> Error "approved identity_call repeats provider_authority_sha256"
    in
    let* account =
      match field "account" fields with
      | [] -> Ok Keeper_oauth_account.default
      | [ `String name ] ->
        (match Keeper_oauth_account.of_string name with
         | Error problem -> Error ("approved identity_call account is invalid: " ^ problem)
         (* Written by leaving the field out; a second spelling of the same
            call would be a second input for one approval. *)
         | Ok account when Keeper_oauth_account.is_default account ->
           Error "approved identity_call names the default account, which is written by leaving account out"
         | Ok account -> Ok account)
      | [ _ ] -> Error "approved identity_call account must be a string"
      | _ -> Error "approved identity_call repeats account"
    in
    let* remote_name = required_string "remote_name" fields in
    let* arguments = required "arguments" fields in
    let* input_schema =
      match field "input_schema" fields with
      | [] -> Ok None
      | [ value ] -> Ok (Some value)
      | _ -> Error "approved identity_call repeats input_schema"
    in
    let* read_only =
      match field "read_only" fields with
      | [] | [ `Null ] -> Ok None
      | [ `Bool value ] -> Ok (Some value)
      | [ _ ] -> Error "approved identity_call read_only must be a boolean or null"
      | _ -> Error "approved identity_call repeats read_only"
    in
    let* () =
      reject_unknown
        ~allowed:[ "provider_id"; "provider_authority_sha256"; "account"; "remote_name";
                   "arguments"; "input_schema"; "read_only" ] fields
    in
    Ok { input; provider_id; account; provider_authority_sha256; remote_name; arguments;
         input_schema; read_only }
  | _ -> Error "approved identity_call input must be an object"
;;

let validate_replay_provider ~(provider : Provider.t) (call : replay_call) =
  if not (String.equal provider.id call.provider_id) then
    Error "the approved provider ID no longer matches; a new approval is required"
  else
    match call.input_schema, call.provider_authority_sha256 with
    | None, _ -> Error "the approval has no tool schema; a new approval is required"
    | _, None -> Error "the approval has no provider declaration binding; a new approval is required"
    | Some _, Some fingerprint ->
      if String.equal fingerprint (Keeper_identity_tools.provider_authority_sha256 provider) then Ok ()
      else Error "the provider declaration changed; a new approval is required"
;;

(* What an identity_call approval is about, in one line: the provider surface
   it would reach, [provider/remote]. The arguments are the provider's own
   payload and are not read; a field in them named like a command is the
   remote tool's business, not this call's summary. *)
let call_summary (call : replay_call) =
  let surface = call.provider_id ^ "/" ^ call.remote_name in
  String_util.first_nonblank_line
    (if Keeper_oauth_account.is_default call.account then surface
     else surface ^ " as " ^ Keeper_oauth_account.to_string call.account)
;;

let decide
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~provider
      ~(call : replay_call)
      ()
  =
  let observe =
    External_activity_capture.gate_identity ~base_path:config.Workspace.base_path
      ~keeper:meta.name ~provider_id:call.provider_id ~remote_name:call.remote_name
  in
  let decision =
    Keeper_gate.decide_external_service
      ?cycle_grant:gate_grant
      ~keeper_always_allow:(Option.value ~default:false meta.always_allow)
      { keeper_name = meta.name
      ; operation = gate_operation
      ; effect_kind =
          Keeper_identity_tool_index.(
            effect_kind (declared_use provider ~remote_name:call.remote_name))
      ; input = call.input
      ; call_summary = call_summary call
      ; sandbox_profile = None
      ; base_path = config.Workspace.base_path
      ; causal_context = Option.map (fun current -> current ()) gate_context
      ; task_id = Option.map Keeper_id.Task_id.to_string meta.current_task_id
      ; continuation_channel
      }
  in
  (match decision with
   | Keeper_gate.Deferred { approval_id; _ } -> observe ~approval_id
   | Allow _ | Refused _ | Unavailable _ -> ());
  decision
;;

let gate_unavailable_message reason =
  Printf.sprintf
    "External effect was not executed because the Gate could not durably \
     record its decision state. This Keeper remains active and may continue \
     other work. gate_reason=%s"
    (Keeper_gate.unavailable_reason_to_string reason)
;;


(* The one way a call leaves this module, for the live tool and for a replay
   alike: the transports are resolved per call, so a turn that started
   without a clock and gained one is not held to the earlier refusal. *)
let send_call
      ?transports
      ?clock
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~provider
      ~account
      ~remote_name
      ~arguments
      ~input_schema
      ~read_only
      ()
  =
  match Keeper_identity_tools.resolve_transports ?transports ?clock () with
  | Error error -> Error error
  | Ok (transports, input_clock) ->
    (* What a service answers is anyone's text (RFC
       a-turn-that-read-others-text-asks-before-acting-outward §3.4); it goes
       on the session record before the call leaves ({!Keeper_tool_entry}). *)
    match Keeper_tool_entry.record ~config ~meta Keeper_tool_effect.attached_service with
    | Error detail ->
      Error (Keeper_identity_tools.Session_record_unwritten (Keeper_tool_entry.refusal detail))
    | Ok () ->
    Keeper_identity_tools.run_call
      ?input_clock
      ~transports
      ~config
      ~keeper_name:meta.name
      ~provider
      ~account
      ~remote_name
      ~arguments
      ~catalog_authority:
        (Mcp_client.Bound
           (Option.map (fun input_schema -> { Mcp_client.input_schema; read_only }) input_schema))
      ()
;;

(* A finished attached call fails with this class, and a service that reports
   an error may have applied an effect before it did. The replayed execution
   ([execution_of_call_result]) and the live observation
   ([observed_of_call_result]) both read these two values, so a failed call is
   the same failure wherever it is counted. *)
let call_failure_class = Tool_result.Runtime_failure
let reported_error_effect = Tool_result.Effect_outcome_unknown

(* What the shared dispatch observers (dashboard series, spans) are told about
   a call. [agent_tool] answers Agent Core in Agent Core's types, so the call
   never passes through [Tool_dispatch.guarded_mcp_dispatch] or the Keeper exec
   handler, the two places that fire the observers. Without this the series
   held an attached tool's refused calls
   ([Keeper_hooks_agent_core.observe_refused_call]) and none of its completed
   ones: from 2026-11-09 23:24 to 2026-11-10 05:45 UTC it held one call of
   [github_list_pull_requests], a refused one, where the tool-call ledger held
   27.

   The service's own words are not copied into the result. They are as long as
   the service makes them and an HTTP error carries the response body, so the
   observers get only what the call's type proves; the words stay in the
   tool-call row. *)
let observed_failure ~tool_name ~start_time ~class_ ~effect_disposition =
  Tool_result.make_err
    ~tool_name
    ~class_
    ~start_time
    ~effect_disposition
    (Printf.sprintf
       "attached service call failed (effect: %s)"
       (Tool_result.failure_effect_disposition_to_string effect_disposition))
;;

(* [read] is what the model is given for the same [answer]. The tool-call row
   is written from that, so the observers read it too: a service that
   completed the call while MASC could not keep the answer for the model is a
   failure to the Keeper. A remote success flag does not prove the external
   effect, so a local projection failure leaves that effect unknown. *)
let observed_of_call_result ~tool_name ~start_time ~answer ~read =
  match answer with
  | Error call_error ->
    observed_failure
      ~tool_name
      ~start_time
      ~class_:call_failure_class
      ~effect_disposition:
        (Keeper_identity_tools.effect_disposition_of_call_error call_error)
  | Ok (result : Mcp_client.tool_result) ->
    if result.Mcp_client.is_error
    then
      observed_failure
        ~tool_name
        ~start_time
        ~class_:call_failure_class
        ~effect_disposition:reported_error_effect
    else (
      match read with
      | Ok _ -> Tool_result.make_ok ~tool_name ~start_time ()
      | Error _ ->
        observed_failure
          ~tool_name
          ~start_time
          ~class_:call_failure_class
          ~effect_disposition:Tool_result.Effect_outcome_unknown)
;;

(* Which account a model call reaches, and the arguments the service is
   sent. The account argument is masc's unless the service's own schema
   declares it, and masc's is removed: the service never declared it, and
   the approval records the account in its own field.

   A tool offered with several accounts takes the one the call names. A tool
   offered with one takes no account argument, but a model that saw several
   in an earlier turn may still send one: naming the one account is
   accepted, and naming another is refused rather than sent as this one.
   Which name a call may give is {!Keeper_identity_tools.account_named_by}. *)
let account_of_call (offered : Keeper_identity_tools.offered_tool) arguments =
  let parameter = Keeper_identity_tools.account_parameter in
  let choice = offered.Keeper_identity_tools.account_choice in
  let names =
    String.concat ", "
      (List.map Keeper_oauth_account.to_string (Keeper_identity_tools.choice_accounts choice))
  in
  let named fields =
    ( List.filter (fun (name, _) -> String.equal name parameter) fields
    , `Assoc (List.filter (fun (name, _) -> not (String.equal name parameter)) fields) )
  in
  let pick name rest =
    Result.map
      (fun account -> account, rest)
      (Keeper_identity_tools.account_named_by choice (Some name))
  in
  match choice, arguments with
  | Keeper_identity_tools.Only account, _
    when Keeper_identity_tools.schema_takes_account
           offered.Keeper_identity_tools.remote_input_schema ->
    Ok (account, arguments)
  | Keeper_identity_tools.Only account, `Assoc fields ->
    (match named fields with
     | [], _ -> Ok (account, arguments)
     | [ (_, `String name) ], rest -> pick name rest
     | [ _ ], _ -> Error (Printf.sprintf "%s must be a string naming %s" parameter names)
     | _ :: _ :: _, _ -> Error (Printf.sprintf "%s is given more than once" parameter))
  (* Not an object: there is no account argument to read, and the schema
     check answers the arguments as before. *)
  | Keeper_identity_tools.Only account, _ -> Ok (account, arguments)
  | Keeper_identity_tools.Named_by_call _, `Assoc fields ->
    (match named fields with
     | [ (_, `String name) ], rest -> pick name rest
     | [], _ ->
        (match Keeper_identity_tools.account_named_by choice None with
         | Ok account -> Ok (account, arguments)
         | Error message -> Error message)
     | [ _ ], _ -> Error (Printf.sprintf "%s must be a string naming one of: %s" parameter names)
     | _ :: _ :: _, _ -> Error (Printf.sprintf "%s is given more than once" parameter))
  | Keeper_identity_tools.Named_by_call _, _ ->
    Error
      (Printf.sprintf "the arguments are not an object, so they name no %s; name one of: %s"
         parameter names)
;;

(* Reads of one message go to the service together. The hint decides only the
   order: a service that marks a write as a read gets its calls overlapped, and
   nothing else follows from its word. Each call still asks the Gate, and the
   effect stays undeclared, so a failed call is not taken for one that changed
   nothing. *)
let schedule_of_offered (offered : Keeper_identity_tools.offered_tool) =
  match offered.read_only with
  | Some true -> Some (Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Concurrent)
  | Some false | None -> None
;;

let agent_tool
      ?transports
      ?(accepts_image_input = false)
      ?clock
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?record_gate_result
      ?gate_grant
      ~inline_ceiling_bytes
      (offered : Keeper_identity_tools.offered_tool)
  =
  let send ~account arguments =
    send_call
      ?transports
      ?clock
      ~config
      ~meta
      ~provider:offered.Keeper_identity_tools.provider
      ~account
      ~remote_name:offered.Keeper_identity_tools.remote_name
      ~arguments
      ~input_schema:(Some offered.Keeper_identity_tools.remote_input_schema)
      ~read_only:offered.Keeper_identity_tools.read_only
      ()
  in
  let read_answer ~invocation answer =
    let previous = (Keeper_tool_invocation.carried invocation).artifacts in
    let base_path = config.Workspace.base_path in
    let retained = ref [] in
    let projection =
      Keeper_identity_tools.tool_result_of_call ~accepts_image_input
        ~retain_artifacts:(fun roots ->
          retained := roots;
          Keeper_tool_invocation.carry invocation (fun carried ->
            { carried with artifacts = previous @ roots }))
        ~base_path ~inline_ceiling_bytes:(inline_ceiling_bytes ()) answer in
    let mcp_images =
      Keeper_mcp_image_preview.retain ~base_path ~keeper_name:meta.name
        ~retained:!retained projection.shared_images in
    Keeper_tool_invocation.carry invocation (fun carried ->
      { carried with mcp_view = projection.shared_view; mcp_images });
    projection.tool_result, projection.whole_text
  in
  let tool_name = offered.Keeper_identity_tools.schema.Agent_core.Types.name in
  let dispatch result =
    Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled (Some result)
  in
  (* How the call ended, and what the model is told of it. The text is there besides when
     the service answered: a long answer is stored, and the model is told its beginning. *)
  let ended invocation arguments
    : Tool_result.result * Agent_core.Types.tool_result * string option =
    let start_time = Tool_timing.start () in
    match account_of_call offered arguments with
    | Error message ->
      (* Nothing was asked of the Gate or sent: the model named no account
         this tool can reach, and naming one (or none, for a tool with one
         account) fixes it. *)
      ( observed_failure ~tool_name ~start_time ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
      , Error
          { Agent_core.Types.message; recoverable = true
          ; error_class = Some Agent_core.Types.Deterministic }
      , None )
    | Ok (account, arguments) ->
    (* Provider annotations are hints, not authority to bypass this lane. *)
      let provider = offered.Keeper_identity_tools.provider in
      let provider_id = provider.Provider.id in
      let remote_name = offered.Keeper_identity_tools.remote_name in
      let call =
        { input = gate_input ~provider ~account ~remote_name ~arguments
                    ~input_schema:offered.Keeper_identity_tools.remote_input_schema
                    ~read_only:offered.Keeper_identity_tools.read_only
        ; provider_id
        ; account
        ; provider_authority_sha256 = Some (Keeper_identity_tools.provider_authority_sha256 provider)
        ; remote_name
        ; arguments
        ; input_schema = Some offered.Keeper_identity_tools.remote_input_schema
        ; read_only = offered.Keeper_identity_tools.read_only
        }
      in
      (match
         decide
           ~config
           ~meta
           ?continuation_channel
           ?gate_context
           ?gate_grant
           ~provider
           ~call
           ()
       with
       | Keeper_gate.Deferred { approval_id; reason; audit_receipts } ->
         let payload =
           Keeper_gate_deferred_payload.create
             ~operation:gate_operation
             ~approval_id
             ~reason
             ~audit_receipts
             ()
         in
         ( Keeper_gate_deferred_payload.to_tool_result ~tool_name ~start_time payload
         , Ok
             { Agent_core.Types.content =
                 Yojson.Safe.to_string (Keeper_gate_deferred_payload.data payload)
             ; content_blocks = None; _meta = None
             }
         , None )
       | Keeper_gate.Refused refusal ->
         let class_ = Keeper_gate_refusal.failure_class refusal in
         ( observed_failure
             ~tool_name
             ~start_time
             ~class_
             ~effect_disposition:Tool_result.Proven_pre_effect
         , Error
             { Agent_core.Types.message = Keeper_gate_refusal.payload refusal
             ; recoverable = true
             ; error_class =
                 Some (Tool_projection.agent_core_error_class_of_tool_failure_class class_)
             }
         , None )
       | Keeper_gate.Unavailable reason ->
         ( observed_failure
             ~tool_name
             ~start_time
             ~class_:Tool_result.Dependency_unavailable
             ~effect_disposition:Tool_result.Proven_pre_effect
         , Error
             { Agent_core.Types.message = gate_unavailable_message reason
             ; recoverable = true
             ; error_class = Some Agent_core.Types.Transient
             }
         , None )
       | Keeper_gate.Allow authorization ->
         let answer = send ~account arguments in
         let read, whole_text = read_answer ~invocation answer in
         let told =
           match read with
           | Ok output ->
             Ok
               { output with
                 Agent_core.Types._meta =
                   Some
                     (Keeper_gate.authorization_metadata
                        ?producer_metadata:output.Agent_core.Types._meta
                        authorization)
               }
           | Error _ as failed -> failed
         in
         observed_of_call_result ~tool_name ~start_time ~answer ~read, told, Some whole_text)
  in
  (* Every ending is told to the log, to the observers and to the turn's evidence
     here. The hook gets the model's answer, for which a queued approval is Ok, so
     the actual outcome crosses with the same invocation as the artifacts. *)
  let gated invocation arguments =
    let result, answer, whole_text = ended invocation arguments in
    let disposition =
      match result with
      | Tool_result.Completed _ -> Tool_result.Completed ()
      | Tool_result.Deferred _ -> Tool_result.Deferred ()
      | Tool_result.Failed { class_; _ } -> Tool_result.Failed class_
    in
    Keeper_tool_invocation.carry invocation (fun carried ->
      { carried with disposition = Some disposition });
    dispatch result;
    Option.iter
      (fun record ->
         record
           (Keeper_gate_causal_context.answered_call
              ?whole_text
              ~operation:tool_name
              ~input:arguments
              answer
              disposition))
      record_gate_result;
    answer
  in
  Agent_core.Base.Tool.of_schema
    ?descriptor:(schedule_of_offered offered)
    offered.Keeper_identity_tools.schema
    (fun env arguments ->
      match Agent_core.Tool.Execution_env.invocation env with
      | Some invocation -> gated invocation arguments
      | None ->
        let start_time = Tool_timing.start () in
        dispatch (observed_failure ~tool_name ~start_time
          ~class_:Tool_result.Runtime_failure ~effect_disposition:Tool_result.Proven_pre_effect);
        Error { Agent_core.Types.message =
            "this attached call has no execution identity to retain its result; nothing was sent"
          ; recoverable = false; error_class = Some Agent_core.Types.Deterministic })
;;

let execution_of_call_result ~base_path ~inline_ceiling_bytes result =
  let retained = ref [] in
  let projection = Keeper_identity_tools.tool_result_of_call ~base_path ~inline_ceiling_bytes
    ~accepts_image_input:false
    ~retain_artifacts:(fun roots -> retained := roots) result in
  let execution = match projection.tool_result with
    | Ok output -> Keeper_tool_execution.success_with_blocks
        ~content_blocks:output.Agent_core.Types.content_blocks output.content
    | Error error ->
      let effect_disposition = match result with
        | Error call_error -> Keeper_identity_tools.effect_disposition_of_call_error call_error
        | Ok _ -> reported_error_effect in
      Keeper_tool_execution.failure ~class_:call_failure_class ~effect_disposition
        (Keeper_mcp_view.observed_text ~recorded:error.Agent_core.Types.message projection.shared_view) in
  let execution = match projection.model_artifact with
    | None -> execution
    | Some reference -> Keeper_tool_execution.with_model_artifact reference execution in
  (* A replay has an effect record instead of a fresh model invocation.
     Keep the same declaration evidence on its retention-only path. *)
  let roots = match projection.shared_view with
    | Some view when Keeper_mcp_view.has_declaration view ->
        Cancel_safe.protect
          ~on_exn:(fun _ -> Log.Keeper.warn "MCP replay display metadata unavailable"; !retained)
          (fun () ->
             let reference = Tool_blob_store.put_durable (Tool_blob_store.create ~base_path)
               ~bytes:(Yojson.Safe.to_string (Keeper_mcp_view.to_json view)) ~mime:Keeper_mcp_view.mime in
             !retained @ [Tool_output.with_preview reference ""])
    | Some _ | None -> !retained in
  Keeper_tool_execution.with_retained_artifacts roots execution
;;

let replay_call_with_outcome
      ?transports
      ?clock
      ?(inline_ceiling_bytes = Common.max_tool_result_wire_bytes)
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ~gate_grant
      (call : replay_call)
  =
  match Keeper_oauth_declarations.find call.provider_id with
  | None ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Printf.sprintf
         "provider %s is no longer declared; the approved call cannot run"
         call.provider_id)
  | Some (Keeper_oauth_declarations.Unreadable { id; problem }) ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Printf.sprintf
         "provider %s declaration could not be read: %s; the approved call cannot run"
         id
         problem)
  | Some (Keeper_oauth_declarations.Declared provider) ->
    (match validate_replay_provider ~provider call with
     | Error reason ->
       Keeper_tool_execution.failure
         ~class_:Tool_result.Runtime_failure
         ~effect_disposition:Tool_result.Proven_pre_effect
         reason
     | Ok () ->
    (* The stored input verbatim, through the same Gate and lane: an exact
       match consumes the one-shot grant, and anything else follows the
       ordinary Gate instead of inventing a second replay constraint. *)
    (match
       decide
         ~config
         ~meta
         ?continuation_channel
         ?gate_context
         ~gate_grant
         ~provider
         ~call
         ()
     with
     | Keeper_gate.Deferred { approval_id; reason; audit_receipts } ->
       Keeper_gate_deferred_payload.to_execution
         (Keeper_gate_deferred_payload.create
            ~operation:gate_operation
            ~approval_id
            ~reason
            ~audit_receipts
            ())
     | Keeper_gate.Refused refusal -> Keeper_gate_refusal.to_execution refusal
     | Keeper_gate.Unavailable reason ->
       Keeper_tool_execution.failure
         ~class_:Tool_result.Dependency_unavailable
         ~effect_disposition:Tool_result.Proven_pre_effect
         (gate_unavailable_message reason)
     | Keeper_gate.Allow authorization ->
       Keeper_tool_execution.with_gate_authorization
         authorization
         (execution_of_call_result ~base_path:config.Workspace.base_path ~inline_ceiling_bytes
            (send_call
               ?transports
               ?clock
               ~config
               ~meta
               ~provider
               ~account:call.account
               ~remote_name:call.remote_name
               ~arguments:call.arguments
               ~input_schema:call.input_schema
               ~read_only:call.read_only
               ()))))
;;
