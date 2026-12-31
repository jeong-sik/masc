module Policy = Keeper_tool_approval_policy
module Registry = Keeper_tool_approval_registry
module Late = Keeper_late_approval
module Mode = Keeper_tool_approval_mode
module Outside = Keeper_outside_text
module Writer = Outside_text_writer
module Events = Keeper_chat_events

(* Only an actual positive answer enters the two release checks. *)
type answer =
  | Allow of Events.approval_source
  | Refuse of Events.approval_source
  | Invalidated_wait
  | Displaced_wait
  | Wait_expired

type t =
  { for_session :
      t -> Outside.t -> identity_tool_index:Keeper_identity_tool_index.t ->
      on_review:Outside.review_handler -> t
  ; pre_tool_use : identity_tool_index:Keeper_identity_tool_index.t -> Agent_core.Hooks.hook
  ; tool_approval : Agent_core.Hooks.tool_approval_callback
  ; identity_tool_index : Keeper_identity_tool_index.t
  }

type protection =
  { chat : t option
  ; unattended : Agent_core.Hooks.hook
  }

type origin =
  | Non_slack
  | Slack of { registration : string option; authorize : unit -> bool }

let origin_of_channel ~keeper_name (channel : Keeper_continuation_channel.t) =
  match channel with
  | Slack { registration; _ } ->
    let authorize () =
      (* A guest's tool request goes to the dashboard for review. Whether
         Slack receives buttons or accepts a press is a separate decision.
         Recheck the original grant on every use. *)
      (* A pending hello is not a mismatched installation. *)
      Option.is_some (Slack_apps.open_keeper_bot ~keeper_name)
      && match Keeper_chat_writer.of_route ~keeper_name (Some channel) with
         | Slack_turn_admission_laws.Allowed _ | Guest -> true
         | Refused ->
           (* A stored observation has no sender team. Only the original
              owner's live channel observation can open a question. *)
           Slack_sender_access.may_post_observation
             (Runtime_account_access.keeper_access_environment ()) ~keeper:keeper_name channel
         | Zone_unreadable | No_environment | Links_off | Not_slack -> false
    in
    Slack { registration; authorize }
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    Non_slack

(* No logging, scheduling or publication may intervene between a
   successful final check and returning authority to the caller. *)
let release_approved source ~recheck ~close ~stop =
  let release () =
    match recheck () with
    | Agent_core.Hooks.Approved -> close (Events.approved source); recheck ()
    | (Denied | Timed_out) as decision -> decision
  in
  match release () with
  | Agent_core.Hooks.Approved -> Agent_core.Hooks.Approved
  | Denied -> stop Events.Recheck_denied; Agent_core.Hooks.Denied
  | Timed_out -> stop Events.Recheck_timed_out; Agent_core.Hooks.Timed_out
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    let reason = match exn with
      | Eio.Cancel.Cancelled _ -> Events.Recheck_cancelled
      | _ -> Events.Recheck_failed
    in
    (try stop reason with
     | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
     | _ -> Log.Keeper.warn "could not publish the interrupted approval");
    Printexc.raise_with_backtrace exn backtrace

let create ~occurrence_for ~origin ~registry ~late_approvals ~publish ~redact_text ~clock ~base_path
    ~keeper_name ~timeout_sec =
  let slack_registration =
    match origin with Non_slack -> None | Slack { registration; _ } -> registration
  in
  let current ~tool_name =
    let refused reason decision =
      Log.Keeper.warn "tool approval withheld keeper=%s tool=%s reason=%s"
        keeper_name tool_name reason;
      Error decision
    in
    match origin with
    | Non_slack -> Ok ()
    | Slack { registration = None; _ } ->
      refused "slack_registration_missing" Agent_core.Hooks.Denied
    | Slack { registration = Some _; authorize } ->
      if authorize () then Ok ()
      else
        (* Do not hold the registry or journal while waiting for hello.
           A reload can finish between the first check and this snapshot. *)
        match Slack_apps.await_verified_app ~keeper_name ~clock ~timeout_sec:(timeout_sec ()) with
        | Slack_apps.App_ready ->
          if authorize () then Ok ()
          else refused "slack_registration_or_access_changed" Agent_core.Hooks.Denied
        | App_unavailable -> refused "slack_app_unavailable" Agent_core.Hooks.Denied
        | Verification_timed_out ->
          refused "slack_verification_timeout" Agent_core.Hooks.Timed_out
  in
  let pre_tool_use ~identity_tool_index (event : Agent_core.Hooks.hook_event) =
    match event with
    | Agent_core.Hooks.PreToolUse { tool_name; input; _ } -> (
        (* Consulted per call, not captured at gate construction: the stance
           is an operator's live control, and a gate built at boot would pin
           the stance the keeper booted with. *)
        match Mode.resolve (Mode.shared ()) ~keeper_name with
        | Mode.Yolo -> Agent_core.Hooks.Continue
        | Mode.Auto -> (
            match
              Policy.verdict_for
                ~identity_tool_index
                ~tool_name ~input
            with
            | Policy.Run -> Agent_core.Hooks.Continue
            | Policy.Ask { because } ->
              (match
                 Outside.shown_input ~base_path ~keeper_name ~identity_tool_index ~tool_name ~input
               with
               | Error reason -> Agent_core.Hooks.Block reason
               | Ok shown ->
                 Agent_core.Hooks.ElicitToolApproval
                   { question = Policy.question_for ~redact_text ~tool_name ~input:shown
                   ; because
                   })))
    (* This hook is installed at pre_tool_use only, so no other stage reaches
       it. Named rather than left to a catch-all: a stage added later should
       stop the build here and be decided on. *)
    | Agent_core.Hooks.BeforeTurn _
    | Agent_core.Hooks.BeforeTurnParams _
    | Agent_core.Hooks.AfterTurn _ | Agent_core.Hooks.AfterRestoredTurn _
    | Agent_core.Hooks.PostToolUse _
    | Agent_core.Hooks.PostToolUseFailure _
    | Agent_core.Hooks.OnToolError _
    | Agent_core.Hooks.OnError _
    | Agent_core.Hooks.OnStop _ ->
        Agent_core.Hooks.Continue
  in
  let read_facts () =
    Writer.read_facts (Runtime_account_access.keeper_access_environment ()) ~keeper:keeper_name
  in
  (* A stream can receive a tool question before a session is attached.
     Keep the original sender check and require the same owner here too. *)
  let check_owner ~registration ~authorize reviewer =
    let facts = read_facts () in
    match Writer.slack_review_authority facts ~keeper:keeper_name reviewer with
    | Writer.Authority_unavailable -> Registry.Verification_pending Authority_snapshot
    | Slack_app_verifying -> Registry.Verification_pending Slack_verification
    | Slack_owner live ->
      if String.equal live registration && authorize () then Registry.Authorized
      else Registry.Obsolete
    | Not_slack_owner ->
      if Slack_sender_access.same_registration (Some registration)
           (Writer.slack_owner_registration facts ~keeper:keeper_name)
      then Registry.Unauthorized
      else Registry.Obsolete
  in
  let matches_origin review =
    match origin, Outside.slack_owner_registration review with
    | Slack _, None | Non_slack, Some _ -> false
    | Slack _, Some _ | Non_slack, None -> true
  in
  let queue review wait =
    Outside_text_laws.queue_chat_review (Outside.answerer review) (Option.is_some wait)
  in
  let callback outside ~index =
    let check ~identity_tool_index ~tool_name ~input =
      match outside with
      | None -> Outside.Run
      | Some (turn, _) -> Outside.check ~approval_requested:true turn ~identity_tool_index ~tool_name ~input
    in
    let ask ~wait ?slack_owner_registration ?reviewer_check
        (request : Agent_core.Hooks.tool_approval_request) review =
      let scope = Option.map Outside.scope review in
      (* Registry checks run outside its mutex. Only a dashboard answer can
         suspend here. A socket click must promptly return its receipt. *)
      let check_live_reviewer check reviewer =
        match check reviewer with
        | (Registry.Authorized | Unauthorized | Obsolete
          | Verification_pending Authority_snapshot) as status -> status
        | (Registry.Verification_pending Slack_verification as pending) ->
          match reviewer with
          | Outside_text_laws.Masc_person _ ->
            (match current ~tool_name:request.tool_name with
             | Ok () -> check reviewer
             | Error Agent_core.Hooks.Timed_out -> pending
             | Error (Approved | Denied) ->
               (* The app may now be known while the authority log cannot be read. *)
               match check reviewer with
               | Registry.Verification_pending _ as status -> status
               | Authorized | Unauthorized | Obsolete -> Registry.Obsolete)
          | Slack_account _ | Discord_account _ | Operator_console | Bot_app _
          | Web_domain _ | Addon_output _ | Workspace | Unknown_writer ->
            pending
      in
      let check_reviewer = Option.map check_live_reviewer reviewer_check in
      let can_review reviewer =
        match check_reviewer with
        | Some check -> Option.exists (fun person -> check person = Registry.Authorized) reviewer
        | None ->
          (* A second writer may have arrived while the ordinary prompt was open. *)
          match check ~identity_tool_index:index ~tool_name:request.tool_name ~input:request.input with
          | Outside.Run -> true
          | Outside.Ask _ | Outside.Reject _ -> false
      in
      let tool_call_id =
        Agent_core.Tool_contract.Invocation.tool_use_id request.invocation
      in
      let approval_id = Random_id.uuid_v7 () in
      let shown =
        match review with
        | Some held -> Outside.shown held
        | None ->
          (* The hook showed it already. A file that is gone since then leaves
             the arguments as they were sent, and the call itself says so. *)
          Outside.shown_input ~base_path ~keeper_name ~identity_tool_index:index
            ~tool_name:request.tool_name ~input:request.input
          |> Result.value ~default:request.input
      in
      (* The arguments as sent, so the operator can judge the call -- but
         redacted first: every other text on this bus was redacted by the
         stream bridge before publish, and the journal keeps what the bus
         carries, so a raw secret here would be a raw secret at rest. The
         listing of open waits shows an operator the same three texts, so the
         registry is given these and not the raw ones. *)
      let args = Policy.printed_input ~redact_text shown in
      let question = redact_text request.prompt.question in
      let because =
        match review with
        | Some held -> redact_text (Outside.approval_reason held ~ordinary:request.prompt.because)
        | None -> redact_text request.prompt.because
      in
      let requested =
        Keeper_chat_events.Tool_approval_requested
           { occurrence = occurrence_for request.invocation
           ; tool_call_id
           ; approval_id
           ; tool_call_name = request.tool_name
           ; args
           ; question
           ; because
           }
      in
      let observe =
        External_activity_capture.decision ~base_path ~keeper:keeper_name ~approval_id
          ~tool:request.tool_name
      in
      (* Publication, not principal resolution or late-answer lookup, marks
         the request time in the timeline. *)
      let asked_at = ref None in
      let publish_request () =
        asked_at := Some (Eio.Time.now clock);
        publish requested
      in
      let record outcome =
        Option.iter (fun issued -> observe ~asked_at:issued ~at:(Eio.Time.now clock) outcome) !asked_at
      in
      let settle outcome =
        publish (Events.Tool_approval_settled { tool_call_id; approval_id; outcome });
        record outcome
      in
      let while_open f =
        try f () with exn ->
          let backtrace = Printexc.get_raw_backtrace () in
          let outcome =
            match exn with
            | Eio.Cancel.Cancelled _ -> Keeper_chat_events.Cancelled
            | _ -> Keeper_chat_events.Failed
          in
          if Option.is_some !asked_at then Eio.Cancel.protect (fun () -> settle outcome);
          Printexc.raise_with_backtrace exn backtrace
      in
      (* A remembered late answer settles this call before anyone is asked:
         it is the answer to this exact call (same keeper, tool, and
         canonical-args fingerprint), given after the first wait timed out.
         One use consumes it, so the call after this one is asked about as
         usual. *)
      let attempted_at = Eio.Time.now clock in
      let remembered =
        (* The registry's wait runs on this same clock, so ages in the store
           are measured against the same clock family. *)
        Late.take_reviewed late_approvals ?scope ~now:attempted_at ?slack_registration
          ~base_path
          ~keeper_name ~tool_name:request.tool_name ~args:request.input ()
      in
      (* A consumed answer cannot be returned to the journal. No prompt
         was published, so record only the owner's history. A live close
         event would have no matching request. *)
      let withheld () =
        if Option.is_some remembered then
          Eio.Cancel.protect (fun () ->
            observe ~asked_at:attempted_at ~at:(Eio.Time.now clock)
              Keeper_chat_events.Remembered_withheld)
      in
      (* The journal can yield. Keep the application check cancellable
         and report an interrupted verification before propagating it. *)
      match current ~tool_name:request.tool_name with
      | exception exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        withheld ();
        Printexc.raise_with_backtrace exn backtrace
      | Error decision ->
        withheld ();
        decision
      | Ok () ->
      let answer, reviewer =
        match remembered with
        | Some (remembered, reviewer) when can_review reviewer ->
            (* [take] has already spent the decision. Publishing can fail, but
               that never restores it or acknowledges an uncertain consume.
               A journaled Deliver records intent, not tool-effect completion. *)
            while_open publish_request;
            (match remembered with
             | Registry.Approve -> Allow Stored_answer
             | Registry.Deny -> Refuse Stored_answer), reviewer
        | Some _ | None -> (
            let outcome, reviewer =
              while_open (fun () ->
                Registry.await_reviewed ~base_path ?check_reviewer
                  ~on_timed_out:(fun () ->
                    (* Timing out blocks this call, not the turn: Agent Core turns
                       [Hooks.Timed_out] into a blocked tool result carrying
                       "Tool execution approval timed out" and reports
                       [Continue_after_batch], so the Keeper reads that result and
                       carries on. Recording the expired ask inside [on_timed_out]
                       keeps any racing [settle] waiting until the ask is durable
                       so a late answer is never discarded. *)
                    Late.note_timed_out late_approvals ?scope ~now:(Eio.Time.now clock)
                      ?slack_registration ?slack_owner_registration
                      ~base_path ~keeper_name ~tool_call_id ~approval_id
                      ~tool_name:request.tool_name ~args:request.input ())
                  registry ?timeout_sec:wait ~clock
                  ~on_registered:publish_request
                  ~keeper_name ~tool_call_id ~approval_id
                  ~tool_name:request.tool_name
                  ~args ~question ~because)
            in
            (match outcome with
            | Registry.Answered Registry.Approve -> Allow Live_answer
            | Registry.Answered Registry.Deny -> Refuse Live_answer
            | Registry.Invalidated -> Invalidated_wait
            | Registry.Timed_out -> Wait_expired
            (* Two waits claimed one call id, so neither answer can be trusted to be
               about this call. Denying is the conservative reading: the call the
               operator saw is not provably the call about to run. *)
            | Registry.Displaced -> Displaced_wait), reviewer)
      in
      let close outcome = Eio.Cancel.protect (fun () -> settle outcome) in
      match answer with
      | Refuse Live_answer -> close Events.Answered_deny; Agent_core.Hooks.Denied
      | Refuse Stored_answer -> close Events.Remembered_deny; Agent_core.Hooks.Denied
      | Invalidated_wait -> close Events.Cancelled; Agent_core.Hooks.Denied
      | Displaced_wait -> close Events.Displaced; Agent_core.Hooks.Denied
      | Wait_expired -> close Events.Timed_out; Agent_core.Hooks.Timed_out
      | Allow source ->
        (* Keep a stop on the same question even when the stream itself failed.
           A stopped grant never becomes a timed-out question eligible for reuse. *)
        let stop reason =
          let outcome = Events.Stopped_after_approval (source, reason) in
          Eio.Cancel.protect (fun () ->
            record outcome;
            publish (Events.Tool_approval_settled { tool_call_id; approval_id; outcome }))
        in
        let recheck () =
          Eio.Fiber.check ();
          match current ~tool_name:request.tool_name with
          | Error decision -> decision
          | Ok () when not (can_review reviewer) -> Agent_core.Hooks.Denied
          | Ok () -> Eio.Fiber.check (); Agent_core.Hooks.Approved
        in
        release_approved source ~recheck ~close ~stop
    in
    let decide (request : Agent_core.Hooks.tool_approval_request) =
      match current ~tool_name:request.tool_name with
      | Error decision -> decision
      | Ok () ->
        match check ~identity_tool_index:index ~tool_name:request.tool_name ~input:request.input with
        | Outside.Reject _ -> Agent_core.Hooks.Denied
        | Outside.Ask review when not (matches_origin review) -> Agent_core.Hooks.Denied
        | Outside.Ask review ->
          (* Policy or the wait setting may have changed since the hook.
             Use one reading for both the handoff and the registry. *)
          let wait = timeout_sec () in
          if queue review wait then
            (match outside with
             | None -> Agent_core.Hooks.Denied
             | Some (_, on_review) ->
               match on_review ~live:None review with
               | Agent_core.Hooks.Continue -> Agent_core.Hooks.Approved
               | Block _ | AdjustParams _ | ElicitInput _ | ElicitToolApproval _
               | HookFailed _ | Nudge _ -> Agent_core.Hooks.Denied)
          else
            ask ~wait ?slack_owner_registration:(Outside.slack_owner_registration review)
              ~reviewer_check:(Outside.check_reviewer review) request (Some review)
        | Outside.Run ->
          match origin with
          | Non_slack -> ask ~wait:(timeout_sec ()) request None
          | Slack { authorize; _ } ->
            match Writer.slack_owner_registration (read_facts ()) ~keeper:keeper_name with
            | None -> Agent_core.Hooks.Denied
            | Some registration ->
              ask ~wait:(timeout_sec ()) ~slack_owner_registration:registration
                ~reviewer_check:(check_owner ~registration ~authorize) request None
    in
    (* Record the final decision once, after any release checks. An exception
       or a cancelled wait has no returned decision. Never copy request data
       or the reviewer's explanation into the shared counts. *)
    fun (request : Agent_core.Hooks.tool_approval_request) ->
      let outcome = decide request in
      let record reason_code =
        Keeper_keepalive_signal.record_tool_skipped
          ~base_path ~keeper_name:(Some keeper_name) ~tool_name:request.tool_name ~reason_code
      in
      (match outcome with
       | Agent_core.Hooks.Approved -> ()
       | Agent_core.Hooks.Denied -> record "denied"
       | Agent_core.Hooks.Timed_out -> record "timed_out");
      outcome
  in
  let identity_tool_index = Keeper_identity_tool_index.empty in
  let before_review ~tool_name =
    match current ~tool_name with
    | Ok () -> Ok ()
    | Error Agent_core.Hooks.Timed_out ->
      Error "Slack app verification timed out. The tool did not run."
    | Error (Approved | Denied) ->
      Error "This Slack request is no longer authorized. The tool did not run."
  in
  let for_session parent turn ~identity_tool_index ~on_review =
    let tool_approval = callback (Some (turn, on_review)) ~index:identity_tool_index in
    let pre_tool_use ~identity_tool_index event =
      let ordinary () = parent.pre_tool_use ~identity_tool_index event in
      match event with
      | Agent_core.Hooks.PreToolUse { tool_name; input; _ } ->
        let verify () = before_review ~tool_name in
        (match Outside.check ~before_review:verify turn ~identity_tool_index ~tool_name ~input with
         | Outside.Run -> ordinary ()
         | Outside.Reject reason -> Agent_core.Hooks.Block reason
         | Outside.Ask review ->
           let prompt () : Agent_core.Hooks.tool_approval_prompt =
             { question = Policy.question_for ~redact_text ~tool_name ~input:(Outside.shown review)
             ; because = Outside.because review }
           in
           match Outside.answerer review with
           | Outside_text_laws.Asks_judge when Outside.is_every_call review ->
             on_review ~live:None review
           | Asks_judge ->
             (* A separate ordinary question still takes precedence. *)
             (match ordinary () with
              | Continue -> on_review ~live:None review
              | (Block _ | AdjustParams _ | ElicitInput _ | ElicitToolApproval _
                | HookFailed _ | Nudge _) as held -> held)
           | Asks_person ->
             (match verify () with
              | Error why -> Agent_core.Hooks.Block why
              | Ok () when not (matches_origin review) ->
                Agent_core.Hooks.Block "The approval owner could not be verified. The tool did not run."
              | Ok () ->
                let live = if queue review (timeout_sec ()) then None else Some (prompt ()) in
                on_review ~live review)
           | No_question -> Agent_core.Hooks.ElicitToolApproval (prompt ()))
      | BeforeTurn _ | BeforeTurnParams _ | AfterTurn _ | AfterRestoredTurn _
      | PostToolUse _ | PostToolUseFailure _ | OnToolError _ | OnError _ | OnStop _ ->
        ordinary ()
    in
    { parent with pre_tool_use; tool_approval; identity_tool_index }
  in
  { for_session; pre_tool_use; tool_approval = callback None ~index:identity_tool_index
  ; identity_tool_index }
;;

let attach parent turn ~identity_tool_index ~on_review =
  parent.for_session parent turn ~identity_tool_index ~on_review
;;
