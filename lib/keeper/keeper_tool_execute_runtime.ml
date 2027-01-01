module Answer = Keeper_tool_execute_answer
module Gate_input = Keeper_tool_execute_gate_input
module Input = Keeper_tool_execute_typed_input
module Receipts = Keeper_tool_execute_receipts
module Redaction = Keeper_tool_execute_redaction
module Route = Keeper_tool_execute_route
module Shell = Keeper_tooling.Execute_shell_ir
module Shell_costume = Keeper_tooling.Shell_costume
module Stdin = Keeper_tool_execute_stdin
module Stream = Keeper_tool_execute_stream

module For_testing = struct
  let dispatch_override
      : (unit -> (Masc_exec.Exec_dispatch.observed_result, Shell.dispatch_error) result)
        option
        ref
    = ref None
end

(* The call stops before its command could have had an effect. *)
let refused ~class_ ~fields message =
  Keeper_tool_execution.failure
    ~class_
    ~effect_disposition:Tool_result.Proven_pre_effect
    (Keeper_tool_shared_runtime.error_json ~fields message)
;;

let typed = "typed", `Bool true

let stdin_refusal ~location error =
  let reject ~class_ ~code ?(extra = []) message =
    refused ~class_ ~fields:(typed :: ("code", `String code) :: extra @ location) message
  in
  match error with
  | Stdin.Missing ->
    reject
      ~class_:(Keeper_blob_lookup_failure.failure_class Keeper_blob_lookup_failure.Absent)
      ~code:"stored_result_not_found"
      "No stored result has this sha256. Copy the value a result's marker writes as \
       sha256=, not its answer_sha256=."
  | Stdin.Unreadable (class_, message) ->
    reject ~class_ ~code:"stored_result_unreadable" message
  | Stdin.Too_large { sha256; actual; maximum } ->
    let args = `Assoc [ "sha256", `String (Agent_core_sha256.to_hex sha256) ] in
    reject
      ~class_:Tool_result.Policy_rejection
      ~code:"stored_result_too_large"
      ~extra:[ "total_bytes", `Int actual; "max_stdin_bytes", `Int maximum; "first_page", args ]
      (Printf.sprintf
         "The command did not run. This result has %d bytes. Standard input accepts at most \
          %d. If %s is available, pass first_page as its arguments. To continue, use the \
          same sha256 and offset set to next_offset."
         actual maximum Keeper_runtime_schemas_toml.artifact_read.name)
;;

(* {1 On the caller's turn}

   Each step below, here and under the Gate, answers [Error] with the whole
   answer of a call that stops at it. *)

(* What is settled while the caller waits. A refusal comes back at once,
   before a deferred call is accepted. *)
type call =
  { config : Workspace.config
  ; meta : Keeper_meta_contract.keeper_meta
  ; args : Yojson.Safe.t
  ; endpoint : Exec_ssh_endpoint.t option
      (* The cwd, the Gate input and the dispatch all read this value:
         runtime.toml is read again by every resolution, so resolving twice
         could approve one account and run on another. A deferred run keeps it
         too. *)
  ; cwd : string
  ; location : (string * Yojson.Safe.t) list
  ; input : Input.execute_input
  ; stdin : Stdin.t option
  }

let requested_endpoint ~config ~meta ~args =
  match Input.requested_endpoint args with
  | Error detail ->
    Error (refused ~class_:Tool_result.Policy_rejection ~fields:[ typed ] detail)
  | Ok requested ->
    Keeper_tool_call_endpoint.resolve ~config ~meta ~requested
    |> Result.map_error (fun ({ class_; detail } : Keeper_tool_call_endpoint.refusal) ->
      refused ~class_ ~fields:[] detail)
;;

(* The Keeper's root where the command runs: on the ssh endpoint or in the
   microVM guest. Execute reports its cwd in that namespace. *)
let declared_workspace_root (meta : Keeper_meta_contract.keeper_meta) endpoint =
  match meta.sandbox_profile with
  | Remote_ssh ->
    Option.map
      (fun endpoint ->
         Keeper_sandbox_remote.openssh_keeper_root endpoint ~keeper_name:meta.name)
      endpoint
  | Micro_vm -> Some (Keeper_sandbox_microvm.keeper_work_root ~keeper_name:meta.name)
  | Docker -> None
;;

let cwd_refused ~(meta : Keeper_meta_contract.keeper_meta) ~location error =
  let code = Keeper_tool_execute_path.execute_cwd_resolution_error_code error in
  let private_message =
    Keeper_tool_execute_path.execute_cwd_resolution_error_private_message error
  in
  Log.Keeper.warn
    ~keeper_name:meta.name
    "execute cwd resolution rejected code=%s detail=%s"
    code
    private_message;
  let message =
    match meta.sandbox_profile with
    | Docker -> Keeper_tool_execute_path.execute_cwd_resolution_error_public_message error
    | Micro_vm | Remote_ssh -> private_message
  in
  refused
    ~class_:(Keeper_tool_execute_path.execute_cwd_resolution_error_class error)
    ~fields:(typed :: ("code", `String code) :: location)
    message
;;

(* No key pre-check: [Input.of_json] is the one admission door, and its errors
   name the field that was wrong. A second key list here is a copy that
   diverges from the schema, and every schema-conformant call it did not know
   would bounce before the parser could read it (#29813). *)
let read_input ~location args =
  let refuse fields message =
    Error
      (refused
         ~class_:Tool_result.Policy_rejection
         ~fields:((typed :: fields) @ location)
         message)
  in
  match Input.of_json args with
  | Error message -> refuse [] message
  | Ok input when Keeper_shell_tool_command.requests_named_endpoint_delegation input ->
    refuse
      [ "code", `String "endpoint_does_not_support_delegated_tool" ]
      "A named SSH endpoint runs a process. Call the Keeper tool directly."
  | Ok input when Keeper_shell_tool_command.requests_delegation_with_stdin input ->
    refuse
      [ "code", `String "tool_command_reads_no_stdin" ]
      "A masc line is a tool call and reads no standard input. Omit stdin_result."
  | Ok input -> Ok input
;;

let admit ~(config : Workspace.config) ~meta ~args =
  let open Result.Syntax in
  let* endpoint = requested_endpoint ~config ~meta ~args in
  let remote_workspace_root = declared_workspace_root meta endpoint in
  let location cwd =
    Route.location_fields ~remote_workspace_root ~config ~meta ~args ~cwd
  in
  (* Every Keeper keeps to the shared execute-worktree root. The exact
     external-effect Gate is evaluated after the concrete cwd and sandbox
     target have both been resolved. *)
  let write_enabled = true in
  let* cwd =
    Keeper_tool_execute_path.resolve_tool_execute_cwd_typed
      ~remote_workspace_root
      ~config
      ~meta
      ~write_enabled
      ~args
    |> Result.map_error (fun error ->
      let requested =
        Keeper_tool_execute_path.requested_tool_execute_cwd ~config ~meta ~write_enabled ~args
      in
      cwd_refused ~meta ~location:(location requested) error)
  in
  let location = location cwd in
  let* (input : Input.execute_input) = read_input ~location args in
  let* stdin =
    Stdin.read ~base_path:config.base_path input.stdin_result
    |> Result.map_error (stdin_refusal ~location)
  in
  Ok { config; meta; args; endpoint; cwd; location; input; stdin }
;;

(* {1 On its route}

   What follows touches the sandbox, and a [defer] may run it after the turn
   has ended. *)

type attempt =
  { call : call
  ; route : Route.t
  ; receipts : Receipts.t
  ; timeout_sec : float
  }

(* The command in the form that runs. *)
type command =
  { folder : string
      (* The call's folder by the name it has on the machine that runs it. The
         path check reads the command's relative paths from that name.
         [call.cwd] stays this host's name for the Gate input, which a stored
         approval is compared with. *)
  ; ir : Masc_exec.Shell_ir.t
  ; masked : string
  ; log_text : string
  }

let task_id call = Option.map Keeper_id.Task_id.to_string call.meta.current_task_id

let location { call; route; _ } =
  match Route.remote_workspace_root route with
  | None -> call.location
  | Some _ as remote_workspace_root ->
    Route.location_fields
      ~remote_workspace_root
      ~config:call.config
      ~meta:call.meta
      ~args:call.args
      ~cwd:call.cwd
;;

(* For an answer that comes before the command is parsed. A command that parses
   is masked by what it was parsed into. *)
let unparsed_command call =
  Domain_pool_ref.submit_cpu_or_inline ~name:"execute-unparsed-command" (fun () ->
    Keeper_tool_execute_input.typed_input_command_text call.input
    |> Observability_redact.redact_text
    |> Command_secret_mask.redact_command)
;;

let refused_on_route attempt command ~class_ ?(extra = []) message =
  refused
    ~class_
    ~fields:
      ([ typed; "cmd", `String command.log_text ]
       @ attempt.route.conditions
       @ attempt.route.labels
       @ (Receipts.evidence_field (Receipts.all attempt.receipts) :: location attempt)
       @ extra)
    message
;;

let resolve_route call ~factory ~receipts ~timeout_sec =
  Route.resolve
    ~factory
    ~base_path:call.config.base_path
    ~meta:call.meta
    ~endpoint:call.endpoint
    ~cwd:call.cwd
    ~intent:call.input.intent
    ~timeout_sec
    ~on_receipt:(Receipts.record receipts)
  |> Result.map_error
       (fun ({ message; fields; class_ } : Keeper_sandbox_shell_ir_target.target_error) ->
          refused
            ~class_
            ~fields:
              ([ typed; "cmd", `String (unparsed_command call) ]
               @ Route.declared_conditions call.meta
               @ call.location
               @ fields)
            message)
;;

(* The typed input is lowered exactly once. The Shell IR is the neutral dispatch
   representation; it carries no product or inferred authorization semantics.

   [shell_ir_rewrite] is the one conversion point: stages whose program is the
   bare reserved word [masc] become delegated tool calls before dispatch. Every
   caller supplies a surface, and a lane with no turn to look a tool up in
   supplies the one that refuses
   ([Keeper_shell_tool_command.refuse_reserved_command]). There is no absent
   case: routing lives in the IR's sandbox field, so a line that skipped the
   rewrite is not refused, it runs as a host program of that name (#32730). *)
let lower attempt ~shell_ir_rewrite =
  let open Result.Syntax in
  let { call; route; _ } = attempt in
  let refuse (message, code) =
    refused
      ~class_:Tool_result.Policy_rejection
      ~fields:
        ([ typed; "cmd", `String (unparsed_command call); "code", `String code ]
         @ (Receipts.evidence_field (Receipts.all attempt.receipts) :: location attempt))
      message
  in
  let* folder, ir =
    (* Naming the folder asks realpath; it performs no Eio effect, so it runs on
       a host system thread instead of holding this domain while the kernel
       answers (#46410). *)
    Systhread_host.run ~label:"execute-shell-lowering" (fun () ->
      Keeper_sandbox_shell_ir_target.command_folder
        ~base_path:call.config.base_path
        ~keeper_name:call.meta.name
        ~target:route.target
        call.cwd
      |> Result.map (fun folder ->
        folder, Input.to_shell_ir ~sandbox:route.target ~cwd:folder call.input))
    |> Result.map_error (fun refusal ->
      refuse
        ( Keeper_remote_path.jail_refusal_to_string refusal
        , Keeper_tool_execute_path.cwd_outside_sandbox_code ))
  in
  let* ir =
    shell_ir_rewrite ir
    |> Result.map_error (fun message -> refuse (message, "shell_tool_command_rejected"))
  in
  (* Every word goes through every secret pattern, and a script can be long. *)
  let masked =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Exec_policy.sanitize_command_for_log_of_ir
        ~fallback_cmd:(Keeper_tool_execute_input.typed_input_command_text call.input)
        ir)
  in
  Ok { folder; ir; masked; log_text = Exec_policy.truncate_for_log masked }
;;

(* Execution reads the target from the IR; [target] decides which of this
   host's folders the path check accepts. *)
let dispatch ?on_output_chunk { call; timeout_sec; _ } command ~target ir =
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config:call.config call.meta in
  let host_extra_roots, host_mount_aliases =
    match target with
    | Masc_exec.Sandbox_target.Host -> [ host_root ], []
    | Masc_exec.Sandbox_target.Docker _ ->
      ( [ host_root ]
      , [ { Exec_policy.Paths.container_root = Keeper_sandbox.container_root call.meta.name
          ; host_root
          }
        ] )
    | Masc_exec.Sandbox_target.Micro_vm _
    | Masc_exec.Sandbox_target.Ssh _
    | Masc_exec.Sandbox_target.Delegated _ -> [], []
  in
  Shell.dispatch
    ~host_extra_roots
    ~host_mount_aliases
    ~workdir:command.folder
    ~sandbox:target
    ~timeout_sec
    ?stdin_content:(Option.map (fun ({ content; _ } : Stdin.t) -> content) call.stdin)
    ?on_output_chunk
    ir
;;

(* {1 Under the Gate} *)

type gate =
  { continuation_channel : Keeper_continuation_channel.t option
  ; context : (unit -> Keeper_gate.causal_context) option
  ; grant : Keeper_gate.cycle_grant option
  ; approved_input : Yojson.Safe.t option
  }

(* The box the Gate may ask for, after every cheaper authority has declined.
   The same command, folder and budget, and a target whose runner asks the shim
   for the box. The IR is rewritten with that target because execution reads the
   target from the IR: handing the effect-built IR to the box unchanged ran the
   real call and reported its exit as an observation.

   Until the Gate has read the answer this run is not yet the call's result and
   not authorized for display, so its stream shows only its lifetime, without
   the command or its output. *)
let observation attempt command =
  let { call; route; receipts; _ } = attempt in
  let status outcome =
    `Assoc [ "phase", `String "gate_observation"; "outcome", `String outcome ]
  in
  Keeper_tool_execute_observe.create
    ~execution_evidence:(fun () -> Receipts.all receipts)
    ~route:route.observe_route
    ~dispatch:(fun target ->
      Stream.during
        ~keeper_name:call.meta.name
        ~task_id:(task_id call)
        ~command:"[gate observation]"
        ~unsettled:(status "unknown")
        (fun stream ->
           let before = Receipts.mark receipts in
           let result =
             dispatch attempt command ~target (Masc_exec.Shell_ir.with_sandbox target command.ir)
           in
           let outcome =
             match Receipts.command_observation (Receipts.since receipts before) with
             | Command_result_observed -> "observation_ended"
             | Command_request_not_sent -> "request_not_sent"
             | Command_refused _ -> "refused"
             | Command_effect_unknown -> "unknown"
           in
           Stream.finish stream (status outcome);
           result))
;;

(* A Keeper whose request the box refused is told what was refused, in the same
   bytes the judge reads, so it can choose an observation-only path instead of
   waiting. *)
let refused_observation_fields observation =
  match Keeper_tool_execute_observe.outcome observation with
  | Some (Keeper_gate.Observed_refused { status; stderr; refusal_kind }) ->
    [ ( "observation"
      , Keeper_approval_queue_rules_types.observed_refusal_to_yojson
          (Keeper_gate.observed_refusal ~refusal_kind ~status ~stderr) )
    ]
  | Some
      ( Keeper_gate.Observed_result _
      | Keeper_gate.Observed_partly_refused _
      | Keeper_gate.Observation_unavailable _ )
  | None -> []
;;

let gate_request { call; route; _ } gate ~input : Keeper_gate.request =
  { keeper_name = call.meta.name
  ; operation = Keeper_gate.tool_execute_gate_operation
  ; effect_kind = Keeper_tool_effect_vocabulary.runs_command
  ; input
  ; call_summary = Keeper_tool_execute_input.typed_input_call_summary call.input
  ; base_path = call.config.base_path
  ; causal_context = Option.map (fun current -> current ()) gate.context
  ; task_id = task_id call
  ; continuation_channel = gate.continuation_channel
  ; sandbox_profile = Some route.profile
  }
;;

let authorize attempt command gate =
  let { call; route; _ } = attempt in
  let input =
    Gate_input.make
      ~input:call.args
      ~stdin:(Option.map (fun ({ reference; _ } : Stdin.t) -> reference) call.stdin)
      ~cwd:call.cwd
      ~sandbox_profile:
        (Keeper_types_profile_sandbox.sandbox_profile_to_string route.profile)
      ~sandbox_target:(Route.target_label route)
      ~ssh_endpoint:route.endpoint
      ~network_mode:route.network_mode
  in
  let drifted approved =
    Keeper_approval_request_fingerprint.request_fingerprint approved
    <> Keeper_approval_request_fingerprint.request_fingerprint input
  in
  if Option.fold ~none:false ~some:drifted gate.approved_input
  then
    Error
      (refused_on_route
         attempt
         command
         ~class_:Tool_result.Policy_rejection
         "approval_input_drifted operation=tool_execute")
  else (
    let observation = observation attempt command in
    match
      Keeper_gate.decide
        ~intent:call.input.intent
        ?cycle_grant:gate.grant
        ~shell_ir:command.ir
        ~observe:(Keeper_tool_execute_observe.observe observation)
          (* NDT-OK: this typed, caller-owned policy input is consumed only
             at the external-effect authorization boundary. *)
        ~keeper_always_allow:(Option.value ~default:false call.meta.always_allow)
        (gate_request attempt gate ~input)
    with
    | Keeper_gate.Allow authorization -> Ok authorization
    | Keeper_gate.Deferred { approval_id; reason; audit_receipts; operation = _ } ->
      let context =
        [ typed; "cmd", `String command.log_text ]
        @ route.conditions
        @ route.labels
        @ (Receipts.evidence_field (Receipts.all attempt.receipts) :: location attempt)
        @ refused_observation_fields observation
      in
      Error
        (Keeper_gate_deferred_payload.create
           ~operation:Keeper_gate.tool_execute_gate_operation
           ~approval_id
           ~reason
           ~audit_receipts
           ~context:(`Assoc context)
           ()
         |> Keeper_gate_deferred_payload.to_execution)
    | Keeper_gate.Refused refusal ->
      Error
        (refused_on_route
           attempt
           command
           ~class_:(Keeper_gate_refusal.failure_class refusal)
           ~extra:(("code", `String "gate_refused") :: Keeper_gate_refusal.fields refusal)
           (Keeper_gate_refusal.message refusal))
    | Keeper_gate.Unavailable reason ->
      Error
        (refused_on_route
           attempt
           command
           ~class_:Tool_result.Dependency_unavailable
           ~extra:
             [ "code", `String "gate_unavailable"
             ; "gate_reason", `String (Keeper_gate.unavailable_reason_to_string reason)
             ]
           "External effect was not executed because the Gate could not durably record its decision state. This Keeper remains active and may continue other work."))
;;

(* {1 Authorized} *)

let output_redaction attempt command (authorization : Keeper_gate.authorization) =
  let { call; route; _ } = attempt in
  match
    Route.secret_files_for_source
      ~source:authorization.source
      ~observed:route.bound_secret_files
      ~prepare:route.prepare_secret_files
  with
  | Ok additional_secret_files ->
    Ok
      (Redaction.snapshot
         ~additional_secret_files
         ~base_path:call.config.base_path
         ~keeper_name:call.meta.name)
  | Error (Keeper_turn_sandbox_runtime.Sandbox_unavailable detail) ->
    Error
      (refused_on_route
         attempt
         command
         ~class_:Tool_result.Runtime_failure
         ~extra:
           [ "code", `String "sandbox_guest_unavailable"
           ; "failure_stage", `String "sandbox_guest_prepare"
           ]
         ("Sandbox guest unavailable: " ^ detail))
  | Error (Keeper_turn_sandbox_runtime.Identity_unavailable detail) ->
    Error
      (refused_on_route
         attempt
         command
         ~class_:Tool_result.Runtime_failure
         ~extra:[ "code", `String "github_identity_snapshot_unavailable" ]
         ("GitHub identity snapshot unavailable: " ^ detail))
;;

(* A script that arrived inside [argv:["sh";"-c";...]] is invisible to
   everything else on this path, so it is counted here and nowhere else.
   Recognition and classification only: the dispatch is unchanged. [lowered]
   says whether the call still keeps a shell after lowering.

   Tell without refusing. Two thirds of live escapes are [;], which the IR omits
   on purpose, and an argv-shaped costume arrives as one opaque program, so the
   Gate has nothing to object to and the call runs. Refusing them would break
   work that runs today; saying nothing gives the writer no reason to stop. So
   the answer also says what the call should have been.

   It goes in the payload, not in [metadata]: metadata reaches dispatch observers
   and an MCP wire client, and not the Keeper this sentence is written for. *)
let hidden_script_advice attempt command =
  let { call; route; _ } = attempt in
  let lowered = not (Shell_costume.ir_keeps_a_shell command.ir) in
  let findings =
    (* Classifying the script parses it and realpaths its redirect targets, with
       no Eio effect: a host system thread, as for the lowering. *)
    Systhread_host.run ~label:"execute-shell-costume" (fun () ->
      Input.hidden_script_findings ~sandbox:route.target call.input)
  in
  let advice (shell, finding) =
    let tag = Shell_costume.finding_tag finding in
    Log.Keeper.info
      "shell_costume keeper=%s shell=%s finding=%s lowered=%b cmd=%s"
      call.meta.name
      shell
      tag
      lowered
      command.log_text;
    match finding with
    | Shell_costume.Outside_the_subset reason ->
      let rewrite = Keeper_tooling.Subset_rewrite.of_reason reason in
      Some
        (`Assoc
            [ "shell", `String shell
            ; "finding", `String tag
            ; "should_have_been", `String (Keeper_tooling.Subset_rewrite.to_string rewrite)
            ])
    | Shell_costume.Representable
    | Shell_costume.Refused_by_policy _
    | Shell_costume.Unparsable _ -> None
  in
  match List.filter_map advice findings with
  | [] -> []
  | advice -> [ "escaped_shell", `List advice ]
;;

type rejection =
  { code : string
  ; reason : string option
  ; class_ : Tool_result.tool_failure_class
  ; message : string
  ; extra : (string * Yojson.Safe.t) list
  }

(* The gate, parser and complexity checks judge only the Shell IR masc builds.
   An argv command is a Simple node with literal arguments; a script is an
   opaque [-c] argument of its shell. Pipes and redirects are allowed here, so
   this IR cannot produce those refusals. One firing is masc's own fault:
   Runtime_failure. Path_reject instead judges the cwd and argv path operands
   supplied by the caller, not script contents. *)
let rejection command : Shell.dispatch_error -> rejection = function
  | Gate_reject message ->
    { code = "gate_reject"
    ; reason = None
    ; class_ = Tool_result.Runtime_failure
    ; message
    ; extra = []
    }
  | Cannot_parse reason ->
    let tag = Shell.parse_reason_tag reason in
    { code = "cannot_parse"
    ; reason = Some tag
    ; class_ = Tool_result.Runtime_failure
    ; message = "Cannot parse command: " ^ tag
    ; extra = []
    }
  | Too_complex reason ->
    let tag = Shell.too_complex_reason_tag reason in
    let rewrite = Keeper_tooling.Subset_rewrite.of_reason reason in
    { code = "too_complex"
    ; reason = Some tag
    ; class_ = Tool_result.Runtime_failure
    ; message =
        Printf.sprintf
          "Command too complex: %s. %s."
          tag
          (Keeper_tooling.Subset_rewrite.to_string rewrite)
    ; extra = []
    }
  | Path_reject message ->
    { code = "path_reject"
    ; reason = None
    ; class_ = Tool_result.Policy_rejection
    ; message
    ; extra = [ "blocked_cmd", `String command.log_text ]
    }
;;

let one_log_line text =
  String.map
    (function
      | '\n' | '\r' | '\t' -> ' '
      | c -> c)
    text
  |> Exec_policy.truncate_for_log
;;

let rejected attempt command stream error =
  let { code; reason; class_; message; extra } = rejection command error in
  Log.Keeper.warn
    "shell_ir %s keeper=%s cmd=%s reason=%s"
    code
    attempt.call.meta.name
    command.log_text
    (one_log_line (Option.value reason ~default:message));
  Stream.finish
    stream
    (`Assoc
        (("rejected", `String code)
         :: Option.to_list (Option.map (fun tag -> "reason", `String tag) reason)));
  refused_on_route attempt command ~class_ ~extra message
;;

let withdrawn attempt command stream =
  Stream.finish stream (`Assoc [ "rejected", `String "withdrawn" ]);
  refused_on_route
    attempt
    command
    ~class_:Tool_result.Dependency_unavailable
    "The command did not run. This call was withdrawn before it started. If the same call was not made since, it can be made again."
;;

(* [None] is a call that was withdrawn before it started. *)
let dispatch_authorized attempt command ~source ~on_output_chunk =
  let { call; route; _ } = attempt in
  let start run =
    match route.target with
    | Masc_exec.Sandbox_target.Host ->
      Keeper_external_resource_lease.with_lease
        (Keeper_external_resource_lease.Host_cwd call.cwd)
        run
    | Masc_exec.Sandbox_target.Docker _
    | Masc_exec.Sandbox_target.Micro_vm _
    | Masc_exec.Sandbox_target.Ssh _
    | Masc_exec.Sandbox_target.Delegated _ -> Runtime_tool_withdrawal.start run
  in
  match !For_testing.dispatch_override with
  | Some override -> start override
  | None ->
    Keeper_tool_execute_observe.dispatch_authorized ~source ~on_output_chunk ~dispatch:(fun () ->
      start (fun () ->
        dispatch ~on_output_chunk attempt command ~target:route.target command.ir))
;;

(* Only the authorized dispatch's receipts say how it went: an earlier Observe
   attempt is not the result of the later effect, unless the Gate reused that
   Observe result. *)
let receipts_of_dispatch receipts ~before = function
  | Keeper_gate.Observed_in_box _ -> Receipts.all receipts
  | Keeper_gate.One_shot_resolution _
  | Keeper_gate.Exact_always_rule _
  | Keeper_gate.Keeper_always_allow
  | Keeper_gate.Workspace_always_allow
  | Keeper_gate.Readonly_sandbox
  | Keeper_gate.Local_output
  | Keeper_gate.Judged_by_cable _ -> Receipts.since receipts before
;;

let run_command attempt command ~source ~redaction ~projection =
  let { call; route; receipts; _ } = attempt in
  let keeper_name = call.meta.name in
  (* NDT-OK: wall clock is used only for elapsed telemetry, never for dispatch
     branching or policy decisions. *)
  let started = Tool_timing.start () in
  Stream.during
    ~keeper_name
    ~task_id:(task_id call)
    ~command:
      (Keeper_secret_redaction.redact_text redaction command.masked
       |> Exec_policy.truncate_for_log)
    ~unsettled:(`Assoc [ "outcome", `String "unknown" ])
    (fun stream ->
       let printer = Stream.printer stream redaction in
       let advice = hidden_script_advice attempt command in
       let before = Receipts.mark receipts in
       match
         dispatch_authorized attempt command ~source ~on_output_chunk:(Stream.print printer)
       with
       | None -> withdrawn attempt command stream
       | Some (Error error) -> rejected attempt command stream error
       | Some (Ok result) ->
         let elapsed_ms = Keeper_timing.integer_ms (Tool_timing.elapsed_ms started) in
         let stdout, stderr, output =
           Redaction.output redaction ~stdout:result.stdout ~stderr:result.stderr
         in
         let shim_route =
           match route.profile with
           | Keeper_types_profile_sandbox.Docker -> Receipts.No_shim
           | Keeper_types_profile_sandbox.Micro_vm
           | Keeper_types_profile_sandbox.Remote_ssh -> Receipts.Shim_backed
         in
         let ran : Answer.ran =
           { base_path = call.config.base_path
           ; keeper_name
           ; started
           ; elapsed_ms
           ; observed =
               Receipts.command_observation (receipts_of_dispatch receipts ~before source)
           ; shim_route
           ; receipts = Receipts.all receipts
           ; exit =
               Keeper_tool_execute_exit_report.of_completion
                 ~completion:result.status
                 ~timeout_budget:
                   (Keeper_tool_execute_input.typed_input_timeout_budget call.input)
           ; redaction
           ; stdout
           ; stderr
           ; output
           ; output_files = result.output_files
           ; projection
           ; location = location attempt
           ; conditions = route.conditions
           ; labels = route.labels
           ; advice
           }
         in
         let status = Answer.status ran in
         Log.Keeper.info
           "shell_ir dispatch keeper=%s sandbox=%s status=%s elapsed_ms=%d"
           keeper_name
           (Keeper_types_profile_sandbox.sandbox_profile_to_string route.profile)
           (Yojson.Safe.to_string status)
           elapsed_ms;
         Stream.settle printer ~stdout ~stderr status;
         Answer.execution ran)
;;

let run_authorized attempt command (authorization : Keeper_gate.authorization) ~projection =
  Log.Keeper.info
    ~keeper_name:attempt.call.meta.name
    "Execute result authorization operation=tool_execute source=%s"
    (Keeper_gate.authorization_source_to_string authorization.source);
  (match output_redaction attempt command authorization with
   | Error answer -> answer
   | Ok redaction ->
     run_command attempt command ~source:authorization.source ~redaction ~projection)
  |> Keeper_tool_execution.with_gate_authorization authorization
;;

let run call ~factory ~gate ~shell_ir_rewrite ~projection =
  (* A deferred run may start before or after the requesting turn leaves.
     Its own command, never the return of its receipt, ends the handoff. *)
  Keeper_sandbox_remote.with_workspace_dispatch ~fresh:true @@ fun () ->
  let open Result.Syntax in
  let receipts = Receipts.create () in
  let timeout_sec = Keeper_tool_execute_input.typed_input_timeout_sec call.input in
  let answer =
    let* route = resolve_route call ~factory ~receipts ~timeout_sec in
    let attempt = { call; route; receipts; timeout_sec } in
    let* command = lower attempt ~shell_ir_rewrite in
    let+ authorization = authorize attempt command gate in
    run_authorized attempt command authorization ~projection
  in
  match answer with
  | Ok answer | Error answer -> answer
;;

let handle_tool_execute_with_outcome
      ~turn_sandbox_factory
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?replay_gate_input
      ?defer
      ~shell_ir_rewrite
      ~result_projection
      ~args
      ()
  =
  match admit ~config ~meta ~args with
  | Error answer -> answer
  | Ok call ->
    let gate =
      { continuation_channel
      ; context = gate_context
      ; grant = gate_grant
      ; approved_input = replay_gate_input
      }
    in
    let run ~turn_sandbox_factory =
      run
        call
        ~factory:turn_sandbox_factory
        ~gate
        ~shell_ir_rewrite
        ~projection:result_projection
    in
    (match defer with
     | None -> run ~turn_sandbox_factory
     | Some defer -> defer run)
;;

let handle_tool_execute
      ~turn_sandbox_factory
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~shell_ir_rewrite
      ~result_projection
      ~args
      ()
  =
  (handle_tool_execute_with_outcome
     ~turn_sandbox_factory
     ~config
     ~meta
     ?continuation_channel
     ?gate_context
     ?gate_grant
     ~shell_ir_rewrite
     ~result_projection
     ~args
     ())
    .raw_output
;;
