module Policy = Keeper_tool_approval_policy
module Registry = Keeper_tool_approval_registry
module Late = Keeper_late_approval
module Mode = Keeper_tool_approval_mode

type t =
  { pre_tool_use : identity_tool_index:Keeper_identity_tool_index.t -> Agent_core.Hooks.hook
  ; tool_approval : Agent_core.Hooks.tool_approval_callback
  ; identity_tool_index : Keeper_identity_tool_index.t
  }

type origin =
  | Non_slack
  | Slack of { registration : string option; authorize : unit -> bool }

let origin_of_channel ~keeper_name (channel : Keeper_continuation_channel.t) =
  match channel with
  | Slack { registration; user_id; team_id; sender_team_id; direct_messages_team_id; _ } ->
    let authorize () =
      let { Slack_sender_access.decision; operator_keeper } =
        Slack_sender_access.decide_saved_presser
          (Runtime_account_access.keeper_access_environment ())
          ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id ~registration
      in
      let same_app =
        match Slack_apps.open_keeper_bot ~keeper_name with
        | None -> false
        | Some (bot, _) ->
          Slack_sender_access.same_workspace ~workspace:bot.team_id ~sender_team_id
            ~direct_messages_team_id ~team_id
      in
      Connector_laws.permit_delivery (Slack_sender_access.role decision) same_app
        (Approval_update operator_keeper)
    in
    Slack { registration; authorize }
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    Non_slack

let create ~origin ~registry ~late_approvals ~publish ~redact_text ~clock ~base_path
    ~keeper_name ~timeout_sec =
  let slack_registration, current =
    match origin with
    | Non_slack -> None, (fun () -> true)
    | Slack { registration = None; _ } -> None, (fun () -> false)
    | Slack { registration = Some registration; authorize } -> Some registration, authorize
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
                Agent_core.Hooks.ElicitToolApproval
                  { question = Policy.question_for ~tool_name ~input
                  ; because
                  }))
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
  let ask (request : Agent_core.Hooks.tool_approval_request) =
    let tool_call_id =
      Agent_core.Tool_contract.Invocation.tool_use_id request.invocation
    in
    let approval_id = Random_id.uuid_v7 () in
    (* The arguments as sent, so the operator can judge the call -- but
       redacted first: every other text on this bus was redacted by the
       stream bridge before publish, and the journal keeps what the bus
       carries, so a raw secret here would be a raw secret at rest. The
       listing of open waits shows an operator the same three texts, so the
       registry is given these and not the raw ones. *)
    let args = redact_text (Yojson.Safe.to_string request.input) in
    let question = redact_text request.prompt.question in
    let because = redact_text request.prompt.because in
    let requested =
      Keeper_chat_events.Tool_approval_requested
         { tool_call_id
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
    let settle outcome =
      publish (Keeper_chat_events.Tool_approval_settled { tool_call_id; approval_id; outcome });
      Option.iter (fun issued -> observe ~asked_at:issued ~at:(Eio.Time.now clock) outcome) !asked_at
    in
    let decision, label =
      (* A remembered late answer settles this call before anyone is asked:
         it is the answer to this exact call (same keeper, tool, and
         canonical-args fingerprint), given after the first wait timed out.
         One use consumes it, so the call after this one is asked about as
         usual. *)
      match
        (* The registry's wait runs on this same clock, so ages in the store
           are measured against the same clock family. *)
        Late.take late_approvals ~now:(Eio.Time.now clock) ?slack_registration ~base_path
          ~keeper_name ~tool_name:request.tool_name ~args:request.input ()
      with
      | Some remembered ->
          (* [take] has already spent the decision. Publishing can fail, but
             that never restores it or acknowledges an uncertain consume.
             A journaled Deliver records intent, not tool-effect completion. *)
          (try publish_request () with
           | Eio.Cancel.Cancelled _ as exn ->
             let backtrace = Printexc.get_raw_backtrace () in
             Eio.Cancel.protect (fun () ->
               settle Keeper_chat_events.Cancelled);
             Printexc.raise_with_backtrace exn backtrace
           | exn ->
             let backtrace = Printexc.get_raw_backtrace () in
             Eio.Cancel.protect (fun () ->
               settle Keeper_chat_events.Failed);
             Printexc.raise_with_backtrace exn backtrace);
          ( (match remembered with
             | Registry.Approve -> Agent_core.Hooks.Approved
             | Registry.Deny -> Agent_core.Hooks.Denied)
          , (* Set apart from a live answer on the stream, so a reader can
               tell "the operator just answered" from "the operator already
               answered this call". *)
            (match remembered with
             | Registry.Approve -> Keeper_chat_events.Remembered_approve
             | Registry.Deny -> Keeper_chat_events.Remembered_deny) )
      | None -> (
          let outcome =
            try
              Registry.await ~base_path
                ~on_timed_out:(fun () ->
                  (* Timing out blocks this call, not the turn: Agent Core turns
                     [Hooks.Timed_out] into a blocked tool result carrying
                     "Tool execution approval timed out" and reports
                     [Continue_after_batch], so the Keeper reads that result and
                     carries on. Recording the expired ask inside [on_timed_out]
                     keeps any racing [settle] waiting until the ask is durable
                     so a late answer is never discarded. *)
                  Late.note_timed_out late_approvals ~now:(Eio.Time.now clock) ?slack_registration
                    ~base_path ~keeper_name ~tool_call_id ~approval_id
                    ~tool_name:request.tool_name ~args:request.input ())
                registry ?timeout_sec ~clock
                ~on_registered:publish_request
                ~keeper_name ~tool_call_id ~approval_id
                ~tool_name:request.tool_name
                ~args ~question ~because
            with
            | Eio.Cancel.Cancelled _ as exn ->
              let backtrace = Printexc.get_raw_backtrace () in
              if Option.is_some !asked_at then
                Eio.Cancel.protect (fun () ->
                  settle Keeper_chat_events.Cancelled);
              Printexc.raise_with_backtrace exn backtrace
            | exn ->
              let backtrace = Printexc.get_raw_backtrace () in
              if Option.is_some !asked_at then
                Eio.Cancel.protect (fun () ->
                  settle Keeper_chat_events.Failed);
              Printexc.raise_with_backtrace exn backtrace
          in
          match outcome with
          | Registry.Answered Registry.Approve ->
              (Agent_core.Hooks.Approved, Keeper_chat_events.Answered_approve)
          | Registry.Answered Registry.Deny ->
              (Agent_core.Hooks.Denied, Keeper_chat_events.Answered_deny)
          | Registry.Timed_out ->
              (Agent_core.Hooks.Timed_out, Keeper_chat_events.Timed_out)
          (* Two waits claimed one call id, so neither answer can be trusted to be
             about this call. Denying is the conservative reading: the call the
             operator saw is not provably the call about to run. *)
          | Registry.Displaced ->
            (Agent_core.Hooks.Denied, Keeper_chat_events.Displaced))
    in
    (* Both the journal and a live waiter can yield. An approval whose
       authority ended while we waited is spent, never restored. *)
    (* Sent on every path, including the ones where nobody answered, so a pane
       showing the prompt stops showing it. Protect from ambient cancellation
       so a cancellation racing with settlement cannot orphan the open prompt. *)
    let decision =
      Eio.Cancel.protect (fun () ->
        match decision with
        | Agent_core.Hooks.Approved when not (current ()) ->
          settle Keeper_chat_events.Cancelled;
          Agent_core.Hooks.Denied
        | Approved | Denied | Timed_out -> settle label; decision)
    in
    (* Publishing the settlement may itself yield. Check outside the
       registry and journal locks, immediately before returning to the tool. *)
    match decision with
    | Agent_core.Hooks.Approved when not (current ()) -> Agent_core.Hooks.Denied
    | Approved | Denied | Timed_out -> decision
  in
  let tool_approval request =
    if current () then ask request else Agent_core.Hooks.Denied
  in
  { pre_tool_use; tool_approval;
    identity_tool_index = Keeper_identity_tool_index.empty }
