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
  | Guest of Slack_sender_access.grant * Person.t option

type t =
  { config : Workspace.config
  ; config_root : string
  ; meta : Keeper_meta_contract.keeper_meta
  ; continuation : Keeper_continuation_channel.t option
  ; principal : Writer.principal
  ; asked_for : Keeper_approval_origin.t -> Writer.principal
  ; sender : sender
  ; scheduled_results : Keeper_continuation_channel.t option list
  ; chat_writer : Keeper_chat_writer.t Lazy.t
  }

(* What asks for an answer to a call. *)
type cause =
  | Rule (* of a patch. The ordinary policy can ask in a Slack request, too *)
  | Every_call of Lane_addon_call_context.window option
      (* of this tool, whatever the rules say, and the window it goes to *)

type review =
  { turn : t
  ; cause : cause
  ; tool_name : string
  ; input : Yojson.Safe.t
  ; shown : Yojson.Safe.t (** What whoever answers reads of [input]. *)
  ; resolve : unit -> (Target.t, string) result
  ; target : Target.t
  ; writers : Writer.identity list
  ; facts : Writer.facts
  ; answerer : Law.answerer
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
     | Zone_uncertain _ | Mention_path_unread Storage_unavailable -> Unverified Registry.Authority_snapshot
     | Mention_path_unread Wiring_rejected -> Refused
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

let schedule_targets selected = function
  | Some route -> Keeper_continuation_channel.same_route selected route
  | None -> false
;;

(* A missing receipt cannot arrive in an app hello. A new link for this
   account cannot tell us who created the schedule either. *)
let schedule_missing_registration turn =
  match turn.continuation with
  | Some (Slack { registration = None; _ } as selected) ->
    List.exists (schedule_targets selected) turn.scheduled_results
  | Some (Slack { registration = Some _; _ } | Dashboard _ | Telegram _ | Imessage _
         | Gate _ | Discord _ | Keeper _ | Unrouted _) | None -> false
;;

(* A scheduled result names where to send a reply. Only receipts issued
   to the owner of this Keeper can make a whole batch delivery-only.
   Never decide from the last row or from the account linked today. *)
let tool_origin turn snapshot =
  match turn.continuation, turn.scheduled_results with
  | Some (Slack _ as selected), (_ :: _ as results) ->
    let issued_to_owner = lazy (Writer.owner_delivery (Lazy.force snapshot) selected) in
    let owner_result row = schedule_targets selected row && Lazy.force issued_to_owner in
    Connector_laws.tool_origin_of owner_result results
  | Some (Slack _), []
  | Some (Dashboard _ | Telegram _ | Imessage _ | Gate _ | Discord _ | Keeper _ | Unrouted _), _
  | None, _ -> Connector_laws.Sender_required
;;

let create ~config ~config_root ~(meta : Keeper_meta_contract.keeper_meta) ~stimuli
      ~continuation ~(chat_writer : Keeper_chat_writer.t Lazy.t) ~principal ~asked_for =
  let keeper = meta.name in
  let sender = identify ~keeper ~continuation ~chat_writer (lazy (read_facts ~keeper)) in
  (* Keep one entry per row. Dropping a non-schedule would turn a mixed
     batch into a batch of schedules. Do not retain the message bodies. *)
  let scheduled_results =
    List.map
      (fun row ->
        Option.bind (Keeper_event_queue.scheduled_wake row) (fun due -> due.result_delivery))
      stimuli
  in
  { config; config_root; meta; continuation; principal; asked_for; sender; scheduled_results; chat_writer }
;;

let mention_guest = function
  | Guest (Channel_mention, _) -> true
  | Guest (Invitation _, _) | Manager _ | Other_channel | Observation
  | Refused | Unverified _ -> false
;;

let reply_only turn =
  match turn.sender with
  | Refused | Unverified _ -> Lazy.force turn.chat_writer = Slack_turn_admission_laws.Guest
  | (Guest _ | Manager _ | Other_channel | Observation) as sender -> mention_guest sender
;;

type sender_status = Current of t | Changed | Pending of Registry.verification

let same_grant (left : Slack_sender_access.grant) (right : Slack_sender_access.grant) =
  match left, right with
  | Invitation a, Invitation b -> Grant.equal a b
  (* [read_sender] already checked the saved registration, including the
     sender, channel and full cable selection, against the live one. *)
  | Channel_mention, Channel_mention -> true
  | Channel_mention, Invitation _ | Invitation _, Channel_mention -> false
;;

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
      when same_grant grant now && Option.equal Person.equal linked person -> Current turn
    | (Manager _ | Guest _ | Other_channel | Observation | Refused | Unverified _),
      (Manager _ | Guest _ | Other_channel | Observation | Refused) -> Changed
;;

let verify_app turn clock () =
  match Slack_apps.await_verified_app ~keeper_name:turn.meta.name ~clock ~timeout_sec:None with
  | App_ready -> Ok ()
  | App_unavailable -> Error "The Slack app is unavailable. The tool did not run."
  | Verification_timed_out -> Error "Slack app verification timed out. The tool did not run."
;;

let prepare_for_tools ?clock turn =
  (* Only the app's hello has a bounded readiness signal. An unreadable
     authority snapshot cannot establish the kind of guest. Keep tools
     off for this turn and read a fresh snapshot on the next request. *)
  match turn.sender, clock with
  | Unverified Registry.Slack_verification, Some clock when reply_only turn ->
    (match verify_app turn clock () with
     | Error _ -> turn
     | Ok () ->
       match sender_status turn (lazy (facts turn)) with
       | Current verified -> verified
       | Changed | Pending _ -> turn)
  | (Unverified (Registry.Slack_verification | Authority_snapshot)
    | Other_channel | Observation | Manager _ | Refused | Guest _), _ -> turn
;;

let record turn =
  Keeper_session_record.record (Keeper_tool_entry.place ~config:turn.config ~meta:turn.meta)
;;

(* What a call does, as far as its name and arguments tell. *)
type described =
  | Effect of Law.effect_kind
  | Addressed of Keeper_tool_descriptor.t * Yojson.Safe.t

let describe turn ~identity_tool_index ~tool_name ~input =
  let module D = Keeper_tool_descriptor_resolution in
  match D.validated_descriptor_and_input_for_tool_call ~tool_name ~input with
  | None ->
    Effect (Keeper_tool_approval_policy.undescribed_effect ~identity_tool_index ~tool_name)
  | Some (Error _) ->
    (* The handler refuses the same invalid input before it can act. *)
    Effect Law.Within
  | Some (Ok (descriptor, args)) ->
    let sandbox = Keeper_sandbox_runner.effective_sandbox_profile ~meta:turn.meta in
    match Keeper_tool_effect.of_call ~sandbox descriptor args with
    | Known { effect_kind = Before_call kind; _ } -> Effect kind
    | Known { effect_kind = At_handler; _ } -> Addressed (descriptor, args)
    | Unresolved -> Effect Law.Writes_outside
;;

(* Where an addressed call lands is read from the conversation it answers. *)
let target_of turn = function
  | Effect kind -> Ok (Target.fixed kind)
  | Addressed (descriptor, args) ->
    Target.resolve ~config:turn.config ~meta:turn.meta
      ~continuation:turn.continuation ~descriptor ~args
;;

let classify turn ~identity_tool_index ~tool_name ~input () =
  target_of turn (describe turn ~identity_tool_index ~tool_name ~input)
;;

(* A guest's own turn is a person's to review even when the guest is also a
   linked masc user, whose words would otherwise be the principal's. *)
let judge_on turn =
  match turn.sender with
  | Guest _ | Refused | Unverified _ -> false
  | Other_channel | Observation | Manager _ ->
    Keeper_gate_auto_judge_queue.judge_reviews_outside_text
      ~base_path:turn.config.base_path
;;

let read_rules turn =
  Patchbay_toml.outside_text_rules_for ~config_root:turn.config_root
    ~keeper_name:turn.meta.name
;;

let rules turn =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () -> read_rules turn)
;;

(* Every tool call asks, so both parts are one job. Reading the rules lists the
   patch folder and stats each file in it even when all of them are cached, and
   describing the call checks its arguments against the tool's schema. [None]:
   no rule covers this turn and nothing else asked about the call. *)
let rules_and_effect turn ~asked ~identity_tool_index ~tool_name ~input =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match read_rules turn with
    | Law.Rules_read [] when not asked -> None
    | (Law.Rules_read _ | Law.Rules_unread) as rules ->
      Some (rules, describe turn ~identity_tool_index ~tool_name ~input))
;;

let account_fact facts team user = Writer.account_fact facts ~team ~user

let answerer_of turn ~every_call ~rules ~writers ~facts kind =
  let judge_on = judge_on turn in
  match
    Law.answered_by Person.equal String.equal (Writer.managers facts) judge_on
      turn.meta.name rules writers (account_fact facts) turn.principal kind
  with
  | Law.No_question when every_call -> if judge_on then Law.Asks_judge else Law.Asks_person
  | (Law.Asks_judge | Asks_person | No_question) as answerer -> answerer
;;

let is_every_call review =
  match review.cause with
  | Every_call _ -> true
  | Rule -> false
;;

let review_for = function
  | Law.Asks_judge -> Scoped_review_laws.asked_as true
  | Law.Asks_person | Law.No_question -> Scoped_review_laws.asked_as false
;;

let asking_writers turn ~facts ids =
  Law.asking_writers Person.equal (Writer.managers facts) (account_fact facts) turn.principal ids
;;

(* The hash of a stored file tells whoever answers nothing of the document the
   call puts where people open it, or hands to an Add-on. *)
let shown_input ~base_path ~keeper_name ~identity_tool_index ~tool_name ~input =
  let module D = Keeper_tool_descriptor_resolution in
  match D.validated_descriptor_and_input_for_tool_call ~tool_name ~input with
  | Some (Ok (descriptor, args))
    when Keeper_tool_descriptor.(descriptor.runtime_handler = Tool_artifact_publish) ->
    Keeper_artifact_publish.shown ~base_path ~keeper_name args
    |> Result.map_error (fun ((_ : Tool_result.tool_failure_class), reason) -> reason)
  | Some (Ok _ | Error _) -> Ok input
  | None ->
    (match Keeper_identity_tool_index.find identity_tool_index ~tool_name with
     | Some (Keeper_identity_tool_index.Addon_export export) ->
       Lane_addon_stored_file.shown ~base_path ~keeper_name ~schema:export.tool.input_schema input
     (* A machine's tools take no stored file. *)
     | Some (Service_tool _ | Machine_tool _) | None -> Ok input)
;;

let reviewed_every_time ~identity_tool_index ~tool_name =
  match Keeper_identity_tool_index.find identity_tool_index ~tool_name with
  | Some (Keeper_identity_tool_index.Addon_export export)
    when Lane_addon_tool_export.is_always_reviewed export -> Some export
  | Some (Addon_export _ | Service_tool _ | Machine_tool _) | None -> None
;;

(* The call as whoever answers reads it, and what asks for the answer. *)
let put_to_answerer turn ~every_call ~identity_tool_index ~tool_name ~input =
  let keeper_name = turn.meta.name in
  match every_call with
  | None ->
    shown_input ~base_path:turn.config.base_path ~keeper_name ~identity_tool_index ~tool_name ~input
    |> Result.map (fun shown -> shown, Rule)
  | Some export ->
    Keeper_lane_addon_runtime.explain ~config:turn.config ~keeper_name ~export ~arguments:input
    |> Result.map (fun { Lane_addon_call_context.in_words; window } -> in_words, Every_call window)
;;

type decision = Run | Reject of string | Ask of review

(* Whether a rule may name this answer and no rule could be read. Nobody asked
   for the answer to an observed post, and a colleague may have written it
   (RFC a-cable-brings-the-posts-that-call-the-owner D5). A conversation that
   holds nobody else's words has no writer a rule could name. *)
let answers_past_unread_rules turn ~rules (kind : Law.effect_kind) =
  match turn.sender, rules, kind with
  | Observation, Law.Rules_unread, Answers_here -> true
  | Observation, Law.Rules_unread,
    ( Within | Posts_elsewhere | Hands_off | Persists | Writes_outside | Sends_to_network
    | Runs_code )
  | Observation, Law.Rules_read _, _
  | (Other_channel | Refused | Unverified _ | Guest _ | Manager _), _, _ -> false
;;

let rec check ?before_review ?(approval_requested = false) turn
    ~identity_tool_index ~tool_name ~input =
  let answer_only = Reject "This Slack guest may receive an answer only. The tool did not run." in
  (* The ordinary tool policy may already have asked. Bind that question
     to this Slack request without introducing any new prompts. *)
  let bind_slack =
    match turn.sender with
    | Other_channel -> false
    | Refused | Unverified _ | Guest _ | Manager _ | Observation -> approval_requested
  in
  (* A rule chooses which calls to review. A direct request still needs
     its sender. Check after resolving the target, which can wait.
     If we waited for the app, read the rules and resolve the target anew. *)
  let with_sender ~review proceed =
    let snapshot = lazy (facts turn) in
    match sender_status turn snapshot, before_review with
    (* A guest who was unverified at setup can now be a known mention. *)
    | Current turn, _ when mention_guest turn.sender -> answer_only
    | Current turn, _ -> proceed turn snapshot
    | (Changed | Pending _), _
      when not (Connector_laws.recheck_sender (tool_origin turn snapshot) review) -> Run
    | Pending Registry.Slack_verification, Some wait ->
      (match wait () with
       | Error reason -> Reject reason
       | Ok () -> check ~approval_requested turn ~identity_tool_index ~tool_name ~input)
    | Pending Registry.Authority_snapshot, _ | Pending Slack_verification, None ->
      Reject "This Slack request cannot be verified yet. The tool did not run."
    | Changed, _ ->
      Reject "Cannot verify this Slack request. Check the app connection and the original \
              registration or invitation. The tool did not run."
  in
  (* An already identified mention never resolves a tool target or waits
     for the app, even when the connection or the list has since changed. *)
  if mention_guest turn.sender then answer_only
  else if schedule_missing_registration turn then
    Reject "This Slack schedule has no saved registration. Cancel it and create it again \
            in the original Slack conversation. The tool did not run."
  else
  let every_call = reviewed_every_time ~identity_tool_index ~tool_name in
  let asked = bind_slack || Option.is_some every_call in
  match rules_and_effect turn ~asked ~identity_tool_index ~tool_name ~input with
  | None -> with_sender ~review:false (fun _ _ -> Run)
  | Some (rules, described) ->
    let may_ask kind =
      match rules with
      | Law.Rules_read rows -> Law.askable kind && List.exists (Law.rule_asks kind) rows
      | Law.Rules_unread -> Law.outward kind
    in
    match target_of turn described with
    | Error reason -> Reject reason
    | Ok target ->
      let kind = target.kind in
      let review = asked || may_ask kind in
      with_sender ~review (fun turn snapshot ->
        let unread_rules = answers_past_unread_rules turn ~rules kind in
        if not (review || unread_rules) then Run
        else
          let keeper = turn.meta.name in
          let resolve = classify turn ~identity_tool_index ~tool_name ~input in
          let writers = record turn in
          let facts = Lazy.force snapshot in
          let answerer =
            answerer_of turn ~every_call:(Option.is_some every_call) ~rules ~writers ~facts kind
          in
          match answerer with
          | Law.No_question when not (bind_slack || unread_rules) -> Run
          | Law.No_question | Law.Asks_judge | Law.Asks_person ->
            (match writers with
             | Law.Unrecorded ->
               Log.Keeper.warn ~keeper_name:keeper
                 "Outside action held. Restore this Keeper's writer record from backup \
                  or start an empty session under a new Keeper name. Existing history was preserved.";
               Reject "The session record is unavailable. The tool did not run."
             | Recorded _ when Writer.uncertain facts ->
               Reject "The account records cannot be read right now. The tool did not run."
             | Recorded writers ->
               let writers = asking_writers turn ~facts writers in
               (match unread_rules, writers with
                | true, _ :: _ ->
                  Reject
                    "The Patchbay approval rules cannot be read, so whether this answer \
                     needs approval is unknown. The tool did not run."
                | true, [] when not bind_slack -> Run
                | true, [] | false, _ ->
                  (match put_to_answerer turn ~every_call ~identity_tool_index ~tool_name ~input with
                   | Error reason -> Reject reason
                   | Ok (shown, cause) ->
                     Ask { turn; cause; tool_name; input; shown; resolve; target; writers; facts
                         ; answerer }))))
;;

let answerer review = review.answerer
let tool_name review = review.tool_name
let effect_kind review = review.target.kind
let shown review = review.shown

let because review =
  let describe identity =
    match Writer.writer review.facts review.turn.principal identity with
    | Writer.Principal | Writer.Manager -> None
    | Standing standing ->
      Some (Word.standing standing ^ " " ^ Yojson.Safe.to_string (Writer.identity_to_json identity))
  in
  let sources = String.concat ", " (List.filter_map describe review.writers) in
  let reason =
    match review.cause with
    | Rule -> Printf.sprintf "Patchbay requires approval for %s." (Word.effect_name review.target.kind)
    | Every_call window ->
      "Every run in the apps of this Mac needs approval."
      ^ Option.fold window ~none:"" ~some:(fun { Lane_addon_call_context.app; title } ->
          Printf.sprintf " This one goes to %s%s." app
            (if title = "" then "" else ", " ^ Yojson.Safe.to_string (`String title)))
  in
  if sources = "" then reason else reason ^ " Sources: " ^ sources
;;

let approval_reason review ~ordinary =
  match review.answerer with
  | Law.Asks_judge | Law.Asks_person -> because review
  | Law.No_question -> ordinary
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
  | Guest (Channel_mention, _) -> None
  | Guest (Invitation grant, linked) ->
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
    ] @ (match review.answerer with
         | Law.Asks_judge | Law.Asks_person -> []
         | Law.No_question -> ["ordinary_approval", `Bool true])
      @ (match turn.meta.current_task_id with
         | None -> []
         | Some task -> ["task", `String (Keeper_id.Task_id.to_string task)])
      @ (match Target.private_destination review.target with None -> [] | Some at -> ["destination", at])
      @ (match private_sender review with None -> [] | Some sender -> ["sender", sender])
      (* The same arguments can stand for something else by the next call, and
         an answer given late in a chat finds that call by this scope. *)
      @ (if is_every_call review then ["shown", review.shown] else []))
  in
  `String (Keeper_approval_request_fingerprint.request_fingerprint private_scope)
;;

(* The parts of a question any answer must still find: the writers whose words
   can ask, the sender and the destination. *)
let still_asked review answered =
  let turn = review.turn in
  let grant = { Law.granted_record = review.writers; granted_principal = turn.principal } in
  (* Resolved before the record and the accounts are read: finding a Slack
     message's thread reads the chat file and waits, and the accounts must be
     current when the answer is given. *)
  let target = Result.to_option (review.resolve ()) in
  let current = record turn in
  (* A revocation invalidates the question, even if the reviewer still manages this Keeper. *)
  let snapshot = lazy (facts turn) in
  match sender_status turn snapshot with
  | Pending why -> Registry.Verification_pending why
  | Changed -> Registry.Obsolete
  | Current turn ->
    let facts = Lazy.force snapshot in
    if Writer.uncertain facts
    then Registry.Verification_pending Registry.Authority_snapshot
    else if not
              (Law.grant_applies Person.equal String.equal (Writer.managers facts)
                 (account_fact facts) grant current turn.principal
               && Target.still_applies review.target target)
    then Registry.Obsolete
    else answered turn ~record:current ~facts
;;

let check_reviewer review reviewer =
  still_asked review (fun turn ~record ~facts ->
    Writer.review_status facts ~keeper:turn.meta.name
      ~authority:(match turn.sender with
        | Other_channel -> Keeper_manager
        | Refused | Unverified _ | Guest _ | Manager _ | Observation -> Registered_slack_owner)
      ~record reviewer)
;;

(* The judge's answer holds only while the judge may still give it: a mode now
   set to Manual, or rules that can no longer be read, leave the call to a
   person. *)
let check_judge review =
  (* Read before [still_asked] reads the accounts: this read waits, and the
     accounts must be current when the answer is given. *)
  let rules = rules review.turn in
  still_asked review (fun turn ~record ~facts ->
    let every_call = is_every_call review in
    let now = review_for (answerer_of turn ~every_call ~rules ~writers:record ~facts review.target.kind) in
    if Scoped_review_laws.still_answers now Scoped_review_laws.Answered_by_judge
    then Registry.Authorized
    else Registry.Obsolete)
;;

let accepts review reviewer = check_reviewer review reviewer = Registry.Authorized

(* An approval answers the question of the turn that asked it. The turn it
   wakes works for nobody on an Operator Keeper, so the same call would raise
   a different question there and the answer would never fit. Read the call as
   the asking turn did: for that principal, over the live record. *)
let as_asked review origin =
  let turn = review.turn in
  let principal = turn.asked_for origin in
  if Law.principal_eqb Person.equal principal turn.principal
  then review
  else
    let turn = { turn with principal } in
    match record turn with
    | Law.Unrecorded ->
      (* No approval holds without a record; [still_asked] refuses it. *)
      { review with turn }
    | Recorded ids as writers ->
      let facts = review.facts in
      { review with
        turn
      ; writers = asking_writers turn ~facts ids
      ; answerer =
          answerer_of turn ~every_call:(is_every_call review) ~rules:(rules turn) ~writers ~facts
            review.target.kind
      }
;;

type review_handler =
  live:Agent_core.Hooks.tool_approval_prompt option -> review -> Agent_core.Hooks.hook_decision

let review_call review ~live ~cycle_grants ~causal_context ~on_deferred =
  let turn = review.turn in
  let base_path = turn.config.base_path and keeper_name = turn.meta.name in
  let redaction = Keeper_secret_redaction.snapshot_waiting ~base_path ~keeper_name in
  (* A person or the judge decides on this text, so a mask may not hide what
     runs behind a secret. *)
  let redact_text = Keeper_secret_redaction.redact_approval_text redaction in
  let fingerprint = Keeper_approval_request_fingerprint.request_fingerprint in
  let arguments = Keeper_approval_request_fingerprint.canonical_request_json review.shown in
  let question review =
    `Assoc
      [ Gate.held_tool_key, `String review.tool_name
      ; "arguments", `String (Keeper_tool_approval_policy.printed_input ~redact_text arguments)
      ; "fingerprint", `String (fingerprint review.input)
      ; "effect", `String (Word.effect_name review.target.kind)
        (* Where the text that can ask came from. A writer's standing can
           change while an approval waits, and the queue matches on this
           input, so which standing it is stays out of it. *)
      ; ( "sources"
        , `List
            (List.map Writer.identity_kind review.writers
             |> List.sort_uniq String.compare
             |> List.map (fun kind -> `String kind)) )
      ; "scope", scope review
      ]
  in
  let request : Gate.request =
    { keeper_name; base_path
    ; input = question review
    ; operation = Gate.scoped_review_operation (review_for review.answerer)
    ; effect_kind = review.target.kind
    ; call_summary = Some (redact_text (because review))
    ; causal_context
    ; task_id = Option.map Keeper_id.Task_id.to_string turn.meta.current_task_id
    ; continuation_channel = turn.continuation
    ; sandbox_profile = None
    }
  in
  let authorize ~answer ~(approved : Keeper_approval_queue_rules_types.pending_approval) =
    let asked = as_asked review approved.origin in
    let status =
      if not (String.equal (fingerprint (question asked)) (fingerprint approved.input))
      then Registry.Obsolete
      else
        match answer with
        | Keeper_approval_queue_grant.Answered_by_judge -> check_judge asked
        | Keeper_approval_queue_grant.Answered_by_person reviewer ->
          (match Person.of_string reviewer with
           | Error _ -> Registry.Unauthorized
           | Ok person -> check_reviewer asked (Law.Masc_person person))
    in
    match status with
    | Registry.Authorized -> Gate.Eligible
    | Unauthorized | Obsolete -> Gate.Ineligible
    | Verification_pending _ -> Gate.Unverified
  in
  let destination =
    match review.cause with
    | Every_call (Some { app; title }) ->
      Keeper_call_destination.mac_app ~app:(redact_text app) ~window:(redact_text title)
    | Every_call None | Rule ->
      Target.place ~config:turn.config ~meta:turn.meta ~continuation:turn.continuation
        ~tool_name:review.tool_name ~input:review.input review.target
  in
  let decide ?cycle_grant facts =
    match sender_status turn facts with
    | Current _ -> Gate.decide_review ?cycle_grant ~destination ~authorize request
    | Changed -> Error Gate.Authority_changed
    | Pending _ -> Error Gate.Authority_unverified
  in
  (* An approval brought by this turn answers its original call even if
     the operator has since set a live deadline. Unrelated grants leave
     the new question to today's policy. *)
  let read_once = lazy (facts turn) in
  let try_grant cycle_grant () =
    match decide ~cycle_grant read_once with
    | Error (Gate.Approval_not_applicable | Authority_changed) -> None
    | (Error (Wrong_operation | Authority_unverified) | Ok _) as answer -> Some answer
  in
  let finish = function
    | Ok (Gate.Allow _) -> Agent_core.Hooks.Continue
    | Ok (Gate.Deferred { approval_id; _ }) ->
      on_deferred ~approval_id:(Some approval_id);
      Agent_core.Hooks.Block "Waiting for approval. The tool did not run."
    | Error Gate.Authority_unverified ->
      Agent_core.Hooks.Block "Reviewer records could not be verified. The tool did not run."
    | Ok (Gate.Refused _ | Gate.Unavailable _)
    | Error (Wrong_operation | Approval_not_applicable | Authority_changed) ->
      Agent_core.Hooks.Block "The approval could not be verified. The tool did not run."
  in
  match Scoped_review_laws.first_answer Option.is_none (List.map try_grant cycle_grants)
          (fun () -> None), live with
  | Some answer, _ -> finish answer
  | None, Some prompt -> Agent_core.Hooks.ElicitToolApproval prompt
  | None, None -> finish (decide (lazy (facts turn)))
;;

let gate review ?live ?(cycle_grants = []) ~causal_context ~on_deferred () =
  match live, cycle_grants with
  | Some prompt, [] -> Agent_core.Hooks.ElicitToolApproval prompt
  | None, _ | Some _, _ :: _ ->
    review_call review ~live ~cycle_grants ~causal_context ~on_deferred
;;

let before_call ?clock turn ~identity_tool_index ~on_review (event : Agent_core.Hooks.hook_event) =
  match event with
  | PreToolUse { tool_name; input; _ } ->
    let before_review = Option.map (verify_app turn) clock in
    (match check ?before_review turn ~identity_tool_index ~tool_name ~input with
     | Run -> Agent_core.Hooks.Continue
     | Reject reason -> Agent_core.Hooks.Block reason
     | Ask review -> on_review review)
  | BeforeTurn _ | BeforeTurnParams _ | AfterTurn _ | AfterRestoredTurn _
  | PostToolUse _ | PostToolUseFailure _ | OnToolError _ | OnError _ | OnStop _ ->
    Agent_core.Hooks.Continue
;;
