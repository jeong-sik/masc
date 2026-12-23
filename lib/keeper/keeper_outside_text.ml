module Law = Outside_text_laws
module Writer = Outside_text_writer
module Word = Outside_text_vocabulary
module Target = Keeper_outside_text_target
module Person = Authz_types.User_id
module Grant = Authz_types.Slack_guest_grant_id
module Gate = Keeper_gate
module Registry = Keeper_tool_approval_registry

(* Session writers describe all text read. Only the sender of this turn's
   Slack request must still hold the admission that opened it. *)
type sender =
  | Other_channel
  | Observation
  | Unverified of Registry.verification
  | Refused
  | Manager of Person.t
  | Guest of Grant.t * Person.t option

type t =
  { config : Workspace.config
  ; config_root : string
  ; meta : Keeper_meta_contract.keeper_meta
  ; continuation : Keeper_continuation_channel.t option
  ; principal : Writer.principal
  ; sender : sender
  ; chat_writer : Keeper_chat_writer.t Lazy.t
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
  ; policy : Law.verdict
  }

let read_facts ~keeper =
  Writer.read_facts (Runtime_account_access.keeper_access_environment ()) ~keeper
;;

let facts turn = read_facts ~keeper:turn.meta.name

let read_sender ~keeper ~continuation facts =
  match (continuation : Keeper_continuation_channel.t option) with
  | Some (Slack { sender_team_id; direct_messages_team_id; user_id; _ } as route) ->
    let facts = Lazy.force facts in
    (match Writer.slack_admission facts ~keeper route with
     | Zone_uncertain _ -> Unverified Registry.Authority_snapshot
     | Wrong_installation ->
       (match Slack_apps.bot_token_for ~keeper_name:keeper with
        | Error (Slack_app.App_unreachable Slack_app.App_verifying) ->
          Unverified Registry.Slack_verification
        | Ok _ | Error (Slack_app.Slack_disabled | Slack_app.Slack_config_invalid _
                      | Slack_app.App_unreachable (No_app_file | App_not_started _ | App_closed _)) ->
          Refused)
     | _ when Option.is_none sender_team_id && Option.is_none direct_messages_team_id ->
       if Writer.observation_current facts ~keeper route then Observation else Refused
     | Linked_and_allowed person -> Manager person
     | Guest { grant; linked = false } -> Guest (grant, None)
     | Guest { grant; linked = true } ->
       (match Writer.linked_sender facts ~sender_team_id ~sender_user_id:user_id with
        | Some person -> Guest (grant, Some person)
        | None -> Refused)
     | Not_linked | Linked_not_allowed _ | Guest_refused _
     | Test_operator | No_access_environment -> Refused)
  | Some (Dashboard _ | Telegram _ | Imessage _ | Gate _ | Discord _ | Keeper _ | Unrouted _)
  | None -> Other_channel
;;

(* A Slack turn may have been admitted immediately before a settings
   refresh. Keep the writer from admission, then check the exact saved
   route against the current snapshot. Never replace that writer with
   the account that happens to be current when verification finishes. *)
let identify ~keeper ~continuation ~chat_writer facts =
  match read_sender ~keeper ~continuation facts with
  | (Other_channel | Refused | Unverified _) as source -> source
  | (Manager _ | Guest _ | Observation) as source ->
    match Lazy.force chat_writer, source with
    | Slack_turn_admission_laws.Allowed expected, Manager person
      when Person.equal expected person -> source
    | Guest, Guest _ | Refused, Observation -> source
    | Zone_unreadable, _ -> Unverified Registry.Authority_snapshot
    | (Allowed _ | Guest | Refused | Not_slack | Links_off | No_environment),
      (Manager _ | Guest _ | Refused | Unverified _ | Other_channel | Observation) -> Refused
;;

let create ~config ~config_root ~(meta : Keeper_meta_contract.keeper_meta)
      ~continuation ~(chat_writer : Keeper_chat_writer.t Lazy.t) ~principal =
  let keeper = meta.name in
  let sender = identify ~keeper ~continuation ~chat_writer (lazy (read_facts ~keeper)) in
  { config; config_root; meta; continuation; principal; sender; chat_writer
  ; session_dir = Keeper_tool_entry.session_dir ~config ~meta
  }
;;

type sender_status = Current of t | Changed | Pending of Registry.verification

let sender_status turn facts =
  match turn.sender with
  | Other_channel -> Current turn
  | Refused -> Changed
  | Unverified _ ->
    (match identify ~keeper:turn.meta.name ~continuation:turn.continuation
             ~chat_writer:turn.chat_writer facts with
     | Unverified why -> Pending why
     | Other_channel | Refused -> Changed
     | (Manager _ | Guest _ | Observation) as sender -> Current { turn with sender })
  | (Manager _ | Guest _ | Observation) as original ->
    let current = read_sender ~keeper:turn.meta.name ~continuation:turn.continuation facts in
    match original, current with
    | _, Unverified why -> Pending why
    | Observation, Observation -> Current turn
    | Manager expected, Manager person when Person.equal expected person -> Current turn
    | Guest (grant, linked), Guest (now, person)
      when Grant.equal grant now && Option.equal Person.equal linked person -> Current turn
    | (Manager _ | Guest _ | Other_channel | Observation | Refused | Unverified _),
      (Manager _ | Guest _ | Other_channel | Observation | Refused) -> Changed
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

let check ?before_review ?(approval_requested = false) turn ~identity_tool_index ~tool_name ~input =
  (* The ordinary tool policy may already have asked. Bind that question
     to this Slack request without introducing any new prompts. *)
  let bind_slack =
    match turn.sender with
    | Other_channel -> false
    | Refused | Unverified _ | Guest _ | Manager _ | Observation -> approval_requested
  in
  let keeper = turn.meta.name in
  let rules =
    Patchbay_toml.outside_text_rules_for ~config_root:turn.config_root ~keeper_name:keeper
  in
  let may_ask kind =
    Law.outward kind
    && match rules with
       | Law.Rules_read rows -> List.exists (Law.rule_asks kind) rows
       | Law.Rules_unread -> true
  in
  match rules with
  | Law.Rules_read [] when not bind_slack -> Run
  | Law.Rules_read _ | Law.Rules_unread ->
    let resolve = classify turn ~identity_tool_index ~tool_name ~input in
    match resolve () with
    | Error reason -> Reject reason
    | Ok target when not (bind_slack || may_ask target.kind) -> Run
    | Ok target ->
      let kind = target.kind in
      let rec capture prepare =
        let snapshot = lazy (facts turn) in
        match sender_status turn snapshot, prepare with
        | Pending Registry.Slack_verification, Some wait ->
          (match wait () with Error reason -> Reject reason | Ok () -> capture None)
        | Pending Registry.Authority_snapshot, _ | Pending Slack_verification, None ->
          Reject "This Slack request cannot be verified yet. The tool did not run."
        | Changed, _ ->
          Reject "This Slack request is no longer authorized. The tool did not run."
        | Current turn, _ ->
          let writers = record turn in
          let facts = Lazy.force snapshot in
          let fact team user = Writer.account_fact facts ~team ~user in
          let policy =
            Law.decide Person.equal String.equal keeper rules writers fact turn.principal kind
          in
          match policy with
          | Law.Run when not bind_slack -> Run
          | Law.Run | Law.Ask ->
            (match writers with
             | Law.Unrecorded ->
               Log.Keeper.warn ~keeper_name:keeper
                 "Outside action held. Restore this trace's matching writer record from backup \
                  or start an empty session under a new Keeper name. Existing history was preserved.";
               Reject "The session record is unavailable. The tool did not run."
             | Recorded writers -> Ask { turn; tool_name; input; resolve; target; writers; facts; policy })
      in
      capture before_review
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

let approval_reason review ~ordinary =
  match review.policy with Law.Ask -> because review | Law.Run -> ordinary
;;

let slack_owner_registration review =
  match review.turn.sender with
  | Other_channel -> None
  | Refused | Unverified _ | Guest _ | Manager _ | Observation ->
    Writer.slack_owner_registration review.facts ~keeper:review.turn.meta.name
;;

(* Confidential. Only the fingerprint of this evidence may leave the host. *)
let private_sender review : Yojson.Safe.t option =
  let person id = `String (Person.to_string id) in
  match review.turn.sender with
  | Other_channel | Refused | Unverified _ | Observation -> None
  | Manager id -> Some (`Assoc ["manager", person id])
  | Guest (grant, linked) ->
    Some (`Assoc [ "guest", `String (Grant.to_string grant)
                 ; "linked", Option.fold ~none:`Null ~some:person linked ])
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
    ] @ (match review.policy with Law.Ask -> [] | Law.Run -> ["ordinary_approval", `Bool true])
      @ (match turn.meta.current_task_id with
         | None -> []
         | Some task -> ["task", `String (Keeper_id.Task_id.to_string task)])
      @ (match Target.private_destination review.target with None -> [] | Some at -> ["destination", at])
      @ (match private_sender review with None -> [] | Some sender -> ["sender", sender]))
  in
  `String (Keeper_approval_request_fingerprint.request_fingerprint private_scope)
;;

let check_reviewer review reviewer =
  let turn = review.turn in
  let grant = { Law.granted_record = review.writers; granted_principal = turn.principal } in
  let current = record turn in
  (* A revocation invalidates the question, even if the reviewer still manages this Keeper. *)
  let snapshot = lazy (facts turn) in
  if not (Law.grant_applies Person.equal String.equal grant current turn.principal)
  then Registry.Obsolete
  else match sender_status turn snapshot with
  | Pending why -> Registry.Verification_pending why
  | Changed -> Registry.Obsolete
  | Current turn ->
    if not (Target.still_applies review.target (Result.to_option (review.resolve ())))
    then Registry.Obsolete
    else
      Writer.review_status (Lazy.force snapshot) ~keeper:turn.meta.name
        ~authority:(match turn.sender with
          | Other_channel -> Keeper_manager
          | Refused | Unverified _ | Guest _ | Manager _ | Observation -> Registered_slack_owner)
        ~principal:turn.principal ~record:current reviewer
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
    if not (String.equal (fingerprint input) (fingerprint approved_input)) then Gate.Ineligible
    else
      match Person.of_string reviewer with
      | Error _ -> Gate.Ineligible
      | Ok person ->
        match check_reviewer review (Law.Masc_person person) with
        | Registry.Authorized -> Gate.Eligible
        | Unauthorized | Obsolete -> Gate.Ineligible
        | Verification_pending _ -> Gate.Unverified
  in
  let decide ?cycle_grant () =
    match sender_status turn (lazy (facts turn)) with
    | Current _ -> Gate.decide_human ?cycle_grant ~authorize request
    | Changed -> Error Gate.Authority_changed
    | Pending _ -> Error Gate.Authority_unverified
  in
  let answer =
    match cycle_grant with
    | None -> decide ()
    | Some cycle_grant ->
      match decide ~cycle_grant () with
      | Error (Gate.Approval_not_applicable | Authority_changed) -> decide ()
      | Error (Wrong_operation | Authority_unverified) | Ok _ as result -> result
  in
  match answer with
  | Ok (Gate.Allow _) -> Agent_core.Hooks.Continue
  | Ok (Gate.Deferred { approval_id; _ }) ->
    on_deferred ~approval_id:(Some approval_id);
    Agent_core.Hooks.Block "Waiting for human approval. The tool did not run."
  | Error Gate.Authority_unverified ->
    Agent_core.Hooks.Block "Reviewer records could not be verified. The tool did not run."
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
