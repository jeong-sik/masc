module Law = Outside_text_laws
module Writer = Outside_text_writer
module Word = Outside_text_vocabulary
module Target = Keeper_outside_text_target
module Person = Authz_types.User_id
module Gate = Keeper_gate
module Registry = Keeper_tool_approval_registry

type t =
  { config : Workspace.config
  ; config_root : string
  ; meta : Keeper_meta_contract.keeper_meta
  ; continuation : Keeper_continuation_channel.t option
  ; principal : Writer.principal
  ; session_dir : string
  }

type review =
  { turn : t
  ; tool_name : string
  ; input : Yojson.Safe.t
  ; resolve : unit -> (Target.t, string) result
  ; target : Target.t
  ; writers : Writer.identity list
  ; facts : Writer.facts
  }

let create ~config ~config_root ~meta ~continuation ~principal =
  { config; config_root; meta; continuation; principal
  ; session_dir = Keeper_tool_entry.session_dir ~config ~meta
  }
;;

let facts turn =
  let place =
    match turn.continuation with
    | Some (Slack { team_id; channel_id; direct_messages_team_id = None; _ }) ->
      Slack_sender_access.Channel { team_id; channel_id }
    | Some (Slack { direct_messages_team_id = Some _; _ } | Dashboard _ | Telegram _
           | Imessage _ | Gate _ | Discord _ | Keeper _ | Unrouted _) | None ->
      Slack_sender_access.Direct_message
  in
  Writer.read_facts (Runtime_account_access.keeper_access_environment ())
    ~keeper:turn.meta.name ~place
;;

let record turn = Keeper_session_record.record ~session_dir:turn.session_dir

let classify turn ~identity_tool_index ~tool_name ~input () =
  let module D = Keeper_tool_descriptor_resolution in
  match D.validated_descriptor_and_input_for_tool_call ~tool_name ~input with
  | None ->
    Ok (Target.fixed (Keeper_tool_approval_policy.undescribed_effect ~identity_tool_index ~tool_name))
  | Some (Error _) ->
    (* The handler refuses the same invalid input before it can act. *)
    Ok (Target.fixed Law.Within)
  | Some (Ok (descriptor, args)) ->
    let sandbox = Keeper_sandbox_runner.effective_sandbox_profile ~meta:turn.meta in
    match Keeper_tool_effect.of_call ~sandbox descriptor args with
    | Known { effect_kind = Before_call kind; _ } -> Ok (Target.fixed kind)
    | Known { effect_kind = At_handler; _ } ->
      Target.resolve ~config:turn.config ~meta:turn.meta
        ~continuation:turn.continuation ~descriptor ~args
    | Unresolved -> Ok (Target.fixed Law.Writes_outside)
;;

type decision = Run | Reject of string | Ask of review

let check turn ~identity_tool_index ~tool_name ~input =
  let keeper = turn.meta.name in
  let rules =
    Patchbay_toml.outside_text_rules_for ~config_root:turn.config_root ~keeper_name:keeper
  in
  let applicable =
    match rules with
    | Law.Rules_read rows -> Some rows
    | Law.Rules_unread -> None
  in
  match applicable with
  | Some [] -> Run
  | Some (_ :: _) | None ->
    let resolve = classify turn ~identity_tool_index ~tool_name ~input in
    match resolve () with
    | Error reason -> Reject reason
    | Ok target when not (Law.outward target.kind) -> Run
    | Ok target ->
      let kind = target.kind in
      match applicable with
      | Some rows when not (List.exists (Law.rule_asks kind) rows) -> Run
      | Some _ | None ->
        let writers = record turn in
        let facts = facts turn in
        let fact team user = Writer.account_fact facts ~team ~user in
        match Law.decide Person.equal String.equal keeper rules writers fact turn.principal kind with
        | Law.Run -> Run
        | Law.Ask ->
          (match writers with
           | Law.Unrecorded ->
             Log.Keeper.warn ~keeper_name:keeper
               "Outside action held. Restore this trace's matching writer record from backup \
                or start an empty session under a new Keeper name. Existing history was preserved.";
             Reject "The session record is unavailable. The tool did not run."
           | Recorded writers -> Ask { turn; tool_name; input; resolve; target; writers; facts })
;;

let because review =
  let describe identity =
    match Writer.writer review.facts review.turn.principal identity with
    | Writer.Principal -> None
    | Standing standing ->
      Some (Word.standing standing ^ " " ^ Yojson.Safe.to_string (Writer.identity_to_json identity))
  in
  let sources = String.concat ", " (List.filter_map describe review.writers) in
  Printf.sprintf "Patchbay requires human approval for %s. Sources: %s"
    (Word.effect_name review.target.kind) sources
;;

let scope review =
  let turn = review.turn in
  let route =
    match turn.continuation with
    | None -> Keeper_continuation_channel.keeper ~keeper_name:turn.meta.name |> Result.to_option
    | Some _ as route -> route
  in
  let principal =
    match turn.principal with
    | Law.Nobody -> `Null
    | Operator -> Writer.identity_to_json Law.Operator_console
    | Person person -> Writer.identity_to_json (Law.Masc_person person)
  in
  let writers = `List (List.map Writer.identity_to_json review.writers) in
  (* The queue can show its input and a preview. Bind the exact private
     route, writers and trace without copying their serialized values into
     either view. The continuation itself lives in the queue's route field. *)
  let private_scope = `Assoc
    ([ "trace", `String (Keeper_id.Trace_id.to_string turn.meta.runtime.trace_id)
    ; "principal", principal
    ; "writers", writers
    ; "effect", `String (Word.effect_name review.target.kind)
    ; "route", Option.fold ~none:`Null ~some:Keeper_continuation_channel.to_yojson route
    ] @ (match Target.private_destination review.target with None -> [] | Some at -> ["destination", at]))
  in
  `String (Keeper_approval_request_fingerprint.request_fingerprint private_scope)
;;

let check_reviewer review reviewer =
  let turn = review.turn in
  let grant = { Law.granted_record = review.writers; granted_principal = turn.principal } in
  let current = record turn in
  if not (Law.grant_applies Person.equal String.equal grant current turn.principal
          && Target.still_applies review.target (Result.to_option (review.resolve ())))
  then Registry.Obsolete
  else if Writer.may_review (facts turn) ~keeper:turn.meta.name ~principal:turn.principal
            ~record:current reviewer
  then Registry.Authorized
  else Registry.Unauthorized
;;

let accepts review reviewer = check_reviewer review reviewer = Registry.Authorized

let gate review ?cycle_grant ~causal_context ~on_deferred () =
  let turn = review.turn in
  let base_path = turn.config.base_path and keeper_name = turn.meta.name in
  let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
  let redact = Keeper_secret_redaction.redact_text redaction in
  let fingerprint = Keeper_approval_request_fingerprint.request_fingerprint in
  let arguments = Keeper_approval_request_fingerprint.canonical_request_json review.input in
  let input =
    `Assoc
      [ "tool", `String review.tool_name
      ; "arguments", `String (redact (Yojson.Safe.to_string arguments))
      ; "fingerprint", `String (fingerprint review.input)
      ; "scope", scope review
      ]
  in
  let request : Gate.request =
    { keeper_name; base_path; operation = Gate.outside_text_gate_operation; input
    ; call_summary = Some (redact (review.tool_name ^ " · " ^ because review))
    ; causal_context
    ; task_id = Option.map Keeper_id.Task_id.to_string turn.meta.current_task_id
    ; continuation_channel = turn.continuation
    ; sandbox_profile = None
    }
  in
  let authorize ~reviewer ~approved_input =
    String.equal (fingerprint input) (fingerprint approved_input)
    && match Person.of_string reviewer with
       | Error _ -> false
       | Ok person -> accepts review (Law.Masc_person person)
  in
  let decide ?cycle_grant () = Gate.decide_human ?cycle_grant ~authorize request in
  let answer =
    match cycle_grant with
    | None -> decide ()
    | Some cycle_grant ->
      match decide ~cycle_grant () with
      | Error (Gate.Approval_not_applicable | Authority_changed) -> decide ()
      | Error Wrong_operation | Ok _ as result -> result
  in
  match answer with
  | Ok (Gate.Allow _) -> Agent_core.Hooks.Continue
  | Ok (Gate.Deferred { approval_id; _ }) ->
    on_deferred ~approval_id:(Some approval_id);
    Agent_core.Hooks.Block "Waiting for human approval. The tool did not run."
  | Ok (Gate.Unavailable _) | Error (Wrong_operation | Approval_not_applicable | Authority_changed) ->
    Agent_core.Hooks.Block "Human approval could not be verified. The tool did not run."
;;

let before_call turn ~identity_tool_index ~on_review (event : Agent_core.Hooks.hook_event) =
  match event with
  | PreToolUse { tool_name; input; _ } ->
    (match check turn ~identity_tool_index ~tool_name ~input with
     | Run -> Agent_core.Hooks.Continue
     | Reject reason -> Agent_core.Hooks.Block reason
     | Ask review -> on_review review)
  | BeforeTurn _ | BeforeTurnParams _ | AfterTurn _ | AfterRestoredTurn _
  | PostToolUse _ | PostToolUseFailure _ | OnToolError _ | OnError _ | OnStop _ ->
    Agent_core.Hooks.Continue
;;
