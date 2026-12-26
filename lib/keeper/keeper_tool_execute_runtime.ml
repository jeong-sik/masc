open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile
open Keeper_tool_shared_runtime

(* The one field of an Execute payload that measures the call instead of
   answering it. Every payload below writes it under this name, and
   [answer_of_output] leaves it out, so the repeat guard does not read two
   identical runs as progress (2026-08-24: [gh auth status] four times, the
   outputs differing only here). *)
let execution_time_field = "execution_time_ms"

(* Process-local observation identity. It is not a durable tool-call ID. *)
let execute_stream_counter = Atomic.make 0

let start_execute_stream ~keeper_name ~stream_id ~task_id ~command =
  try
    Keeper_keepalive_signal.record_execute_stream_start
      ~keeper_name ~stream_id ~task_id ~command
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Dashboard.warn "execute stream start callback failed keeper=%s: %s"
      keeper_name (Printexc.to_string exn)
;;

let finish_execute_stream ~keeper_name ~stream_id ~task_id ~ended ~status =
  if not !ended then (
    let record () =
      ended := true;
      try
        Keeper_keepalive_signal.record_execute_stream_end
          ~keeper_name ~stream_id ~task_id ~status
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
        Log.Dashboard.warn "execute stream end callback failed keeper=%s: %s"
          keeper_name (Printexc.to_string exn)
    in
    match Fs_compat.execution_context () with
    | Fs_compat.Eio_fiber -> Eio.Cancel.protect record
    | Fs_compat.Non_eio -> record ())
;;

type command_observation =
  | Command_result_observed
  | Command_request_not_sent
  | Command_refused of string  (* The shim's reason. *)
  | Command_effect_unknown

(* How far the run got, by the shim's own receipt. A shim error alone does not
   say: it also reports output the shim could not deliver after the program
   ran. *)
let program_never_started = function
  | Exec_ssh_protocol.Refused
  | Exec_ssh_protocol.Refused_socket
  | Exec_ssh_protocol.Refused_write
  | Exec_ssh_protocol.Setup_failed
  | Exec_ssh_protocol.Exec_failed -> true
  | Exec_ssh_protocol.Sandbox_applied
  | Exec_ssh_protocol.Child_ack_unavailable -> false
;;

(* A failed stage whose request was not sent, or that the shim refused before
   its program started, is pre-effect only when no other stage in this dispatch
   might have run. A missing optional receipt can coexist with a valid process
   trailer and is not a transport failure. *)
let command_observation receipts =
  let refusal, not_sent, unknown, other =
    List.fold_left (fun (refusal, not_sent, unknown, other) -> function
      | Keeper_sandbox_remote.Execution_unavailable
          (Request_not_sent | Request_withheld_at_deadline | Connection_not_ready) ->
        refusal, true, unknown, other
      | Execution_observed
          ( { Exec_ssh_protocol.boundary; _ }
          , { Exec_ssh_protocol.shim_error = Some reason; _ } )
        when program_never_started boundary -> Some reason, not_sent, unknown, other
      | Execution_unavailable (Transport_unavailable _ | Shim_refused_without_receipt)
      | Execution_observed (_, { Exec_ssh_protocol.shim_error = Some _; _ }) ->
        refusal, not_sent, true, other
      | Execution_unavailable (Peer_receipt_missing | Invalid_receipt _)
      | Execution_observed _ -> refusal, not_sent, unknown, true)
      (None, false, false, false) receipts
  in
  if unknown || (other && (not_sent || Option.is_some refusal))
  then Command_effect_unknown
  else (
    match refusal with
    | Some reason -> Command_refused reason
    | None -> if not_sent then Command_request_not_sent else Command_result_observed)
;;

let answer_of_output output_text =
  match Yojson.Safe.from_string output_text with
  | `Assoc fields ->
    Some
      (`Assoc
          (List.filter
             (fun (key, _) -> not (String.equal key execution_time_field))
             fields))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
  | exception Yojson.Json_error _ -> None
;;

let model_execute_location_fields ~remote_workspace_root ~config ~meta ~args ~cwd =
  [ ( "execution_location"
    , Keeper_sandbox_repo_path.execution_location_json
        ~remote_workspace_root ~config ~meta ~args ~cwd )
  ]

let shim_execution_evidence_json receipts =
  `Assoc
    [ "status", `String (match receipts with [] -> "not_observed" | _ :: _ -> "recorded")
    ; "receipts", `List
        (List.map Keeper_sandbox_remote.execution_observation_to_yojson receipts)
    ]

(* The usual shell receipt: an effect the shim ran inside the sandbox it
   applied, with no shim error. Every mode, boundary and unavailable reason is
   named so a new one has to be placed here. *)
let observation_is_ordinary_effect = function
  | Keeper_sandbox_remote.Execution_unavailable
      ( Keeper_sandbox_remote.Request_not_sent
      | Keeper_sandbox_remote.Request_withheld_at_deadline
      | Keeper_sandbox_remote.Connection_not_ready
      | Keeper_sandbox_remote.Transport_unavailable _
      | Keeper_sandbox_remote.Peer_receipt_missing
      | Keeper_sandbox_remote.Invalid_receipt _
      | Keeper_sandbox_remote.Shim_refused_without_receipt ) -> false
  | Keeper_sandbox_remote.Execution_observed
      ({ Exec_ssh_protocol.mode; boundary }, trailer) ->
    let ran_as_effect =
      match mode with
      | Exec_ssh_protocol.Effect -> true
      | Exec_ssh_protocol.Observe | Exec_ssh_protocol.Guest_local -> false
    in
    let applied =
      match boundary with
      | Exec_ssh_protocol.Sandbox_applied -> true
      | Exec_ssh_protocol.Setup_failed
      | Exec_ssh_protocol.Exec_failed
      | Exec_ssh_protocol.Child_ack_unavailable
      | Exec_ssh_protocol.Refused
      | Exec_ssh_protocol.Refused_socket
      | Exec_ssh_protocol.Refused_write -> false
    in
    ran_as_effect && applied && Option.is_none trailer.Exec_ssh_protocol.shim_error

(* A completed call shows the model its shell receipts only when they are not
   one usual receipt, so an Observe or Guest_local stage, a refusal, a setup
   failure, a missing acknowledgement, a missing receipt or several stages
   still reach it (#34112). The ledger's [execution_evidence] keeps every
   receipt either way (#39035). *)
let model_shim_evidence_fields receipts =
  match receipts with
  | [ observation ] when observation_is_ordinary_effect observation -> []
  | [] | [ _ ] | _ :: _ :: _ ->
    [ "shim_execution_evidence", shim_execution_evidence_json receipts ]

let model_execute_cwd_resolution_error ~remote_workspace_root ~config ~meta ~args ~cwd error =
  let code = Keeper_tool_execute_path.execute_cwd_resolution_error_code error in
  let private_message =
    Keeper_tool_execute_path.execute_cwd_resolution_error_private_message error
  in
  Log.Keeper.warn
    ~keeper_name:meta.name
    "execute cwd resolution rejected code=%s detail=%s"
    code
    private_message;
  let fields =
    [ "typed", `Bool true; "code", `String code ]
    @ model_execute_location_fields ~remote_workspace_root ~config ~meta ~args ~cwd
  in
  let message =
    match meta.sandbox_profile with
    | Docker ->
      Keeper_tool_execute_path.execute_cwd_resolution_error_public_message error
    | Micro_vm | Remote_ssh -> private_message
  in
  Keeper_tool_execution.failure
    ~class_:(Keeper_tool_execute_path.execute_cwd_resolution_error_class error)
    ~effect_disposition:Tool_result.Proven_pre_effect
    (error_json ~fields message)

let sandbox_target_label = function
  | Masc_exec.Sandbox_target.Host -> "host"
  | Masc_exec.Sandbox_target.Docker { image; _ } -> "docker:" ^ image
  | Masc_exec.Sandbox_target.Micro_vm { image; _ } -> "microvm:" ^ image
  | Masc_exec.Sandbox_target.Ssh { endpoint; _ } -> "ssh:" ^ endpoint.host
  | Masc_exec.Sandbox_target.Delegated _ -> "delegated"
;;

(* The Gate operation name this runtime submits under. Shared with the replay
   path so the two cannot drift apart into an unsupported-replay repair. *)
let gate_operation = Keeper_gate.tool_execute_gate_operation

(* The resolved [cwd] is upserted into the wrapped arguments as well as the
   envelope: replay hands back [input] verbatim, so the arguments alone must
   name the directory the operator approved. Owning the upsert here keeps the
   producer and its inverse [replay_args_of_gate_input] pinned by the same
   round-trip test (#26143). *)
(* [sandbox_target] names an SSH route by its host alone, and one host can
   carry several accounts, each declared as its own endpoint. The declaration
   says which account and which root the approval was granted for, as the
   write Gate's input does ([Keeper_tool_filesystem_runtime_write_gate]). A
   route that is not SSH adds nothing, so its input is what it was. *)
let ssh_endpoint_gate_fields = function
  | None -> []
  | Some (endpoint : Exec_ssh_endpoint.t) ->
    [ ( "endpoint"
      , `Assoc
          [ "name", `String endpoint.name
          ; "config_toml", `String (Exec_ssh_endpoint.to_toml endpoint)
          ] )
    ]
;;

(* What the command reads is part of what it does: [sh] and [python3 -] run
   their input. The call names those bytes by hash alone, so the request
   carries the store's own reference to them: whoever judges it reads how many
   there are and how they begin and end, and the blob sweep keeps them while
   the request waits. *)
let stdin_gate_fields = function
  | None -> []
  | Some reference -> [ "stdin", Tool_output.normalized_artifact_ref_to_json reference ]
;;

let execute_gate_input
      ~input
      ~stdin
      ~cwd
      ~sandbox_profile
      ~sandbox_target
      ~ssh_endpoint
      ~network_mode
  =
  `Assoc
    ([ "schema", `String "masc.keeper_gate.request.v1"
     ; "input", Keeper_tool_execute_input.assoc_upsert "cwd" (`String cwd) input
     ; "cwd", `String cwd
     ; "sandbox_profile", `String sandbox_profile
     ; "sandbox_target", `String sandbox_target
     ; ( "network_mode"
       , `String (Keeper_types_profile_sandbox.network_mode_to_string network_mode) )
     ]
     @ stdin_gate_fields stdin
     @ ssh_endpoint_gate_fields ssh_endpoint)
;;

(* Inverse of [execute_gate_input]. The producer owns the argument schema and
   the effect encoding, so it owns the inversion — replay only decides whether
   to spend the grant.

   Unlike the write path, nothing is reconstructed: the approved tool
   arguments were stored verbatim under [input], because the Gate request
   wraps them with execution context rather than re-encoding them. [stdin]
   is the store's reference to the result [input] names by hash. The surrounding
   [cwd]/[sandbox_*]/[endpoint]/[network_mode] fields describe where the
   approval was granted; the handler re-derives them from the current turn, and a
   divergence there fails the canonical-input match rather than silently
   executing somewhere else. *)
let replay_args_of_gate_input input =
  match input with
  | `Assoc fields ->
    (match List.assoc_opt "input" fields with
     | Some args -> Ok args
     | None -> Error "approved Gate input has no input")
  | _ -> Error "approved Gate input is not an object"
;;

let execute_secret_redaction
      ~additional_secret_files
      ~base_path
      ~keeper_name
  =
  Keeper_secret_redaction.snapshot_with_additional_secret_files_waiting
    ~redact_identity_scalars:
      File_setting.(read redact_account_names)
    ~additional_secret_files
    ~base_path
    ~keeper_name

let redact_execute_text redaction text =
  Keeper_secret_redaction.redact_text redaction text

(* Every byte the command printed is matched against the Keeper's own secret
   values and the known secret shapes. A long output goes to the worker pool,
   with the copy of the patterns that belongs to that worker's domain. The
   command has ended by now, so a turn cancelled here still gets the output
   back: its live stream and its capture must say how the command ended. *)
let redact_execute_output redaction ~stdout ~stderr =
  let mask redaction =
    let stdout = redact_execute_text redaction stdout in
    let stderr = redact_execute_text redaction stderr in
    let output =
      if String.equal stderr "" then stdout else stdout ^ stderr
    in
    stdout, stderr, output
  in
  if String.length stdout + String.length stderr < Safe_ops.json_parse_offload_min_bytes
  then mask redaction
  else
    Domain_pool_ref.submit_cpu_to_end_or_inline ~name:__FUNCTION__ (fun () ->
      mask (Keeper_secret_redaction.copy_for_current_domain redaction))

(* The ceiling a placement names is the ceiling of the projection this call's
   result crosses on its way to the model, resolved for the lane running it.
   Holding stdout back at a narrower global bound would spill output the lane
   had declared (maxResultSizeChars) it would take inline. *)
let composable_output_fields ~placement ~base_path ~stdout ~stderr ~output =
  let inline =
    match (placement : Keeper_execute_output_files.placement) with
    | Inline_when_at_most ceiling_bytes ->
      String.length output <= ceiling_bytes && String_util.is_valid_utf8 output
    | Stored -> false
  in
  if inline
  then Ok (Keeper_execute_output_files.Returned_inline, [ "output", `String output ])
  else
    try
      let store = Tool_blob_store.create ~base_path in
      let store_stream bytes = Tool_blob_store.put_durable store ~bytes ~mime:"text/plain" in
      Ok
        ( Keeper_execute_output_files.Stored_as_artifacts
        , Keeper_execute_output_files.stream_artifact_fields
            ~output:(store_stream output)
            ~stdout:(store_stream stdout)
            ~stderr:(store_stream stderr) )
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> Error (Printexc.to_string exn)

let secret_files_for_source ~source ~observed ~prepare =
  match source with
  | Keeper_gate.Observed_in_box _ -> Ok (observed ())
  | Keeper_gate.One_shot_resolution _
  | Keeper_gate.Exact_always_rule _
  | Keeper_gate.Keeper_always_allow
  | Keeper_gate.Workspace_always_allow
  | Keeper_gate.Readonly_sandbox
  | Keeper_gate.Local_output
  | Keeper_gate.Judged_by_cable _ -> prepare ()
;;

module For_testing = struct
  let secret_files_for_source = secret_files_for_source

  (* Test seam: when set, [handle_tool_execute_typed] routes its dispatch
     through this override instead of the real shell dispatch. The override
     returns a controlled [Execute_shell_ir.dispatch_error] so tests can
     drive each rejected-dispatch branch through the real production wiring
     (stream start -> dispatch -> stream end) without spawning a process. *)
  let dispatch_override
      : (unit ->
        ( Masc_exec.Exec_dispatch.dispatch_result
        , Keeper_tooling.Execute_shell_ir.dispatch_error )
        result)
        option ref
    = ref None

  let model_execute_location_fields = model_execute_location_fields
  let redact_execute_output_with_additional_secret_files
        ~additional_secret_files
        ~base_path
        ~keeper_name
        ~stdout
        ~stderr
    =
    let redaction =
      execute_secret_redaction
        ~additional_secret_files
        ~base_path
        ~keeper_name
    in
    redact_execute_output redaction ~stdout ~stderr

  let redact_execute_output ~base_path ~keeper_name ~stdout ~stderr =
    redact_execute_output_with_additional_secret_files
      ~additional_secret_files:[]
      ~base_path
      ~keeper_name
      ~stdout
      ~stderr

end

(* Typed Execute input projections extracted to
   [Keeper_tool_execute_input] (godfile decomp). *)
let assoc_upsert = Keeper_tool_execute_input.assoc_upsert
let typed_input_command_text = Keeper_tool_execute_input.typed_input_command_text
let typed_input_timeout_sec = Keeper_tool_execute_input.typed_input_timeout_sec
let typed_input_timeout_budget = Keeper_tool_execute_input.typed_input_timeout_budget
let typed_validation_error_text = Keeper_tool_execute_input.typed_validation_error_text

(* Backend target helpers for typed Shell IR dispatch. *)
let guest_sandbox_target = Keeper_sandbox_shell_ir_target.guest_target

type dispatch_bundle =
  { sandbox : Masc_exec.Sandbox_target.t
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; execution_conditions : (string * Yojson.Safe.t) list
    (* What the call runs under. The model reads them in the result of a
       command that ran, beside its exit, as it does in a failure carrying the
       typed context: [gh] without a network calls a good token invalid, and
       only the network mode says why (#32799). *)
  ; route_labels : (string * Yojson.Safe.t) list
    (* Which route ran the call. A failure carrying the typed context shows
       them to the model; a command that ran records them only as ledger
       evidence, because they are the same on every call (#39035). *)
  ; base_host_env : string array option
  ; github_secret_files :
      unit ->
      ( string list
      , Keeper_turn_sandbox_runtime.github_identity_preparation_error )
        result
  ; observed_github_secret_files : unit -> string list
  ; observe_route : unit -> Keeper_sandbox_shell_ir_target.observe_route
    (* Where this call can run boxed before the judge is asked.
       Lazy: resolving it may acquire the guest. *)
  ; cleanup : unit -> unit
  }

let input_with_cwd cwd (input : Keeper_tool_execute_typed_input.execute_input) =
  { input with Keeper_tool_execute_typed_input.cwd = Some cwd }

(* The free-disk floor of a remote endpoint guards what a call leaves on its
   disk. A call that requests an effect keeps it. An [Auto] call is an
   observation unless the Gate judges and approves it as an effect, and a host
   under the floor still answers an observation. *)
let remote_access_of_intent : Keeper_tool_execute_typed_input.intent
    -> Keeper_sandbox_remote.access = function
  | Keeper_tool_execute_typed_input.Auto -> Keeper_sandbox_remote.Read_only
  | Keeper_tool_execute_typed_input.Request_effect -> Keeper_sandbox_remote.Read_write
;;

type stored_stdin =
  { content : string
  ; reference : Tool_output.artifact_ref
  }

(* The store keeps bytes under their hash and no media type. *)
let stored_stdin_mime = "application/octet-stream"

(* The stored result a call names as its input. It is read on the caller's
   turn, so a result the store does not hold refuses the call before the Gate
   is asked and before a background run is accepted, and an approved call
   reads the bytes its approval named: the sha256 is part of the Gate input. *)
let stored_stdin ~base_path = function
  | None -> Ok None
  | Some sha256 ->
    (match
       (* The whole result is read and hashed: a host thread's work. *)
       Systhread_host.run ~label:"execute-stored-stdin" (fun () ->
         Tool_blob_store.fetch_bounded
           (Tool_blob_store.create ~base_path)
           ~sha256
           ~max_bytes:Masc_exec.Exec_dispatch.max_sandbox_stdin_bytes)
     with
     | Ok (Some content) ->
       Tool_output.make_artifact_ref
         ~sha256
         ~bytes:(String.length content)
         ~preview:(Tool_blob_store.make_preview content)
         ~mime:stored_stdin_mime
       |> Result.map (fun reference -> Some { content; reference })
       |> Result.map_error (fun error ->
         ( Tool_result.Policy_rejection
         , "stored_result_unreadable"
         , Tool_output.make_error_to_string error ))
     | Ok None ->
       Error
         ( Keeper_blob_lookup_failure.failure_class Keeper_blob_lookup_failure.Absent
         , "stored_result_not_found"
         , "No stored result has this sha256. Copy the value a result's marker \
            writes as sha256=, not its answer_sha256=." )
     | Error (Tool_blob_store.Too_large { actual; maximum; path = _ }) ->
       Error
         ( Tool_result.Policy_rejection
         , "stored_result_too_large"
         , Printf.sprintf
             "The stored result has %d bytes and a command reads at most %d \
              from its standard input. Read the part you need with \
              keeper_artifact_read."
             actual
             maximum )
     | Error
         (( Tool_blob_store.Invalid_sha256 _
          | Tool_blob_store.Owned_read_failed _
          | Tool_blob_store.Invalid_max_bytes _
          | Tool_blob_store.Integrity_mismatch _ ) as error) ->
       Error
         ( Keeper_blob_lookup_failure.failure_class_of_blob_store_error error
         , "stored_result_unreadable"
         , Tool_blob_store.fetch_error_to_string error ))
;;

let handle_tool_execute_typed
      ~(turn_sandbox_factory : Keeper_sandbox_factory.t option)
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?replay_gate_input
      ?defer
      ~shell_ir_rewrite
      ~(result_projection : Tool_output.model_projection)
      ~(args : Yojson.Safe.t)
      ()
  =
  let inline_ceiling_bytes = Tool_output.inline_ceiling_bytes result_projection in
  (* The endpoint this call runs on is settled here, once. The cwd, the Gate
     input and the dispatch below all read this value: runtime.toml is read
     again by every resolution, so resolving twice could approve one account
     and run on another. A deferred run keeps it too. *)
  let endpoint =
    match Keeper_tool_execute_typed_input.requested_endpoint args with
    | Error detail ->
      Error (Tool_result.Policy_rejection, error_json ~fields:[ "typed", `Bool true ] detail)
    | Ok requested ->
      Keeper_tool_call_endpoint.resolve ~config ~meta ~requested
      |> Result.map_error (fun (refusal : Keeper_tool_call_endpoint.refusal) ->
        refusal.class_, error_json refusal.detail)
  in
  match endpoint with
  | Error (class_, payload) -> Keeper_tool_execution.failure
      ~class_
      ~effect_disposition:Tool_result.Proven_pre_effect payload
  | Ok endpoint ->
  (* The Keeper's root where the command runs: on the ssh endpoint or in the
     microVM guest. Execute reports its cwd in that namespace. *)
  let remote_workspace_root = match meta.sandbox_profile with
    | Remote_ssh -> Option.map (fun (endpoint : Exec_ssh_endpoint.t) ->
        Keeper_sandbox_remote.openssh_keeper_root endpoint ~keeper_name:meta.name) endpoint
    | Micro_vm -> Some (Keeper_sandbox_microvm.keeper_work_root ~keeper_name:meta.name)
    | Docker -> None in
  match
    Keeper_tool_execute_path.resolve_tool_execute_cwd_typed
      ~remote_workspace_root
      ~config
      ~meta
      (* Keep all keepers on the shared execute-worktree root. The exact
         external-effect Gate is evaluated after the concrete cwd and sandbox
         target have both been resolved. *)
      ~write_enabled:true
      ~args
  with
    | Error e ->
      let cwd =
        Keeper_tool_execute_path.requested_tool_execute_cwd
          ~config
          ~meta
          ~write_enabled:true
          ~args
      in
      model_execute_cwd_resolution_error ~remote_workspace_root ~config ~meta ~args ~cwd e
    | Ok cwd ->
        let model_location_fields =
          model_execute_location_fields ~remote_workspace_root ~config ~meta ~args ~cwd
      in
      let typed_args = assoc_upsert "cwd" (`String cwd) args in
      match Keeper_tool_execute_typed_input.of_json typed_args with
      | Error e ->
        Keeper_tool_execution.failure
          ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (error_json
             ~fields:
               ([ "typed", `Bool true ] @ model_location_fields)
             e)
      | Ok input ->
        (match Keeper_tool_execute_typed_input.validate input with
         | Error e ->
           let fields =
             [ "typed", `Bool true ] @ model_location_fields
           in
           Keeper_tool_execution.failure
             ~class_:Tool_result.Policy_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect
             (error_json ~fields (typed_validation_error_text e))
         | Ok () when Keeper_shell_tool_command.requests_named_endpoint_delegation input ->
           Keeper_tool_execution.failure
             ~class_:Tool_result.Policy_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect
             (error_json
                ~fields:
                  ([ "typed", `Bool true
                   ; "code", `String "endpoint_does_not_support_delegated_tool"
                   ] @ model_location_fields)
                "A named SSH endpoint runs a process. Call the Keeper tool directly.")
         | Ok () when Keeper_shell_tool_command.requests_delegation_with_stdin input ->
           Keeper_tool_execution.failure
             ~class_:Tool_result.Policy_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect
             (error_json
                ~fields:
                  ([ "typed", `Bool true
                   ; "code", `String "tool_command_reads_no_stdin"
                   ] @ model_location_fields)
                "A masc line is a tool call and reads no standard input. Omit stdin_result.")
         | Ok () ->
        match stored_stdin ~base_path:config.base_path input.stdin_result with
        | Error (class_, code, message) ->
          Keeper_tool_execution.failure
            ~class_
            ~effect_disposition:Tool_result.Proven_pre_effect
            (error_json
               ~fields:([ "typed", `Bool true; "code", `String code ] @ model_location_fields)
               message)
        | Ok stdin ->
        let stdin_content = Option.map (fun stdin -> stdin.content) stdin in
        (* Everything above ran on the caller's turn: the endpoint, the cwd
           jail, the typed input and the stored result it names are checked
           before a deferred call is accepted, so a refusal comes back at once.
           What follows touches the sandbox, and a [defer] may run it after
           this turn has ended, so it takes the factory it should use instead
           of closing over the turn's. *)
        let continue ~turn_sandbox_factory =
        let cmd = typed_input_command_text input in
        (* For an answer that comes before the command is parsed. *)
        let unparsed_cmd_for_log =
          Observability_redact.redact_text cmd |> Command_secret_mask.redact_command
        in
        let timeout_budget = typed_input_timeout_budget input in
        let timeout_sec = typed_input_timeout_sec input in
        (* This collector belongs to exactly this tool execution. Both an
           Observe attempt and later authorized stages append their own
           response, without consulting endpoint-wide latest status. *)
        let shim_receipts = Atomic.make [] in
        let on_receipt receipt =
          Lockfree_atomic.update shim_receipts (fun receipts -> receipt :: receipts)
        in
        let current_shim_receipts () = List.rev (Atomic.get shim_receipts) in
        let shim_receipt_fields () =
          [ "shim_execution_evidence"
          , shim_execution_evidence_json (current_shim_receipts ()) ]
        in
        let sandbox_profile, effective_network =
          Keeper_sandbox_runner.effective_sandbox_profile ~meta
        in
        (* The conditions a result was produced under. A resolved route passes
           its own frozen profile and backend: this meta snapshot, which the
           hook rereads on every call, must not name a backend other than the
           one the route's guest boots on. *)
        let execution_condition_fields
              ~(sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile)
              ~(microvm_backend : Keeper_microvm_backend.t option)
              ~network_mode
          =
          [ "network_mode"
          , `String
              (Keeper_types_profile_sandbox.network_mode_to_string network_mode)
          ]
          @ (match sandbox_profile, microvm_backend with
             | Micro_vm, Some backend ->
               [ "microvm_backend", `String (Keeper_microvm_backend.to_string backend) ]
             | Micro_vm, None | Docker, _ | Remote_ssh, _ -> [])
        in
        let capture_dir =
          Keeper_execute_output_files.capture_directory ~base_path:config.base_path
        in
        let resolved_dispatch =
          match Keeper_sandbox_factory.resolve_opt turn_sandbox_factory ~cwd with
          | No_factory ->
            (match sandbox_profile with
             | Remote_ssh -> Ok `Remote_ssh
             | Docker | Micro_vm ->
               Error
                 (Keeper_sandbox_shell_ir_target.target_error
                    ~class_:Tool_result.Runtime_failure
                    "typed Shell IR guest dispatch requires a turn sandbox factory (no factory provided)"))
          | Remote_ssh_profile ->
            if sandbox_profile = Remote_ssh
            then Ok `Remote_ssh
            else
              Error
                (Keeper_sandbox_shell_ir_target.profile_contract_mismatch
                   ~expected:sandbox_profile
                   ~actual:Remote_ssh)
          | Runtime binding ->
            guest_sandbox_target
              ~on_receipt
              ~capture_dir
              ~binding
              ~meta
              ~cwd
              ~timeout_sec
              ~base_path:config.base_path
              ()
            |> Result.map (fun dispatch -> `Guest dispatch)
        in
        let dispatch_sandbox =
          match resolved_dispatch with
          | Error _ as error -> error
          | Ok `Remote_ssh ->
            (* Host identity projection is deliberately absent: the remote
               shim synthesizes its own minimal environment. The Keeper's
               secret env the endpoint lists rides with each command
               ([Keeper_sandbox_shell_ir_target.ssh_target]). *)
            (let target = match endpoint with
              | None -> Error (Keeper_sandbox_shell_ir_target.target_error
                  ~class_:Tool_result.Dependency_unavailable "remote_ssh_endpoint_unavailable")
              | Some endpoint -> Keeper_sandbox_shell_ir_target.ssh_target
                 ~endpoint
                 ~capture_dir
                 ~on_receipt
                 ~access:(remote_access_of_intent input.intent)
                 ~base_path:config.base_path
                 ~meta
                 ~timeout_sec
                 ()
             in match target with
             | Error error -> Error error
             | Ok dispatch ->
               let endpoint_fields =
                 match dispatch.target with
                 | Masc_exec.Sandbox_target.Ssh { endpoint; _ } ->
                   [ Keeper_tool_call_endpoint.result_field, `String endpoint.name
                   ; "remote_host", `String endpoint.host
                   ]
                 | Host | Docker _ | Micro_vm _ | Delegated _ -> []
               in
               Ok
                 { sandbox = dispatch.target
                 ; sandbox_profile = Remote_ssh
                 ; network_mode = effective_network
                 ; execution_conditions =
                     (* An SSH route boots no microVM. *)
                     execution_condition_fields ~sandbox_profile:Remote_ssh ~microvm_backend:None
                       ~network_mode:effective_network
                 ; route_labels =
                     [ "requested_sandbox", `String "remote_ssh"
                     ; "via", `String "remote_ssh"
                     ; "sandbox_profile", `String "remote_ssh"
                     ]
                     @ endpoint_fields
                 ; base_host_env = None
                 ; github_secret_files = (fun () -> Ok [])
                 ; observed_github_secret_files = (fun () -> [])
                 ; observe_route = dispatch.observe_route
                 ; cleanup = Fun.id
                 })
          (* The factory result is the sole route authority. Its frozen guest
             profile selects both the concrete target and the Gate label, so
             a later meta snapshot cannot split execution from observability. *)
          | Ok (`Guest (dispatch : Keeper_sandbox_shell_ir_target.guest_dispatch)) ->
            let label =
              Keeper_types_profile_sandbox.sandbox_profile_to_string
                dispatch.sandbox_profile
            in
            Ok
              { sandbox = dispatch.target
              ; sandbox_profile = dispatch.sandbox_profile
              ; network_mode = dispatch.network_mode
              ; execution_conditions =
                  execution_condition_fields ~sandbox_profile:dispatch.sandbox_profile
                    ~microvm_backend:dispatch.microvm_backend ~network_mode:dispatch.network_mode
              ; route_labels =
                  [ "requested_sandbox", `String label
                  ; "via", `String label
                  ; "sandbox_profile", `String label
                  ]
              ; base_host_env = None
              ; github_secret_files =
                  (fun () ->
                     Keeper_turn_sandbox_runtime.prepare_github_identity_secret_files
                       ~timeout_sec
                       dispatch.runtime)
              ; observed_github_secret_files =
                  (fun () ->
                     Keeper_turn_sandbox_runtime.github_identity_secret_files
                       dispatch.runtime)
              ; observe_route = dispatch.observe_route
              ; cleanup = Fun.id
              }
        in
        (match dispatch_sandbox with
         | Error ({ message; fields; class_ } : Keeper_sandbox_shell_ir_target.target_error) ->
           Keeper_tool_execution.failure
             ~class_
             ~effect_disposition:Tool_result.Proven_pre_effect
             (error_json
                ~fields:
                  ([ "typed", `Bool true; "cmd", `String unparsed_cmd_for_log ]
                   (* No route was resolved, so the meta's declaration is all
                      there is to name. *)
                   @ execution_condition_fields ~sandbox_profile
                       ~microvm_backend:meta.microvm_backend ~network_mode:effective_network
                   @ model_location_fields
                   @ fields)
                message)
         | Ok dispatch_bundle ->
        Fun.protect ~finally:dispatch_bundle.cleanup (fun () ->
        let dispatch_sandbox = dispatch_bundle.sandbox in
        let execution_conditions = dispatch_bundle.execution_conditions in
        let sandbox_extra_fields = execution_conditions @ dispatch_bundle.route_labels in
        let base_host_env = dispatch_bundle.base_host_env in
        let dispatched_location_fields () =
          (* [Host] is unreachable on this lane: every profile a keeper may
             declare builds a guest or SSH target. The arm stays because
             [Sandbox_target.t] is the general execution type and other
             callers do run on this host; it answers with the same fields the
             other targets do rather than describing a keeper that cannot
             exist. *)
          match dispatch_sandbox with
          | Masc_exec.Sandbox_target.Host
          | Docker _ -> model_location_fields
          | Micro_vm { workspace_root; _ } ->
            model_execute_location_fields
              ~remote_workspace_root:(Some workspace_root)
              ~config ~meta ~args ~cwd
          | Ssh { endpoint; _ } ->
            model_execute_location_fields
              ~remote_workspace_root:(Some endpoint.workspace_root)
              ~config ~meta ~args ~cwd
          | Masc_exec.Sandbox_target.Delegated _ ->
            (* Unreachable from a profile-built target today (no profile
               builds one); a delegated stage is labelled where the
               delegation is minted, not here. *)
            model_location_fields
        in
        let dispatched_model_location_fields () =
          shim_receipt_fields () @ dispatched_location_fields ()
        in
        (* Lower the validated typed input exactly once. The resulting Shell IR
           is the neutral dispatch representation; it carries no product or
           inferred authorization semantics. *)
        (* The one conversion point.  Stages
           whose program is the bare reserved word [masc] become delegated
           tool calls before dispatch.  Every caller supplies a surface, and
           a lane with no turn to look a tool up in supplies the one that
           refuses ([Keeper_shell_tool_command.refuse_reserved_command]).
           There is no absent case: routing lives in the IR's sandbox field,
           so a line that skipped the rewrite is not refused, it runs as a
           host program of that name (#32730).  A refusal reads as a typed
           refusal with its own code; every refusal travels the same failure
           shape below. *)
        (* The lowered command carries its folder by the name the folder has on
           the machine that runs it, and the path check below reads the
           command's relative paths from that name. [cwd] stays this host's
           name for the Gate input, which a stored approval is compared with.

           Naming the folder asks realpath; it performs no Eio effect, so it
           runs on a host system thread instead of holding this domain while
           the kernel answers (#46410). *)
        let lowered =
          let open Result.Syntax in
          let* command_cwd, ir =
            Systhread_host.run ~label:"execute-shell-lowering" (fun () ->
              let* command_cwd =
                Keeper_sandbox_shell_ir_target.command_folder
                  ~base_path:config.base_path
                  ~keeper_name:meta.name
                  ~target:dispatch_sandbox
                  cwd
                |> Result.map_error (fun refusal ->
                  ( Keeper_remote_path.jail_refusal_to_string refusal
                  , Keeper_tool_execute_path.cwd_outside_sandbox_code ))
              in
              let* ir =
                Keeper_tool_execute_typed_input.to_shell_ir
                  ~sandbox:dispatch_sandbox
                  (input_with_cwd command_cwd input)
                |> Result.map_error (fun e ->
                  typed_validation_error_text e, "typed_validation_failed")
              in
              Ok (command_cwd, ir))
          in
          let* rewritten =
            shell_ir_rewrite ir
            |> Result.map_error (fun message -> message, "shell_tool_command_rejected")
          in
          Ok (command_cwd, rewritten)
        in
        match lowered with
        | Error (text, code) ->
          let fields =
            [ "typed", `Bool true; "cmd", `String unparsed_cmd_for_log; "code", `String code ]
            @ dispatched_model_location_fields ()
          in
          Keeper_tool_execution.failure
            ~class_:Tool_result.Policy_rejection
            ~effect_disposition:Tool_result.Proven_pre_effect
            (error_json ~fields text)
        | Ok (command_cwd, ir) ->
        (* Every word goes through every secret pattern, and a script can be
           long. *)
        let sanitized_command =
          Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
            Exec_policy.sanitize_command_for_log_of_ir ~fallback_cmd:cmd ir)
        in
        let cmd_for_log = Exec_policy.truncate_for_log sanitized_command in
        let message_for_log s =
          String.map
            (function
              | '\n' | '\r' | '\t' -> ' '
              | c -> c)
            s
          |> Exec_policy.truncate_for_log
        in
        let typed_context_fields () =
          [ "typed", `Bool true; "cmd", `String cmd_for_log ]
          @ sandbox_extra_fields
          @ dispatched_model_location_fields ()
        in
        let typed_error_json ~class_ ?(extra_fields = []) msg =
          Keeper_tool_execution.failure
            ~class_
            ~effect_disposition:Tool_result.Proven_pre_effect
            (error_json
               ~fields:(typed_context_fields () @ extra_fields)
               msg)
        in
        let sandbox_profile_label =
          Keeper_types_profile_sandbox.sandbox_profile_to_string
            dispatch_bundle.sandbox_profile
        in
        (* The declaration the SSH target was built from, when the route that
           was actually resolved is SSH. *)
        let gate_ssh_endpoint =
          match dispatch_sandbox with
          | Masc_exec.Sandbox_target.Ssh _ -> endpoint
          | Masc_exec.Sandbox_target.Host
          | Masc_exec.Sandbox_target.Docker _
          | Masc_exec.Sandbox_target.Micro_vm _
          | Masc_exec.Sandbox_target.Delegated _ -> None
        in
        let gate_input =
          execute_gate_input
            ~input:typed_args
            ~stdin:(Option.map (fun stdin -> stdin.reference) stdin)
            ~cwd
            ~sandbox_profile:sandbox_profile_label
            ~sandbox_target:(sandbox_target_label dispatch_sandbox)
            ~ssh_endpoint:gate_ssh_endpoint
            ~network_mode:dispatch_bundle.network_mode
        in
        if Option.fold ~none:false
             ~some:(fun approved ->
               Keeper_approval_request_fingerprint.request_fingerprint approved
               <> Keeper_approval_request_fingerprint.request_fingerprint gate_input)
             replay_gate_input
        then typed_error_json ~class_:Tool_result.Policy_rejection "approval_input_drifted operation=tool_execute"
        else
        let gate_request : Keeper_gate.request =
          { keeper_name = meta.name
          ; operation = gate_operation
          ; effect_kind = Keeper_tool_effect_vocabulary.runs_command
          ; input = gate_input
          ; call_summary = Keeper_tool_execute_input.typed_input_call_summary input
          ; base_path = config.base_path
          ; causal_context = Option.map (fun current -> current ()) gate_context
          ; task_id = Option.map Keeper_id.Task_id.to_string meta.current_task_id
          ; continuation_channel
          ; sandbox_profile = Some dispatch_bundle.sandbox_profile
          }
        in
        (* The box the gate may ask for, after every cheaper
           authority has declined. The same IR, the same cwd and budget, a
           target whose runner asks the shim for [Observe]; no output
           streaming, because until the gate has read the answer this run is
           not yet the call's result. The IR is rewritten with the box's
           target because execution reads the target from the IR, not from
           [~sandbox] — handing the effect-built IR to the box unchanged ran
           the real call and reported its exit as an observation. *)
        let host_keeper_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
        let container_keeper_root = Keeper_sandbox.container_root meta.name in
        let keeper_host_extra_roots = function
          | Masc_exec.Sandbox_target.Host
          | Masc_exec.Sandbox_target.Docker _ -> [ host_keeper_root ]
          | Masc_exec.Sandbox_target.Micro_vm _
          | Masc_exec.Sandbox_target.Ssh _
          | Masc_exec.Sandbox_target.Delegated _ -> []
        in
        let keeper_host_mount_aliases = function
          | Masc_exec.Sandbox_target.Docker _ ->
            [ { Exec_policy.Paths.container_root = container_keeper_root
              ; host_root = host_keeper_root
              }
            ]
          | Masc_exec.Sandbox_target.Host
          | Masc_exec.Sandbox_target.Micro_vm _
          | Masc_exec.Sandbox_target.Ssh _
          | Masc_exec.Sandbox_target.Delegated _ -> []
        in
        let observation =
          Keeper_tool_execute_observe.create
            ~execution_evidence:(fun () -> List.rev (Atomic.get shim_receipts))
            ~route:dispatch_bundle.observe_route
            ~dispatch:(fun sandbox ->
              (* Gate observations are not yet authorized for display. Show
                 only their lifetime, without their command or output. *)
              let stream_id = Atomic.fetch_and_add execute_stream_counter 1 in
              let task_id = Option.map Keeper_id.Task_id.to_string meta.current_task_id in
              let ended = ref false in
              let finish outcome =
                finish_execute_stream ~keeper_name:meta.name ~stream_id ~task_id ~ended
                  ~status:(`Assoc [ "phase", `String "gate_observation"; "outcome", `String outcome ])
              in
              Fun.protect
                ~finally:(fun () -> finish "unknown")
                (fun () ->
                  start_execute_stream ~keeper_name:meta.name ~stream_id ~task_id
                    ~command:"[gate observation]";
                  let prior_receipt_count = List.length (current_shim_receipts ()) in
                  let result = Keeper_tooling.Execute_shell_ir.dispatch
                    ~host_extra_roots:(keeper_host_extra_roots sandbox)
                    ~host_mount_aliases:(keeper_host_mount_aliases sandbox)
                    ~workdir:command_cwd
                    ~sandbox
                    ~timeout_sec
                    ?base_host_env
                    ?stdin_content
                    (Masc_exec.Shell_ir.with_sandbox sandbox ir)
                  in
                  let receipts = List.drop prior_receipt_count (current_shim_receipts ()) in
                  let outcome = match command_observation receipts with
                    | Command_result_observed -> "observation_ended"
                    | Command_request_not_sent -> "request_not_sent"
                    | Command_refused _ -> "refused"
                    | Command_effect_unknown -> "unknown"
                  in
                  finish outcome;
                  result))
        in
        let gate_decision =
          Keeper_gate.decide
            ~intent:input.intent
            ?cycle_grant:gate_grant
            ~shell_ir:ir
            ~observe:(Keeper_tool_execute_observe.observe observation)
            (* NDT-OK: this typed, caller-owned policy input is consumed only
               at the external-effect authorization boundary. *)
            ~keeper_always_allow:(Option.value ~default:false meta.always_allow)
            gate_request
        in
        (match
           gate_decision
         with
         | Keeper_gate.Deferred { approval_id; reason; audit_receipts } ->
           (* A keeper whose request the box refused is told
              what was refused, in the same bytes the judge reads, so it can
              choose an observation-only path instead of waiting. *)
           let observation_fields =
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
           in
           Keeper_gate_deferred_payload.create
             ~operation:gate_operation
             ~approval_id
             ~reason
             ~audit_receipts
             ~context:(`Assoc (typed_context_fields () @ observation_fields))
             ()
           |> Keeper_gate_deferred_payload.to_execution
         | Keeper_gate.Refused refusal ->
           typed_error_json
             ~class_:(Keeper_gate_refusal.failure_class refusal)
             ~extra_fields:(("code", `String "gate_refused") :: Keeper_gate_refusal.fields refusal)
             (Keeper_gate_refusal.message refusal)
         | Keeper_gate.Unavailable reason ->
           typed_error_json
             ~class_:Tool_result.Dependency_unavailable
             ~extra_fields:
               [ "code", `String "gate_unavailable"
               ; "gate_reason"
               , `String (Keeper_gate.unavailable_reason_to_string reason)
               ]
             "External effect was not executed because the Gate could not durably record its decision state. This Keeper remains active and may continue other work."
         | Keeper_gate.Allow authorization ->
          Log.Keeper.info
            ~keeper_name:meta.name
            "Execute result authorization operation=tool_execute source=%s"
            (Keeper_gate.authorization_source_to_string authorization.source);
          let authorized result =
            Keeper_tool_execution.with_gate_authorization authorization result
          in
          (* A boxed call already acquired a running guest and its identity.
             Preparing again can fail a token refresh or replace that guest
             after a partial write, discarding the real result as pre-effect.
             Read the bound snapshot for redaction; prepare only a call that
             still needs dispatch. *)
          (match
             secret_files_for_source
               ~source:authorization.source
               ~observed:dispatch_bundle.observed_github_secret_files
               ~prepare:dispatch_bundle.github_secret_files
           with
           | Error (Keeper_turn_sandbox_runtime.Sandbox_unavailable err) ->
             authorized
               (typed_error_json
                  ~class_:Tool_result.Runtime_failure
                  ~extra_fields:
                    [ "code", `String "sandbox_guest_unavailable"
                    ; "failure_stage", `String "sandbox_guest_prepare"
                    ]
                  ("Sandbox guest unavailable: " ^ err))
           | Error (Keeper_turn_sandbox_runtime.Identity_unavailable err) ->
             authorized
               (typed_error_json
                  ~class_:Tool_result.Runtime_failure
                  ~extra_fields:[ "code", `String "github_identity_snapshot_unavailable" ]
                  ("GitHub identity snapshot unavailable: " ^ err))
           | Ok github_secret_files ->
          let output_redaction =
            execute_secret_redaction
              ~additional_secret_files:github_secret_files
              ~base_path:config.base_path
              ~keeper_name:meta.name
          in
          (* NDT-OK: wall clock is used only for elapsed telemetry, never for
             dispatch branching or policy decisions. *)
          let t0 = Tool_timing.start () in
          let task_id =
            Option.map Keeper_id.Task_id.to_string meta.current_task_id
          in
          let stream_id = Atomic.fetch_and_add execute_stream_counter 1 in
          let command =
            sanitized_command
            |> redact_execute_text output_redaction
            |> Exec_policy.truncate_for_log
          in
          let stdout_stream_redaction =
            Keeper_secret_redaction.create_stream_state output_redaction
          in
          let stderr_stream_redaction =
            Keeper_secret_redaction.create_stream_state output_redaction
          in
          (* Execute output always streams. The MASC_STREAM_EXECUTE_OUTPUT
             kill switch was read here on every tool execution — an env
             effect inside the dispatch path — while nothing in the
             repository, shell config, or deployment scripts ever set it,
             and its parse accepted every value except the exact string
             "false". *)
          let stream_ended = ref false in
          let finish_stream status =
            finish_execute_stream ~keeper_name:meta.name ~stream_id ~task_id
              ~ended:stream_ended ~status
          in
          Fun.protect
            ~finally:(fun () ->
              (* A cancelled or exceptional observer has no trustworthy exit
                 status. This closes observation, not the remote effect. *)
              finish_stream (`Assoc [ "outcome", `String "unknown" ]))
            (fun () ->
          start_execute_stream ~keeper_name:meta.name ~stream_id ~task_id ~command;
          let record_stream_chunk stream data =
            if not (String.equal data "")
            then (
              try
                Keeper_keepalive_signal.record_execute_stream_chunk
                  ~keeper_name:meta.name
                  ~stream_id
                  ~stream
                  data
              with
              | Eio.Cancel.Cancelled _ as e -> raise e
              | exn ->
                Log.Dashboard.warn
                  "execute stream chunk callback failed keeper=%s: %s"
                  meta.name
                  (Printexc.to_string exn))
          in
          (* The line-buffered redactor is boundary-safe when a credential is
             split across process chunks and scans every byte once. *)
          let on_output_chunk chunk =
            let stream, state, data =
              match chunk with
              | `Stdout s -> `Stdout, stdout_stream_redaction, s
              | `Stderr s -> `Stderr, stderr_stream_redaction, s
            in
            let data = Keeper_secret_redaction.redact_stream_chunk state data in
            record_stream_chunk stream data
          in
          (* A script that arrived
             inside [argv:["sh";"-c";...]] is invisible to everything else on
             this path, so it is counted here and nowhere else.  Recognition
             and classification only -- the dispatch below is unchanged, and
             what runs is exactly what ran before this line existed. *)
          (* [lowered] is what the step-1 line was missing. The finding says
             what was hidden inside the argv; it does not say whether step 4
             then put the call under the boundary, because the tap reads the
             input and the lowering happens after it. Measured on 27 live
             records: 9 [representable], and no way to tell how many of them
             the gate actually took.

             It is a property of the call rather than of the stage, so every
             stage has to answer: lowering rewrites one costume, and a
             multi-stage call whose second stage is still [bash -c] has not
             left its shell behind because its first stage did.  Reading only
             the [Simple] arm and calling the other two lowered said the
             opposite.

             Since #32662 no multi-stage call reaches here: [Argv] and
             [Command] both lower to one [Simple]. The stage traversal is
             {!Keeper_tooling.Shell_costume.ir_keeps_a_shell}'s answer for
             the whole [Shell_ir.t] type, and only its own tests still take
             it. Kept because the predicate is about the type, not about
             which caller happens to be the last one standing. *)
          let lowered = not (Keeper_tooling.Shell_costume.ir_keeps_a_shell ir) in
          (* Classifying the script parses it and realpaths its redirect
             targets, with no Eio effect: a host system thread, as for the
             lowering above. *)
          let costume_findings =
            Systhread_host.run ~label:"execute-shell-costume" (fun () ->
              Keeper_tool_execute_typed_input.hidden_script_findings
                ~sandbox:dispatch_sandbox
                input)
          in
          List.iter
            (fun (shell, finding) ->
               Log.Keeper.info
                 "shell_costume keeper=%s shell=%s finding=%s lowered=%b cmd=%s"
                 meta.name
                 shell
                 (Keeper_tooling.Shell_costume.finding_tag finding)
                 lowered
                 cmd_for_log)
            costume_findings;
          (* Tell without refusing.  Two thirds of live escapes are [;], which
             the IR omits on purpose, and none of them is refused: an
             argv-shaped costume arrives as one opaque program, so the gate has
             nothing to object to and the call runs.  Refusing them would break
             work that runs today; saying nothing gives the writer no reason to
             stop.  So the answer also says what the call should have been.

             It goes in the payload, not in [metadata].  A completed result's
             model-visible text is the serialized [data]
             ([Tool_result.message]); [_meta] is a separate field, and every
             read of it in agent_core discards it -- [agent_tools.ml] answers
             [Ok { content; _ }] at the point a tool result becomes
             conversation.  Metadata reaches dispatch observers and an MCP wire
             client; it does not reach the keeper this sentence is written for.
             A field beside the others leaves [ok], the status and the streams
             alone, so a call that worked still reads as a call that worked. *)
          let costume_advice =
            List.filter_map
              (fun (shell, finding) ->
                 match finding with
                 | Keeper_tooling.Shell_costume.Outside_the_subset reason ->
                   Some
                     (`Assoc
                         [ "shell", `String shell
                         ; ( "finding"
                           , `String
                               (Keeper_tooling.Shell_costume.finding_tag finding) )
                         ; ( "should_have_been"
                           , `String
                               (Keeper_tooling.Subset_rewrite.to_string
                                  (Keeper_tooling.Subset_rewrite.of_reason reason))
                           )
                         ])
                 | Keeper_tooling.Shell_costume.Representable
                 | Keeper_tooling.Shell_costume.Refused_by_policy _
                 | Keeper_tooling.Shell_costume.Unparsable _ -> None)
              costume_findings
          in
          let escaped_shell_fields =
            match costume_advice with
            | [] -> []
            | advice -> [ "escaped_shell", `List advice ]
          in
          let dispatch_unboxed () =
            Keeper_tooling.Execute_shell_ir.dispatch
              ~host_extra_roots:(keeper_host_extra_roots dispatch_sandbox)
              ~host_mount_aliases:(keeper_host_mount_aliases dispatch_sandbox)
              ~workdir:command_cwd
              ~sandbox:dispatch_sandbox
              ~timeout_sec
              ?base_host_env
              ?stdin_content
              ~on_output_chunk
              ir
          in
          let start run =
            match dispatch_sandbox with
            | Masc_exec.Sandbox_target.Host ->
              Keeper_external_resource_lease.with_lease
                (Keeper_external_resource_lease.Host_cwd cwd)
                run
            | Docker _ | Micro_vm _ | Ssh _ | Delegated _ ->
              Runtime_tool_withdrawal.start run
          in
          let prior_receipt_count = List.length (current_shim_receipts ()) in
          let dispatch_result =
            match !For_testing.dispatch_override with
            | Some override -> start override
            | None ->
              Keeper_tool_execute_observe.dispatch_authorized
                ~source:authorization.source
                ~on_output_chunk
                ~dispatch:(fun () -> start dispatch_unboxed)
          in
          match dispatch_result with
          | None ->
            finish_stream (`Assoc [ "rejected", `String "withdrawn" ]);
            authorized
              (typed_error_json
                 ~class_:Tool_result.Dependency_unavailable
                 "The command did not run. This call was withdrawn before it started. If the \
                  same call was not made since, it can be made again.")
          | Some (Error (Keeper_tooling.Execute_shell_ir.Gate_reject diagnostic)) ->
            (* Gate denial audit line. *)
            Log.Keeper.warn
              "shell_ir gate_reject keeper=%s cmd=%s diagnostic=%s"
              meta.name
              cmd_for_log
              (message_for_log diagnostic);
            finish_stream (`Assoc [ "rejected", `String "gate_reject" ]);
            (* The gate, parser and complexity checks judge only the Shell IR
               masc builds. An argv command is a Simple node with literal
               arguments; a script is an opaque [-c] argument of its shell.
               Pipes and redirects are allowed here, so this IR cannot
               produce these refusals. One firing is masc's own fault:
               Runtime_failure. Path_reject instead judges the cwd and argv
               path operands supplied by the caller, not script contents. *)
            authorized (typed_error_json ~class_:Tool_result.Runtime_failure diagnostic)
          | Some (Error (Keeper_tooling.Execute_shell_ir.Cannot_parse reason)) ->
            let reason_tag = Keeper_tooling.Execute_shell_ir.parse_reason_tag reason in
            (* Parity with gate_reject/path_reject, which have always carried
               their diagnostic.  These two could not until the typed gate
               could produce them. *)
            Log.Keeper.warn
              "shell_ir cannot_parse keeper=%s cmd=%s reason=%s"
              meta.name
              cmd_for_log
              reason_tag;
            finish_stream
              (`Assoc [ "rejected", `String "cannot_parse"; "reason", `String reason_tag ]);
            authorized
              (typed_error_json
                 ~class_:Tool_result.Runtime_failure
                 (Printf.sprintf "Cannot parse command: %s" reason_tag))
          | Some (Error (Keeper_tooling.Execute_shell_ir.Too_complex reason)) ->
            let reason_tag = Keeper_tooling.Execute_shell_ir.too_complex_reason_tag reason in
            (* Parity with gate_reject/path_reject, which have always carried
               their diagnostic.  These two could not until the typed gate
               could produce them. *)
            Log.Keeper.warn
              "shell_ir too_complex keeper=%s cmd=%s reason=%s"
              meta.name
              cmd_for_log
              reason_tag;
            finish_stream
              (`Assoc [ "rejected", `String "too_complex"; "reason", `String reason_tag ]);
            authorized
              (typed_error_json
                 ~class_:Tool_result.Runtime_failure
                 (Printf.sprintf
                    "Command too complex: %s. %s."
                    reason_tag
                    (Keeper_tooling.Subset_rewrite.to_string
                       (Keeper_tooling.Subset_rewrite.of_reason reason))))
          | Some (Error (Keeper_tooling.Execute_shell_ir.Path_reject e)) ->
            (* path-policy denial audit line. *)
            Log.Keeper.warn
              "shell_ir path_reject keeper=%s cmd=%s reason=%s"
              meta.name
              cmd_for_log
              (message_for_log e);
            finish_stream (`Assoc [ "rejected", `String "path_reject" ]);
            authorized
              (typed_error_json
                 ~class_:Tool_result.Policy_rejection
                 ~extra_fields:[ "blocked_cmd", `String cmd_for_log ]
                 e)
          | Some (Ok result) ->
            let elapsed_ms =
              Keeper_timing.integer_ms (Tool_timing.elapsed_ms t0)
            in
            let stdout, stderr, output =
              redact_execute_output output_redaction
                ~stdout:result.stdout
                ~stderr:result.stderr
            in
            (* One reading of the status, so the values it decides cannot
               disagree, and a test can ask what a status means without
               starting a child ([Keeper_tool_execute_exit_report]). *)
            let exit_report =
              Keeper_tool_execute_exit_report.of_status
                ~status:result.status
                ~timeout_budget
            in
            (* A failed transport is converted to a synthetic Unix status by
               the shell dispatcher. It is not the remote child's exit. Only
               this authorized dispatch's receipts apply: an earlier Observe
               attempt is not the result of the later effect, unless the gate
               explicitly reused that Observe result. *)
            let receipts = current_shim_receipts () in
            let dispatch_receipts = match authorization.source with
              | Keeper_gate.Observed_in_box _ -> receipts
              | One_shot_resolution _ | Exact_always_rule _ | Keeper_always_allow
              | Workspace_always_allow | Readonly_sandbox | Local_output
              | Judged_by_cable _ ->
                List.drop prior_receipt_count receipts
            in
            let observation = command_observation dispatch_receipts in
            let effect_disposition = match observation with
              | Command_result_observed -> Tool_result.Proven_post_effect
              | Command_request_not_sent | Command_refused _ -> Tool_result.Proven_pre_effect
              | Command_effect_unknown -> Tool_result.Effect_outcome_unknown
            in
            let dispatch_failure = match observation with
              | Command_result_observed -> None
              | Command_request_not_sent -> Some
                  "The execution request was not sent to the endpoint. No command effect was started by this request."
              | Command_refused reason -> Some
                  ("The endpoint refused to start the command, so nothing ran: "
                   ^ redact_execute_text output_redaction reason)
              | Command_effect_unknown -> Some
                  "The endpoint did not provide a trustworthy command result. The remote effect may have happened; inspect its state before deciding whether to run it again."
            in
            let status_json =
              match observation with
              | Command_result_observed -> exit_report.Keeper_tool_execute_exit_report.status
              | Command_request_not_sent -> `Assoc [ "outcome", `String "request_not_sent" ]
              | Command_refused _ -> `Assoc [ "outcome", `String "refused" ]
              | Command_effect_unknown -> `Assoc [ "outcome", `String "unknown" ]
            in
            Log.Keeper.info
              "shell_ir dispatch keeper=%s sandbox=%s status=%s elapsed_ms=%d"
              meta.name sandbox_profile_label (Yojson.Safe.to_string status_json) elapsed_ms;
            (* The line-buffered redactor holds a partial trailing line, so the
               stream is flushed here before the end marker. *)
            record_stream_chunk
              `Stdout
              (Keeper_secret_redaction.redact_stream_finish stdout_stream_redaction);
            record_stream_chunk
              `Stderr
              (Keeper_secret_redaction.redact_stream_finish stderr_stream_redaction);
            finish_stream status_json;
            (try
               Keeper_keepalive_signal.record_execute_output
                 ~keeper_name:meta.name
                 ~task_id
                 ~stdout
                 ~stderr
                 ~status:status_json
                 ~streamed:true
             with
             | Eio.Cancel.Cancelled _ as e -> raise e
             | exn ->
               Log.Dashboard.warn
                 "execute output callback failed keeper=%s: %s"
                 meta.name
                 (Printexc.to_string exn));
            let succeeded = Option.is_none dispatch_failure && exit_report.Keeper_tool_execute_exit_report.ok in
            let timeout_fields = match observation with
              | Command_result_observed -> exit_report.Keeper_tool_execute_exit_report.timeout_fields
              | Command_request_not_sent | Command_refused _ | Command_effect_unknown -> [] in
            (* The result this call answers with, for the output fields a
               publication chose. *)
            let answer_with (publication : Keeper_execute_output_files.publication)
                  completeness_evidence =
              let output_fields = publication.Keeper_execute_output_files.fields in
              let handler_stored =
                match publication.placed with
                | Keeper_execute_output_files.Stored_as_artifacts -> true
                | Keeper_execute_output_files.Returned_inline -> false
              in
              (* [execution_location] stays with the model: it is the
                 observation channel for where a call ran.
                 So do the
                 conditions it ran under, read beside the exit they may
                 explain (#32799). *)
              let payload =
                `Assoc
                  ([ "ok", `Bool succeeded
                   ; "status", status_json
                   ]
                   @ model_shim_evidence_fields receipts
                   @ dispatched_location_fields ()
                   @ execution_conditions
                   @ escaped_shell_fields
                   @ timeout_fields
                   @ output_fields
                   @ [ "typed", `Bool true
                     ; execution_time_field, `Int elapsed_ms
                     ])
              in
              (* The same call's audit fields: tool-result metadata reaches
                 the tool-call ledger as [execution_evidence] and is not part
                 of a direct call's provider request (#39035). The execution
                 conditions are in the payload as well; they stay here
                 because a payload stored as a blob reaches the ledger's
                 route evidence as a marker, not as these fields (#32799). *)
              let execution_evidence =
                Keeper_tool_call_log.execution_evidence_metadata
                  ([ "shim_execution_evidence", shim_execution_evidence_json receipts
                   ; "compared_output_bytes", `Int publication.compared_output_bytes
                   ; "handler_stored", `Bool handler_stored
                   ]
                   @ completeness_evidence
                   @ sandbox_extra_fields)
              in
              match dispatch_failure with
              | Some message ->
                Tool_result.make_err
                  ~tool_name:"tool_execute"
                  ~class_:Tool_result.Dependency_unavailable
                  ~effect_disposition
                  ~start_time:t0 ~data:payload ~metadata:execution_evidence
                  message
              | None ->
                Tool_result.make_ok
                  ~tool_name:"tool_execute"
                  ~start_time:t0
                  ~data:payload
                  ~metadata:execution_evidence
                  ()
            in
            let publish_output placement =
              match result.output_files with
              | Some files ->
                Keeper_execute_output_files.publish
                  ~placement
                  ~base_path:config.base_path ~redaction:output_redaction files
                |> Result.map (fun publication -> publication, [])
              | None ->
                composable_output_fields
                  ~placement
                  ~base_path:config.base_path ~stdout ~stderr ~output
                |> Result.map (fun (placed, fields) ->
                  ( { Keeper_execute_output_files.fields
                    ; placed
                    ; compared_output_bytes = String.length output
                    ; release_sources = (fun () -> ())
                    }
                    (* Published files mark themselves "complete" in the
                       fields the model reads. A lane that failed and a
                       command another tool answered leave none, and captured
                       text carries no proof that both streams reached EOF,
                       so its marker is recorded as evidence only (#39035). *)
                  , [ "output_completeness", `String "capture_only" ] ))
                |> Result.map_error (fun message ->
                  Keeper_execute_output_files.Persistence_failed message)
            in
            (* Output within the lane's ceiling can still make a result that is
               not: JSON escaping and the status fields are added around it. That
               result would be stored whole and reach the model as a preview of
               escaped JSON. The projection is asked about the result itself, and
               the output is stored when the answer is no, so the model reads the
               exit status beside the output's reference (#55433).

               The result with the output inline is already a complete answer.
               When the output cannot be stored that answer is kept, and the
               projection then stores it whole or reports the store's failure,
               as it did before this question was asked. *)
            let output_fields =
              let answered (publication, completeness_evidence) =
                publication, answer_with publication completeness_evidence
              in
              match
                publish_output
                  (Keeper_execute_output_files.Inline_when_at_most inline_ceiling_bytes)
                |> Result.map answered
              with
              | Ok
                  ( { Keeper_execute_output_files.placed =
                        Keeper_execute_output_files.Returned_inline
                    ; _
                    }
                  , answer ) as inline
                when not (Tool_bridge.fits_inline ~model_projection:result_projection answer) ->
                (match publish_output Keeper_execute_output_files.Stored |> Result.map answered with
                 | Ok _ as stored -> stored
                 | Error detail ->
                   Log.Keeper.warn
                     ~keeper_name:meta.name
                     "execute output could not be stored beside its result, which carries it \
                      inline: %s"
                     (Keeper_execute_output_files.error_to_string detail);
                   inline)
              | ( Ok
                    ( { Keeper_execute_output_files.placed =
                          ( Keeper_execute_output_files.Returned_inline
                          | Keeper_execute_output_files.Stored_as_artifacts )
                      ; _
                      }
                    , _ )
                | Error _ ) as chosen -> chosen
            in
            (match output_fields with
             | Error detail ->
               Log.Keeper.warn
                 ~keeper_name:meta.name
                 "execute output artifact persistence failed: %s"
                 (Keeper_execute_output_files.error_to_string detail);
               let message = match observation with
                 | Command_result_observed ->
                   "Execute ran, but its complete output could not be preserved. The exit status and captured preview are retained; do not repeat the command to recover its output."
                 | Command_request_not_sent ->
                   "The request was not sent, and its captured output could not be preserved. No command effect was started by this request."
                 | Command_refused _ ->
                   "The endpoint refused to start the command, and its captured output could not be preserved. Nothing ran."
                 | Command_effect_unknown ->
                   "The remote effect is unconfirmed and its captured output could not be preserved. Inspect its state before deciding whether to run the command again."
               in
               authorized
                 (Keeper_tool_execution.failure
                    ~class_:Tool_result.Runtime_failure
                    ~effect_disposition
                    (error_json
                       ~fields:
                         ([ "typed", `Bool true
                          ; "code", `String (Keeper_execute_output_files.error_code detail)
                          ; "status", status_json
                          ; "output", `String (String_util.sanitize_utf8 output)
                          ; execution_time_field, `Int elapsed_ms
                          ]
                          @ dispatched_model_location_fields ()
                          @ execution_conditions)
                       message))
             | Ok (publication, answer) ->
               (* A process that ran and exited nonzero (or died to a
                  signal) is an observed tool result the model reads and
                  reacts to — the payload carries ok:false, the exit
                  status, and stderr exactly once: inside [output], or as
                  [stderr_artifact] once the output is externalized. A
                  nonzero child exit leaves the turn able to react to the
                  result (masc#28983). Only infra failures — sandbox dispatch,
                  secret projection, output/manifest persistence — keep
                  the failure disposition. *)
               (* An output too large to return inline leaves the payload
                  with its exit status, where it ran and the three artifact
                  references with their previews. That payload is small, so
                  it goes to the model beside the manifest's reference
                  instead of as the reference alone: the model reads whether
                  the command succeeded without a second call. The
                  projection falls back to the reference when the payload
                  does not fit the lane.

                  A dispatch with no trustworthy result keeps the reference
                  alone. Its recorded output is replayed to the Keeper as the
                  detail of a failed call ([Keeper_own_recent_actions]), a
                  place written for a refusal's short text and not for a
                  result payload. *)
               let projection =
                 match observation with
                 | Command_result_observed ->
                   Tool_output.Inline_with_structured_diagnostic
                 | Command_request_not_sent | Command_refused _ | Command_effect_unknown ->
                   Tool_output.Reference_only
               in
               authorized
                 (match
                    Tool_bridge.attach_artifact_manifest
                      ~projection
                      ~base_path:config.base_path
                      answer
                  with
                  | Ok result ->
                    publication.release_sources ();
                    Keeper_tool_execution.of_tool_result result
                  | Error _ ->
                    let message = match observation with
                      | Command_result_observed ->
                        "Execute completed, but its result manifest could not be persisted."
                      | Command_request_not_sent ->
                        "The request was not sent and its result manifest could not be persisted. No command effect was started by this request."
                      | Command_refused _ ->
                        "The endpoint refused to start the command, and its result manifest could not be persisted. Nothing ran."
                      | Command_effect_unknown ->
                        "The remote effect is unconfirmed and its result manifest could not be persisted. Inspect its state before deciding whether to run the command again."
                    in
                    Keeper_tool_execution.failure
                      ~class_:Tool_result.Runtime_failure
                      ~effect_disposition
                      (error_json
                         ~fields:
                           ([ "typed", `Bool true
                            ; "code", `String "execute_result_manifest_failed"
                            ; "status", status_json
                            ; "output", `String (String_util.sanitize_utf8 output)
                            ; execution_time_field, `Int elapsed_ms
                            ]
                            @ dispatched_model_location_fields ()
                            @ execution_conditions)
                         message)))
        )))))
        in
        (match defer with
         | None -> continue ~turn_sandbox_factory
         | Some defer -> defer continue)
        )

let handle_tool_execute_with_outcome
      ~(turn_sandbox_factory : Keeper_sandbox_factory.t option)
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?replay_gate_input
      ?defer
      ~shell_ir_rewrite
      ~result_projection
      ~(args : Yojson.Safe.t)
      ()
  =
  (* No key pre-check: [Keeper_tool_execute_typed_input.of_json] is the one
     admission door, and its errors name the field that was wrong. A second
     key list here is a copy that diverges from the schema, and every
     schema-conformant call it did not know would bounce before the parser
     could read it (#29813). *)
  handle_tool_execute_typed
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
     ()).raw_output
;;
