open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let operation_provenance id transcript_slot =
  let open Keeper_chat_delivery_identity in
  match Request_id.of_string id with
  | Ok id -> Some { delivery_key = Operation id; transcript_slot }
  | Error error -> Alcotest.fail error

let run_provenance id transcript_slot =
  let open Keeper_chat_delivery_identity in
  match Request_id.of_string id, Request_id.of_string "run-1" with
  | Ok operation_id, Ok continuation_id ->
    Some { delivery_key = Operation_native { operation_id; continuation_id }; transcript_slot }
  | Error error, _ | _, Error error -> Alcotest.fail error

let t0 = Clock.Mono.of_ns 1_000_000_000L

let t1 = Clock.Mono.of_ns 2_000_000_000L

let t2 = Clock.Mono.of_ns 3_000_000_000L

let key ?(ctrl = false) ?(alt = false) ?(shift = false) k :
    Keymap.Input.key_event =
  { key = k; mods = { ctrl; alt; shift } }

let char_key ?ctrl ?alt ?shift s = key ?ctrl ?alt ?shift (Keymap.Input.Char s)

let awaiting_coverage : Wire_verification.verification_coverage =
  { backlog_issue = None; awaiting_unresolved_total = Some 0;
    unreadable_total = Some 0; truncated = false }

let sample_keeper ?(health = Wire_keepers_roster.Keeper_healthy) name :
    Wire_keepers_roster.keeper_summary =
  {
    name;
    group = Some "core";
    company = "core";
    health;
    paused = false;
    keepalive_running = true;
    activation_mode = Wire_keepers_roster.Activation_autonomous;
    runtime = Wire_keepers_roster.Runs_on "rt-1";
    model_id = Some "claude-opus";
    current_task_id = None;
    context =
      Observed.known ~observed_at:t0
        (Wire_keepers_roster.Context_measured
           {
             ratio = Some 0.25;
             tokens = 50_000;
             window = Some 200_000;
             absolute_turn = Some 12;
             measured_at_unix = None;
           });
    total_turns = Observed.known ~observed_at:t0 12;
    last_turn_at_unix = Some 1_700_000_000.0;
    active_turn = None;
  }

let roster_of keepers : Wire_keepers_roster.keepers_roster =
  { keepers; unreadable = []; declared = [] }

let roster_reply ?(started_at = t0) ?extras result =
  Msg.Reply_keepers_roster { started_at; result = Result.map (fun roster -> roster, extras, Some "roster-owner") result }

let turns_reply ?(started_at = t0) result =
  Msg.Reply_keeper_turns { started_at; result = Result.map (fun rows -> rows, None) result }

let identified_workspace (m : Model.t) =
  let workspace : Wire_common.workspace_identity =
    { base_path = "/repo"; masc_root = "/repo/.masc"; instance_id = Some "inst-9";
      workspace_sha256 = Some "ws-sha" }
  in
  { m with server_identity =
      { m.server_identity with workspace = Some workspace; observer_instance_id = workspace.instance_id } }

let sample_health ?(instance = "inst-2") () : Wire_common.server_health =
  {
    ok = true;
    live = Some true;
    ready = Some true;
    phase = Some "ready";
    status = "ok";
    version = "0.77.1";
    binary_commit = Some "abc1234";
    uptime_display = Some "2h";
    uptime_sec = Some 7200.0;
    scope =
      Wire_common.Full_health
        {
          instance_id = Some instance;
          base_path = "/tmp/masc";
          masc_root = "/tmp/masc/.masc";
          workspace_sha256 = Some "sha-ws-2";
        };
    gc = None;
    active_keepers = Some 1;
    auth_methods = Rbac.default_auth_methods;
  }

let sample_ask ?(id = "ask-1") ?(keeper = "alpha") () : Wire_approvals.ask_row =
  {
    ask_id = id;
    keeper;
    asked_at = 100.0;
    context = Some "Choose deployment lane";
    questions =
      [
        {
          question_id = "q1";
          header = "Lane";
          prompt = "Which lane?";
          mode = Wire_approvals.Ask_single;
          allow_free_text = false;
          free_text_hint = None;
          choices =
            [
              { choice_id = "c1"; label = "Fast"; description = None };
              { choice_id = "c2"; label = "Safe"; description = None };
            ];
        };
      ];
    resolution = Wire_approvals.Ask_open;
    viewer_can_answer = true;
  }

let sample_tool_approval ?(id = "ap-1") ?(keeper = "alpha") () :
    Wire_approvals.held_tool_approval =
  {
    approval_id = id;
    tool_call_id = "tc-1";
    keeper;
    tool = "bash";
    args_preview = "rm -rf /tmp/scratch";
    question = "Allow bash?";
    because = None;
    asked_at = 90.0;
    timeout_sec = Some 300.0;
    viewer_can_answer = true;
  }

let sample_goal ?(id = "g-1") ?(phase = Wire_goals.Awaiting_confirmation) () :
    Wire_goals.goal =
  {
    id;
    node_id = "node-" ^ id;
    title = "Ship M2 Store";
    phase;
    priority = 1;
    due_date = None;
    measure = "All Alcotests pass";
    procedure = "Run dune exec";
    criterion_revision = Some "rev-1";
    measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
    criterion_verdict = Wire_goals.Criterion_valid;
    last_review_note = None;
    last_review_at = None;
    proof = Wire_goals.Proof_idle;
    created_at = None;
    updated_at = None;
    linked_task_count = Observed.known ~observed_at:t0 2;
  }

let has_get_health cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_health; _ } -> true
      | _ -> false)
    cmds

let has_sync_streams cmds =
  List.exists
    (function
      | Cmd.Sync_streams _ -> true
      | Cmd.Http_get _
      | Cmd.Http_post _
      | Cmd.Http_put _ | Cmd.Http_delete _
      | Cmd.Http_post_stream _
      | Cmd.Open_keeper_gift_windows _
      | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
      | Cmd.Voice_cmd _
      | Cmd.Copy_clipboard _
      | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
      | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
      | Cmd.Start_local_server
      | Cmd.Restart_tui
      | Cmd.Quit _ ->
          false)
    cmds

(* --- Comprehensive Arrow Navigation, Display Order & Symmetric Scroll Regression Suite --- *)

let grouped_keeper ?(health = Wire_keepers_roster.Keeper_healthy) ~group name :
    Wire_keepers_roster.keeper_summary =
  {
    (sample_keeper ~health name) with
    group = Some group;
    company = group;
  }

let chat_row ~id ~role ?provenance content : Wire_chat_history.chat_message =
  {
    id;
    role;
    content;
    ts_unix = 1_700_000_000.0;
    turn_ref = None;
    model_used = None;
    tool_call_id = None;
    tool_call_name = None;
    execution_id = None;
    provenance;
    failure_kind = None;
    thinking = None;
    retained_images = [];
    tool_meta = None;
    trace_tools = [];
  }

let history_reply ~keeper messages (m : Model.t) =
  Update.step ~now:t1 m
    (Msg.Http_reply
       {
         epoch = m.epoch;
         reply =
           Msg.Reply_chat_history
             {
               keeper;
               result = Ok { messages; has_more = false; next_cursor = None };
             };
       })

let in_alpha_chat (m : Model.t) =
  {
    m with
    fleet =
      m.fleet
      |> Fleet_roster.select_keeper "alpha"
      |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
    nav =
      {
        m.nav with
        workspace = Nav.Keepers;
        zoomed = true;
      };
  }

(* Each backlog notice sends the next verification generation, and the reply
   guard drops older generations' answers. The newer generation takes the slot,
   so its answer does not inherit the notice on a read whose answer is
   dropped. *)
(* An empty page of [Query.verificationRequests]. *)
let empty_verification_page ~awaiting_unresolved_total =
  `Assoc
    [ ( "data",
        `Assoc
          [ ( "verificationRequests",
              `Assoc
                [ ("truncated", `Bool false);
                  ("requests", `List []);
                  ("backlogError", `Null);
                  ("backlogRecovery", `Null);
                  ("awaitingUnresolvedTotal", `Int awaiting_unresolved_total);
                  ("unreadableTotal", `Int 0) ] ) ] ) ]

let board_post id : Wire_board.board_post =
  {
    id;
    node_id = "node-" ^ id;
    title = "Title " ^ id;
    body = "body " ^ id ^ " https://example.com/" ^ id;
    author = "alpha-1";
    hearth = Some "ops";
    post_kind = Some Wire_board.Human_post;
    visibility = Some Wire_board.Vis_public;
    created_at_unix = 100.0;
    updated_at_unix = None;
    score = 1;
    comment_count = 0;
    author_karma = Observed.known ~observed_at:t0 10;
    line = None;
    extras = None;
    pinned = false;
    typed_media = [];
    attachments = [];
  }

let board_form_reply commands result =
  match commands with
  | [Cmd.Http_post { req = Cmd.Post_board_comment { post_id; modal_submission_id; _ }; _ }] ->
      let result = Result.map (fun () -> Wire_board_mutation.Published { id = "reply"; unresolved = [] }) result in
      Msg.Reply_board_comment { post_id; modal_submission_id; result }
  | [Cmd.Http_post { req = Cmd.Post_board_delete { post_id; node_id = _; modal_submission_id }; _ }] ->
      let result = Result.map (fun () -> Wire_board_mutation.Deleted) result in
      Msg.Reply_board_delete { post_id; modal_submission_id; result }
  | _ -> Alcotest.fail "expected one Board form POST"

let check_replaced_board_form ~now ~kind ~input (first : Model.t) first_commands =
  let step m msg = Update.step ~now m msg in
  let dismissed, _ = step first (Msg.Key_event (key Keymap.Input.Escape)) in
  Alcotest.(check bool) "the first submitted form can be dismissed" true
    (Option.is_none dismissed.inline_modal);
  let opened, _ = Nav_forms.open_inline_modal dismissed kind in
  let filled, _ = step opened (Msg.Paste_text input) in
  let replacement, replacement_commands = step filled (Msg.Key_event (key Keymap.Input.Enter)) in
  let deliver model commands result =
    fst (step model (Msg.Http_reply { epoch = first.epoch; reply = board_form_reply commands result }))
  in
  let error = Msg.Transport (Health.Other_io "delayed Board reply") in
  List.iter (fun first_result ->
    let next = deliver replacement first_commands first_result in
    Alcotest.(check bool) "an earlier reply keeps the replacement form and its input" true
      (match next.inline_modal, next.nav.overlay with
       | Some modal, Some (Nav.Inline_action visible) ->
           modal.submitting && Option.is_none modal.error
           && Nav.equal_inline_action_kind visible kind
           && String.equal (Modal_form.modal_active_field_value modal) input
       | _ -> false);
    let lost = deliver next replacement_commands (Error error) in
    Alcotest.(check bool) "an unknown result leaves the matching draft editable with a warning" true
      (match lost.inline_modal, lost.toast with
       | Some modal, Some toast ->
           not modal.submitting && Option.is_some modal.error && toast.level = Model.Toast_warning
           && String.equal (Modal_form.modal_active_field_value modal) input
       | _ -> false);
    let refused = Msg.Http_error { status = 422; body = "cannot submit"; api_error = None } in
    let failed = deliver next replacement_commands (Error refused) in
    Alcotest.(check bool) "a definite refusal unlocks the replacement with the server error" true
      (match failed.inline_modal with
       | Some modal -> not modal.submitting && modal.error = Some (Msg.http_error_detail refused)
       | None -> false);
    let succeeded = deliver next replacement_commands (Ok ()) in
    Alcotest.(check bool) "the replacement's own success closes it" true
      (Option.is_none succeeded.inline_modal && Option.is_none succeeded.nav.overlay))
    [Ok (); Error error]
