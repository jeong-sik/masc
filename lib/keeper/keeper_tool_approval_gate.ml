module Policy = Keeper_tool_approval_policy
module Registry = Keeper_tool_approval_registry
module Late = Keeper_late_approval
module Mode = Keeper_tool_approval_mode
module Outside = Keeper_outside_text

type t =
  { for_session :
      Keeper_outside_text.t -> identity_tool_index:Keeper_identity_tool_index.t ->
      Agent_core.Hooks.tool_approval_callback
  ; pre_tool_use : identity_tool_index:Keeper_identity_tool_index.t -> Agent_core.Hooks.hook
  ; tool_approval : Agent_core.Hooks.tool_approval_callback
  ; identity_tool_index : Keeper_identity_tool_index.t
  }

let create ~registry ~late_approvals ~publish ~redact_text ~clock ~base_path
    ~keeper_name ~timeout_sec =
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
  let callback outside ~index =
    let check ~identity_tool_index ~tool_name ~input =
      match outside with
      | None -> Outside.Run
      | Some turn -> Outside.check turn ~identity_tool_index ~tool_name ~input
    in
    let ask (request : Agent_core.Hooks.tool_approval_request) review =
      let scope = Option.map Outside.scope review in
      let check_reviewer = Option.map Outside.check_reviewer review in
      let authorized reviewer =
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
      (* The arguments as sent, so the operator can judge the call -- but
         redacted first: every other text on this bus was redacted by the
         stream bridge before publish, and the journal keeps what the bus
         carries, so a raw secret here would be a raw secret at rest. The
         listing of open waits shows an operator the same three texts, so the
         registry is given these and not the raw ones. *)
      let args = redact_text (Yojson.Safe.to_string request.input) in
      let question = redact_text request.prompt.question in
      let because =
        match review with
        | Some held -> redact_text (Outside.because held)
        | None -> redact_text request.prompt.because
      in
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
      let (decision, label), reviewer =
        (* A remembered late answer settles this call before anyone is asked:
           it is the answer to this exact call (same keeper, tool, and
           canonical-args fingerprint), given after the first wait timed out.
           One use consumes it, so the call after this one is asked about as
           usual. *)
        match
          (* The registry's wait runs on this same clock, so ages in the store
             are measured against the same clock family. *)
          Late.take_reviewed late_approvals ?scope ~now:(Eio.Time.now clock) ~base_path
            ~keeper_name ~tool_name:request.tool_name ~args:request.input ()
        with
        | Some (remembered, reviewer) when authorized reviewer ->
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
               | Registry.Deny -> Keeper_chat_events.Remembered_deny) ), reviewer
        | Some _ | None -> (
            let outcome, reviewer =
              try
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
            (match outcome with
            | Registry.Answered Registry.Approve ->
                (Agent_core.Hooks.Approved, Keeper_chat_events.Answered_approve)
            | Registry.Answered Registry.Deny ->
                (Agent_core.Hooks.Denied, Keeper_chat_events.Answered_deny)
            | Registry.Invalidated ->
                (Agent_core.Hooks.Denied, Keeper_chat_events.Cancelled)
            | Registry.Timed_out ->
                (Agent_core.Hooks.Timed_out, Keeper_chat_events.Timed_out)
            (* Two waits claimed one call id, so neither answer can be trusted to be
               about this call. Denying is the conservative reading: the call the
               operator saw is not provably the call about to run. *)
            | Registry.Displaced ->
              (Agent_core.Hooks.Denied, Keeper_chat_events.Displaced)), reviewer)
      in
      (* Publishing a remembered question and waiting for a live answer can
         both yield while the session or reviewer changes. *)
      let decision, label =
        match decision with
        | Agent_core.Hooks.Approved when not (authorized reviewer) ->
          Agent_core.Hooks.Denied, Keeper_chat_events.Cancelled
        | Approved | Denied | Timed_out -> decision, label
      in
      (* Sent on every path, including the ones where nobody answered, so a pane
         showing the prompt stops showing it. Protect from ambient cancellation
         so a cancellation racing with settlement cannot orphan the open prompt. *)
      Eio.Cancel.protect (fun () ->
        settle label);
      (* Settlement publishes the answer. Execution still requires current authority. *)
      match decision with
      | Agent_core.Hooks.Approved when not (authorized reviewer) -> Agent_core.Hooks.Denied
      | Approved | Denied | Timed_out -> decision
    in
    let tool_approval (request : Agent_core.Hooks.tool_approval_request) =
      match check ~identity_tool_index:index ~tool_name:request.tool_name ~input:request.input with
      | Outside.Run -> ask request None
      | Outside.Ask review -> ask request (Some review)
      | Outside.Reject _ -> Agent_core.Hooks.Denied
    in
    tool_approval
  in
  let for_session turn ~identity_tool_index = callback (Some turn) ~index:identity_tool_index in
  let identity_tool_index = Keeper_identity_tool_index.empty in
  { for_session; pre_tool_use; tool_approval = callback None ~index:identity_tool_index
  ; identity_tool_index }
;;

let attach parent turn ~identity_tool_index =
  let tool_approval = parent.for_session turn ~identity_tool_index in
  let pre_tool_use ~identity_tool_index event =
    match event with
    | Agent_core.Hooks.PreToolUse { tool_name; input; _ } ->
      (match Outside.check turn ~identity_tool_index ~tool_name ~input with
       | Outside.Run -> parent.pre_tool_use ~identity_tool_index event
       | Outside.Reject reason -> Agent_core.Hooks.Block reason
       | Outside.Ask review ->
         Agent_core.Hooks.ElicitToolApproval
           { question = Policy.question_for ~tool_name ~input
           ; because = Outside.because review
           })
    | BeforeTurn _ | BeforeTurnParams _ | AfterTurn _ | AfterRestoredTurn _
    | PostToolUse _ | PostToolUseFailure _ | OnToolError _ | OnError _ | OnStop _ ->
      parent.pre_tool_use ~identity_tool_index event
  in
  { parent with pre_tool_use; tool_approval; identity_tool_index }
;;
