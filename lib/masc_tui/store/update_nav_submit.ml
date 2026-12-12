[@@@ocaml.warning "+44"]

open Masc_tui_core
open Masc_tui_protocol
open Update_nav

let discord_reply_held_back (held : Discord_reply_store.held_back) =
  let file_label = Wire_attachment.format_chip in
  match held with
  | Discord_reply_store.Not_composable ->
      Say.make ~ko:"앞선 답장의 결과를 먼저 확인하세요"
        ~en:"Check the earlier reply first"
  | Discord_reply_store.Upload_running ->
      Say.make ~ko:"업로드 중인 파일이 있어 아직 보낼 수 없습니다"
        ~en:"A file is still uploading"
  | Discord_reply_store.Upload_broken ->
      Say.make ~ko:"업로드에 실패한 파일이 있습니다. [Ctrl+D]로 뺀 뒤 보내세요"
        ~en:"A file failed to upload. Take it off with [Ctrl+D]"
  | Discord_reply_store.Unsendable error -> (
      match error with
      | Wire_discord_reply.Empty_reply ->
          Say.make ~ko:"답장 내용을 입력하세요" ~en:"Enter a reply"
      | Wire_discord_reply.Too_many_files ->
          let limit = Wire_discord_reply.max_files in
          Say.make
            ~ko:(Printf.sprintf "답장 하나에는 파일을 %d개까지 보냅니다" limit)
            ~en:(Printf.sprintf "One reply carries at most %d files" limit)
      | Wire_discord_reply.Repeated_file file ->
          Say.make
            ~ko:("같은 파일이 두 번 들어 있습니다: " ^ file_label file)
            ~en:("The same file is attached twice: " ^ file_label file)
      | Wire_discord_reply.Voice_needs_one_file ->
          Say.make ~ko:"음성 메시지는 음성 파일 1개로 보냅니다"
            ~en:"A voice message takes exactly one sound file"
      | Wire_discord_reply.Voice_carries_no_text ->
          Say.make ~ko:"음성 메시지에는 글을 함께 보낼 수 없습니다"
            ~en:"A voice message carries no text"
      | Wire_discord_reply.Voice_needs_audio file ->
          Say.make
            ~ko:
              ("음성 메시지는 MP3·WAV·OGG·MP4·WebM 음성만 보냅니다: "
              ^ file_label file)
            ~en:
              ("A voice message takes MP3, WAV, OGG, MP4 or WebM audio: "
              ^ file_label file))

(* The Schedule form's operator text. A delay is a whole count and one unit,
   [90s], [10m], [2h] or [1d]; anything else is refused rather than read as
   a guess. *)
let seconds_per_delay_unit = function
  | 's' -> Some 1
  | 'm' -> Some 60
  | 'h' -> Some 3600
  | 'd' -> Some 86400
  | _ -> None

let parse_schedule_delay raw =
  let text = String.lowercase_ascii (String.trim raw) in
  let len = String.length text in
  let refused =
    Error
      (Printf.sprintf "\"%s\" is not a delay such as 90s, 10m, 2h or 1d" raw)
  in
  if len < 2 then refused
  else
    let digits = String.sub text 0 (len - 1) in
    let count =
      if String.for_all (fun c -> c >= '0' && c <= '9') digits then
        int_of_string_opt digits
      else None
    in
    match (count, seconds_per_delay_unit text.[len - 1]) with
    | Some n, Some unit_sec when n >= 1 && n <= max_int / unit_sec ->
        Ok (n * unit_sec)
    | Some _, Some _ | Some _, None | None, Some _ | None, None -> refused

let parse_schedule_repeat raw =
  let words =
    String.split_on_char ' ' (String.lowercase_ascii (String.trim raw))
    |> List.filter (fun w -> not (String.equal w ""))
  in
  match words with
  | [ "once" ] -> Ok Wire_work.Repeat_once
  | [ "every"; delay ] ->
      Result.map
        (fun interval_sec -> Wire_work.Repeat_every { interval_sec })
        (parse_schedule_delay delay)
  | _ ->
      Error
        (Printf.sprintf "\"%s\" is not a repeat such as once or every 1h"
           raw)

let parse_bind_target ~id modal =
  match Model.connector_form_names_scope modal with
  | Some Wire_runtime.Channel_names -> Ok (Wire_runtime.Channel_target id)
  | Some Wire_runtime.Server_names -> Ok (Wire_runtime.Server_target id)
  | Some Wire_runtime.Person_names | None ->
      let raw = Model.modal_field_value ~key:"kind" modal in
      if String.equal (String.lowercase_ascii raw) "server" then
        Error (Say.make ~ko:"서버 전체 연결은 Discord에서 지원합니다."
                 ~en:"Server binding is available for Discord.")
      else
        Error
          (Say.make
             ~ko:(Printf.sprintf "대상 종류 \"%s\" 를 읽을 수 없습니다. channel 또는 server" raw)
             ~en:(Printf.sprintf "\"%s\" is not a target kind: use channel or server" raw))

let parse_bind_unmentioned raw =
  match String.lowercase_ascii (String.trim raw) with
  | "" -> Ok None
  | "wake" -> Ok (Some Wire_runtime.Unmentioned_wake)
  | "passive" -> Ok (Some Wire_runtime.Unmentioned_passive)
  | "ignore" -> Ok (Some Wire_runtime.Unmentioned_ignore)
  | _ ->
      Error
        (Say.make
           ~ko:(Printf.sprintf "안 부른 글 설정 \"%s\" 를 읽을 수 없습니다. passive, wake 또는 ignore" raw)
           ~en:(Printf.sprintf "\"%s\" is not an unmentioned setting: use passive, wake or ignore" raw))

let submit_inline_modal ~now (m : Model.t) =
  match m.inline_modal with
  | None -> (m, [])
  | Some modal when modal.submitting || Option.is_some modal.note_prefill_id -> (m, [])
  | Some modal -> (
      match Rbac_policy.decide_inline_action m.auth_session modal.kind with
      | Rbac.Denied reason ->
          let nav = { m.nav with overlay = None; return_overlay = None } in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Rbac.deny_reason_say reason) { m with nav; inline_modal = None }
          , [] )
      | Rbac.Allowed ->
      let missing_required =
        List.find_opt
          (fun (f : Model.modal_form_field) ->
            f.required && String.equal (String.trim f.value) "")
          modal.fields
      in
      match missing_required with
      | Some fld ->
          let err =
            Printf.sprintf "%s is required" (Say.resolve m.lang fld.label)
          in
          ({ m with inline_modal = Some { modal with error = Some err } }, [])
      | None -> (
          let mark_submitting (m_in : Model.t) =
            {
              m_in with
              inline_modal = Some { modal with submitting = true; error = None };
            }
          in
          (* Mutations whose replies route through Reply_work_mutation,
             Reply_wiki_put, Reply_memory_act, or Reply_fusion_launch emit
             toasts in Update_http without clearing inline_modal, so close the
             modal immediately with an honest in-flight toast to prevent hang. *)
          let close_with_inflight_toast ~msg (m_in : Model.t) =
            let nav =
              {
                m_in.nav with
                overlay = m_in.nav.return_overlay;
                return_overlay = None;
                filter_focused = false;
              }
            in
            { m_in with nav; inline_modal = None }
            |> Model.with_toast ~now ~level:Model.Toast_info msg
          in
          let skill_write_reference reference =
            match Runtime_store.skill_mutation_target ~reference m.runtime with
            | Some (Runtime_store.Loaded_skill { access = Wire_runtime.Skill_read_write; reference_json; _ }
                   | Catalog_skill reference_json) -> Some reference_json
            | Some (Loaded_skill { access = Skill_read_only; _ }) | None -> None
          in
          let set_modal_error err =
            ({ m with inline_modal = Some { modal with error = Some err } }, [])
          in
          match modal.kind with
          | Nav.Btw_query ->
              let prompt = Model.modal_field_value ~key:"prompt" modal in
              start_btw_query ~now ~prompt m
          | Nav.Gate_reject id ->
              let reason = Model.modal_field_value ~key:"reason" modal in
              let attention =
                Attention.mark_in_flight ~id:("gate:" ^ id) m.attention
                |> Attention.advance_past_in_flight
                     ~query:
                       (active_attention_query
                          { m with nav = { m.nav with overlay = None } })
              in
              ( close_with_inflight_toast
                  ~msg:
                    (Say.make
                       ~ko:("게이트 거절 전송 중: " ^ id)
                       ~en:("Submitting gate rejection: " ^ id))
                  { m with attention }
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Post_gate_resolution
                          { id; approved = false; reason = Some reason };
                    };
                ] )
          | Nav.Verification_reject verification_id -> (
              let reason = Model.modal_field_value ~key:"reason" modal in
              let notes_raw = Model.modal_field_value ~key:"notes" modal in
              let notes =
                if String.equal notes_raw "" then None else Some notes_raw
              in
              match
                List.find_opt
                  (fun (v : Wire_work.verification_request) ->
                    String.equal v.request_id verification_id)
                  (Work_store.verifications_list m.work)
              with
              | None ->
                  set_modal_error
                    (Printf.sprintf "Verification request %s not found"
                       verification_id)
              | Some v -> (
                  match check_verification_verdict_precondition m v with
                  | Error reason -> set_modal_error (Say.resolve m.lang reason)
                  | Ok () ->
                      ( close_with_inflight_toast
                          ~msg:
                            (Say.make
                               ~ko:("검증 거절 전송 중: " ^ v.task_title)
                               ~en:("Submitting verification rejection: " ^ v.task_title))
                          m
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_verification_verdict
                                  {
                                    task_id = v.task_id;
                                    verification_id;
                                    verdict = Wire_work.Verdict_reject { reason };
                                    notes;
                                  };
                            };
                        ] )))
          | Nav.Harness_overrule notes_hash -> (
              let verdict_raw =
                String.lowercase_ascii
                  (Model.modal_field_value ~key:"verdict" modal)
              in
              let reason = Model.modal_field_value ~key:"reason" modal in
              if not (Wire_work.is_valid_notes_hash notes_hash) then
                set_modal_error
                  "notes_hash must be 64 lowercase hex characters"
              else
                match verdict_raw with
                | "approve" | "reject" ->
                    let verdict =
                      if String.equal verdict_raw "reject" then `Reject
                      else `Approve
                    in
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_harness_overrule
                                { notes_hash; verdict; reason };
                          };
                      ] )
                | _ ->
                    set_modal_error "Verdict must be 'approve' or 'reject'")
          | Nav.Task_cancel task_id -> (
              let reason_raw = Model.modal_field_value ~key:"reason" modal in
              let reason =
                if String.equal reason_raw "" then None else Some reason_raw
              in
              match expected_workspace_of m with
              | None ->
                  set_modal_error
                    "Server workspace identity must be loaded before \
                     cancelling a task"
              | Some expected_workspace ->
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_task_cancel
                              { task_id; reason; expected_workspace };
                        };
                    ] ))
          | Nav.Goal_drop goal_id -> (
              let note = Model.modal_field_value ~key:"note" modal in
              match expected_workspace_of m with
              | None ->
                  set_modal_error
                    "Server workspace identity must be loaded before \
                     dropping a goal"
              | Some expected_workspace ->
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_goal_transition
                              {
                                goal_id;
                                action = Wire_work.Drop;
                                note = Some note;
                                expected_workspace;
                              };
                        };
                    ] ))
          | Nav.Schedule_form -> (
              let keeper_name = Model.modal_field_value ~key:"keeper" modal in
              let message = Model.modal_field_value ~key:"prompt" modal in
              match
                ( parse_schedule_repeat
                    (Model.modal_field_value ~key:"recurrence" modal),
                  parse_schedule_delay
                    (Model.modal_field_value ~key:"first_run_in" modal) )
              with
              | Error err, (Ok _ | Error _) | Ok _, Error err ->
                  set_modal_error err
              | Ok repeat, Ok first_due_in_sec ->
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_schedule_create
                              { keeper_name; message; first_due_in_sec; repeat };
                        };
                    ] ))
          | Nav.Connector_form -> (
              let connector = Model.modal_field_value ~key:"connector" modal in
              let target_id = Model.modal_field_value ~key:"channel" modal in
              let keeper_name = Model.modal_field_value ~key:"keeper" modal in
              match
                ( parse_bind_target ~id:target_id modal,
                  parse_bind_unmentioned
                    (Model.modal_field_value ~key:"unmentioned" modal) )
              with
              | Error err, (Ok _ | Error _) | Ok _, Error err ->
                  set_modal_error (Say.resolve m.lang err)
              | Ok target, Ok requested_unmentioned ->
                  let requested_trigger =
                    match
                      String.trim (Model.modal_field_value ~key:"trigger" modal)
                    with
                    | "" -> None
                    | trigger -> Some trigger
                  in
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_connector_bind
                              {
                                connector;
                                target;
                                keeper_name;
                                stance =
                                  {
                                    Wire_runtime.requested_trigger;
                                    requested_unmentioned;
                                  };
                              };
                        };
                    ] ))
          | Nav.Board_comment { post_id; parent_id } ->
              let content = Model.modal_field_value ~key:"content" modal in
              let modal_submission_id, submitting = Model.modal_mark_submitting_with_id modal m in
              ( submitting
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Post_board_comment { post_id; content; parent_id; modal_submission_id };
                    };
                ] )
          | Nav.Repo_add_form ->
              let url = Model.modal_field_value ~key:"url" modal in
              let branch_raw = Model.modal_field_value ~key:"branch" modal in
              let branch =
                if String.equal branch_raw "" then None else Some branch_raw
              in
              ( mark_submitting m
              , [
                  Cmd.Http_post
                    { epoch = m.epoch; req = Cmd.Post_repo_add { url; branch } };
                ] )
          | Nav.Board_new_post ->
              if modal.board_attachments.pending_uploads <> [] then
                let notice =
                  Say.make
                    ~ko:"첨부 파일 업로드가 완료될 때까지 기다려주세요…"
                    ~en:"Waiting for attachment upload to finish..."
                in
                let m_blocked =
                  {
                    m with
                    inline_modal =
                      Some
                        { modal with error = Some (Say.resolve m.lang notice) };
                  }
                  |> Model.with_toast ~now ~level:Model.Toast_warning notice
                in
                (m_blocked, [])
              else
                let title = Model.modal_field_value ~key:"title" modal in
                let body = Model.modal_field_value ~key:"body" modal in
                let hearth_raw = Model.modal_field_value ~key:"hearth" modal in
                let hearth =
                  if String.equal hearth_raw "" then None else Some hearth_raw
                in
                let attachment_ids =
                  List.map
                    (fun (a : Wire_attachment.t) -> a.attachment_id)
                    modal.board_attachments.files
                in
                let modal_submission_id, submitting = Model.modal_mark_submitting_with_id modal m in
                ( submitting
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_board_create
                            { modal_submission_id; title; body; hearth; attachment_ids };
                      };
                  ] )
          | Nav.Board_goal_proposal -> (
              let title = Model.modal_field_value ~key:"proposal_title" modal in
              let measure =
                Model.modal_field_value ~key:"proposal_measure" modal
              in
              let proc =
                Model.modal_field_value ~key:"proposal_procedure" modal
              in
              let prio_raw =
                Model.modal_field_value ~key:"proposal_priority" modal
              in
              let prio_res =
                if String.equal prio_raw "" then Ok 2
                else
                  match int_of_string_opt prio_raw with
                  | Some p when p >= 1 && p <= 5 -> Ok p
                  | Some _ | None ->
                      Error "Priority must be an integer between 1 and 5"
              in
              match prio_res with
              | Error err -> set_modal_error err
              | Ok prio ->
                  let body =
                    if String.equal proc "" then
                      Printf.sprintf "Priority: P%d\nMeasure: %s" prio measure
                    else
                      Printf.sprintf
                        "Priority: P%d\nMeasure: %s\nProcedure: %s" prio measure
                        proc
                  in
                  let modal_submission_id, submitting = Model.modal_mark_submitting_with_id modal m in
                  ( submitting
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_board_create
                              {
                                modal_submission_id;
                                title = "[Goal Proposal] " ^ title;
                                body;
                                hearth = Some "goals";
                                attachment_ids = [];
                              };
                        };
                    ] ))
          | Nav.Goal_confirmation_proof -> (
              let goal_id =
                Model.modal_field_value ~key:"confirm_goal_id" modal
              in
              let criterion_revision =
                Model.modal_field_value ~key:"confirm_criterion_revision" modal
              in
              let request_id =
                Model.modal_field_value ~key:"confirm_request_id" modal
              in
              let verification_run_id =
                Model.modal_field_value ~key:"confirm_verification_run_id" modal
              in
              let expected_operator_id =
                Model.modal_field_value ~key:"confirm_operator_id" modal
              in
              match
                expected_workspace_of m, m.server_identity.observer_instance_id
              with
              | Some expected_workspace, Some inst_id
                when not (String.equal (String.trim inst_id) "") ->
                  let req : Wire_work.goal_confirmation_request =
                    {
                      goal_id;
                      criterion_revision;
                      request_id;
                      verification_run_id;
                      expected_workspace;
                      expected_operator_id;
                      expected_runtime_instance_id = String.trim inst_id;
                    }
                  in
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("목표 완료 확정 전송 중: " ^ goal_id)
                           ~en:("Submitting goal confirmation: " ^ goal_id))
                      m
                  , [
                      Cmd.Http_post
                        { epoch = m.epoch; req = Cmd.Post_goal_confirmation req };
                    ] )
              | _ ->
                  set_modal_error
                    "Server workspace and runtime instance identity must be \
                     loaded before confirming a goal")
          | Nav.Memory_act_form -> (
              let keeper =
                Model.modal_field_value ~key:"memory_keeper" modal
              in
              let act_raw =
                String.lowercase_ascii
                  (Model.modal_field_value ~key:"memory_act" modal)
              in
              let arg = Model.modal_field_value ~key:"memory_arg" modal in
              let parsed_act =
                match act_raw with
                | "resume" -> Ok Wire_knowledge.Act_resume
                | "adopt" ->
                    if String.equal arg "" then
                      Error "Observed value is required for adopt"
                    else Ok (Wire_knowledge.Act_adopt { observed = arg })
                | "restart_reading" ->
                    if String.equal arg "" then
                      Error "Observed value is required for restart_reading"
                    else
                      Ok
                        (Wire_knowledge.Act_restart_reading { observed = arg })
                | "skip_item" -> (
                    match String.rindex_opt arg ':' with
                    | None ->
                        Error "skip_item requires <turn_log>:<line> argument"
                    | Some idx -> (
                        let turn_log = String.trim (String.sub arg 0 idx) in
                        let line_s =
                          String.trim
                            (String.sub arg (idx + 1)
                               (String.length arg - idx - 1))
                        in
                        match int_of_string_opt line_s with
                        | Some line
                          when line >= 1 && not (String.equal turn_log "") ->
                            Ok (Wire_knowledge.Act_skip_item { turn_log; line })
                        | Some _ | None ->
                            Error
                              "skip_item requires <turn_log>:<positive_line>"))
                | "skip_line" -> (
                    match int_of_string_opt arg with
                    | Some offset when offset >= 0 ->
                        Ok (Wire_knowledge.Act_skip_line { offset })
                    | Some _ | None ->
                        Error "skip_line requires a non-negative byte offset")
                | _ ->
                    Error
                      "Unsupported act (use: resume | adopt | restart_reading \
                       | skip_item | skip_line)"
              in
              match parsed_act with
              | Error err -> set_modal_error err
              | Ok act ->
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("사서 기억 복구 전송 중: " ^ keeper)
                           ~en:("Submitting memory recovery act: " ^ keeper))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req = Cmd.Post_memory_act { keeper; act };
                        };
                    ] ))
          | Nav.Wiki_edit_form ->
              let slug = Model.modal_field_value ~key:"wiki_slug" modal in
              let title = Model.modal_field_value ~key:"wiki_title" modal in
              let summary = Model.modal_field_value ~key:"wiki_summary" modal in
              let body = Model.modal_field_value ~key:"wiki_body" modal in
              let note_raw = Model.modal_field_value ~key:"wiki_note" modal in
              let note =
                if String.equal note_raw "" then "TUI inline edit" else note_raw
              in
              (* The save names the revision the form opened on, not the
                 one the slot holds now: a page read again while the form is
                 open must not let the old text pass the server's check. A
                 slug typed over the base's creates a page, which the server
                 refuses if one exists. *)
              let expected_revision, expected_sha256, source, tags =
                match m.knowledge.wiki_edit_base with
                | Some base when String.equal base.slug slug ->
                    ( Some base.revision
                    , Some base.sha256
                    , base.source
                    , base.tags )
                | Some _ | None ->
                    (None, None, Wire_knowledge.Source_observation, [])
              in
              let request : Wire_knowledge.wiki_put_request =
                {
                  expected_revision;
                  expected_sha256;
                  title;
                  summary;
                  source;
                  tags;
                  body;
                  note;
                }
              in
              ( close_with_inflight_toast
                  ~msg:
                    (Say.make
                       ~ko:("위키 문서 저장 중: " ^ slug)
                       ~en:("Saving wiki page: " ^ slug))
                  {
                    m with
                    knowledge = Knowledge_store.end_wiki_edit m.knowledge;
                  }
              , [
                  Cmd.Http_put
                    {
                      epoch = m.epoch;
                      req = Cmd.Put_wiki_page { page = slug; request };
                    };
                ] )
          | Nav.Fusion_launch_form -> (
              let keeper =
                Model.modal_field_value ~key:"fusion_keeper" modal
              in
              let prompt =
                Model.modal_field_value ~key:"fusion_prompt" modal
              in
              let topo_raw =
                String.lowercase_ascii
                  (Model.modal_field_value ~key:"fusion_topology" modal)
              in
              let preset_raw =
                Model.modal_field_value ~key:"fusion_preset" modal
              in
              let topology_res =
                if String.equal topo_raw "" then Ok None
                else
                  match Wire_runtime.fusion_topology_of_string topo_raw with
                  | Some topo -> Ok (Some topo)
                  | None ->
                      Error
                        "Unknown topology (use: simple | refine | conditional \
                         | judge_of_judges | staged_judge_of_judges)"
              in
              match topology_res with
              | Error err -> set_modal_error err
              | Ok topology ->
                  let preset =
                    if String.equal preset_raw "" then None
                    else Some preset_raw
                  in
                  let request : Wire_runtime.fusion_launch_request =
                    { prompt; preset; topology; web_tools = false }
                  in
                  let runtime =
                    Runtime_store.set_fusion_submitting true m.runtime
                  in
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("퓨전 패널 실행 요청 중: " ^ keeper)
                           ~en:("Launching fusion run for " ^ keeper))
                      { m with runtime }
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req = Cmd.Post_fusion_launch { keeper; request };
                        };
                    ] ))
          | Nav.Runtime_assign_form -> (
              let keeper_raw =
                String.trim (Model.modal_field_value ~key:"assign_keeper" modal)
              in
              let runtime_raw =
                String.trim (Model.modal_field_value ~key:"assign_runtime_id" modal)
              in
              if String.equal keeper_raw "" || String.equal (String.lowercase_ascii keeper_raw) "default" then
                if String.equal runtime_raw "" then
                  set_modal_error "runtime_id is required when setting the default route"
                else
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("기본 런타임 변경 전송 중: " ^ runtime_raw)
                           ~en:("Updating default route: " ^ runtime_raw))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_runtime_default_route
                              { runtime_id = runtime_raw };
                        };
                    ] )
              else
                let runtime_id =
                  if String.equal runtime_raw "" then None else Some runtime_raw
                in
                let source_revision, previous_runtime_id =
                  match Observed.to_option m.runtime.runtime_config_raw with
                  | Some meta ->
                      ( Some meta.source_revision
                      , List.assoc_opt keeper_raw meta.assignments )
                  | None -> (None, None)
                in
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:
                           (Printf.sprintf "키퍼 런타임 배정 전송 중: %s -> %s"
                              keeper_raw
                              (Option.value runtime_id ~default:"(default)"))
                         ~en:
                           (Printf.sprintf "Assigning runtime for %s -> %s"
                              keeper_raw
                              (Option.value runtime_id ~default:"(default)")))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_runtime_assignment
                            {
                              keeper_name = keeper_raw;
                              runtime_id;
                              source_revision;
                              previous_runtime_id;
                            };
                      };
                  ] ))
          | Nav.Setup_account_key_form -> (
              let integration_id =
                String.trim
                  (Model.modal_field_value ~key:"setup_key_integration" modal)
              in
              let key =
                String.trim (Model.modal_field_value ~key:"setup_key_secret" modal)
              in
              match Observed.to_option m.runtime.runtime_config_raw with
              | None ->
                  set_modal_error
                    "Runtime config revision not loaded yet — press [r] to refresh"
              | Some meta ->
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("API 키 등록 요청 중: " ^ integration_id)
                           ~en:("Registering API key for " ^ integration_id))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_setup_account_key
                              {
                                integration_id;
                                key;
                                source_revision = meta.source_revision;
                                expected_scope_id = modal.setup_key_scope_id;
                              };
                        };
                    ] ))
          | Nav.Github_token_form keeper ->
              let token = Model.modal_field_value ~key:"token" modal in
              let hostname_raw = Model.modal_field_value ~key:"hostname" modal in
              let hostname =
                if String.equal hostname_raw "" then None else Some hostname_raw
              in
              (* Security: close modal immediately and never echo/log PAT. *)
              ( close_with_inflight_toast
                  ~msg:
                    (Say.make
                       ~ko:("GitHub PAT 저장 요청 전송 중: " ^ keeper)
                       ~en:("Submitting masked GitHub PAT for " ^ keeper))
                  m
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req = Cmd.Post_github_token { keeper; token; hostname };
                    };
                ] )
          | Nav.Code_finder_form ->
              let query = Model.modal_field_value ~key:"query" modal in
              let scope = m.infra.code.scope in
              let path =
                match code_fuzzy_matches ~query m with
                | first :: _ -> first
                | [] -> query
              in
              let infra =
                m.infra
                |> Infra_store.set_code_active_file (Some path)
                |> Infra_store.set_code_right_mode Infra_store.Code_file
              in
              let nav =
                {
                  m.nav with
                  overlay = None;
                  filter_focused = false;
                  pane_index = 1;
                }
              in
              ( { m with nav; infra; inline_modal = None }
              , [
                  Cmd.Http_get
                    {
                      epoch = m.epoch;
                      req = Cmd.Get_workspace_file { scope; path };
                    };
                ] )
          | Nav.Code_search_form ->
              let query = Model.modal_field_value ~key:"query" modal in
              let qlen = String.length query in
              if qlen < 2 || qlen > 200 then
                set_modal_error "Query must be between 2 and 200 bytes"
              else
                let scope = m.infra.code.scope in
                let infra =
                  Infra_store.set_code_right_mode
                    Infra_store.Code_search_results m.infra
                in
                let nav =
                  {
                    m.nav with
                    overlay = None;
                    filter_focused = false;
                    pane_index = 1;
                  }
                in
                ( { m with nav; infra; inline_modal = None }
                , [
                    Cmd.Http_get
                      {
                        epoch = m.epoch;
                        req = Cmd.Get_workspace_search { scope; query };
                      };
                  ] )
          | Nav.Runtime_lane_create -> (
              let raw_lane_id =
                String.trim (Model.modal_field_value ~key:"lane_id" modal)
              in
              let raw_kind =
                String.trim (Model.modal_field_value ~key:"lane_kind" modal)
              in
              let raw_candidates =
                Model.modal_field_value ~key:"lane_candidates" modal
              in
              let runtime_ids =
                Wire_runtime.parse_candidate_runtime_ids raw_candidates
              in
              match Wire_runtime.lane_kind_of_string raw_kind with
              | None ->
                  set_modal_error
                    "Lane kind must be 'failover' or 'exact_output'"
              | Some kind -> (
                  if runtime_ids = [] then
                    set_modal_error
                      "At least one candidate runtime ID is required"
                  else
                    match kind with
                    | Wire_runtime.Lane_failover ->
                        if not (Wire_runtime.is_named_routing_lane raw_lane_id)
                        then
                          set_modal_error
                            "Reserved route name: choose a failover lane ID (not default or exact/*)"
                        else
                          ( mark_submitting m
                          , [
                              Cmd.Http_post
                                {
                                  epoch = m.epoch;
                                  req =
                                    Cmd.Post_runtime_lane_create
                                      {
                                        lane_id = raw_lane_id;
                                        kind;
                                        runtime_ids;
                                      };
                                };
                            ] )
                    | Wire_runtime.Lane_exact_output ->
                        let bare_id =
                          match Wire_runtime.classify_routing_lane raw_lane_id with
                          | Wire_runtime.Route_exact bare -> bare
                          | Wire_runtime.Route_default
                          | Wire_runtime.Route_named _ ->
                              raw_lane_id
                        in
                        if not (Wire_runtime.is_known_exact_lane_id bare_id)
                        then
                          set_modal_error
                            ("Unknown exact-output lane ID (expected one of: "
                            ^ String.concat ", "
                                Wire_runtime.known_exact_lane_ids
                            ^ ")")
                        else
                          ( mark_submitting m
                          , [
                              Cmd.Http_post
                                {
                                  epoch = m.epoch;
                                  req =
                                    Cmd.Post_runtime_lane_create
                                      {
                                        lane_id = bare_id;
                                        kind;
                                        runtime_ids;
                                      };
                                };
                            ] )))
          | Nav.Runtime_lane_edit { lane_id; exact_output; opened_revision }
            -> (
              let raw_candidates =
                Model.modal_field_value ~key:"lane_candidates" modal
              in
              let runtime_ids =
                Wire_runtime.parse_candidate_runtime_ids raw_candidates
              in
              if runtime_ids = [] then
                set_modal_error "At least one candidate runtime ID is required"
              else
                let kind =
                  if exact_output then Wire_runtime.Lane_exact_output
                  else Wire_runtime.Lane_failover
                in
                let current_rev =
                  Option.map
                    (fun (meta : Wire_runtime.runtime_config_raw_meta) ->
                      meta.source_revision)
                    (Observed.to_option m.runtime.runtime_config_raw)
                in
                let submit expected_source_revision =
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_runtime_lane_update
                              {
                                lane_id;
                                kind;
                                runtime_ids;
                                expected_source_revision;
                              };
                        };
                    ] )
                in
                if exact_output then submit None
                else
                  match opened_revision, current_rev with
                  | _, None ->
                      let m_err, _ =
                        set_modal_error
                          "Runtime config revision not loaded yet — refreshing config revision"
                      in
                      ( m_err,
                        [ Cmd.Http_get
                            { epoch = m.epoch; req = Cmd.Get_runtime_config_raw } ] )
                  | _, Some cur when not (Wire_runtime.is_lowercase_sha256_hex cur) ->
                      set_modal_error
                        "Observed runtime config revision is invalid; press [r] to reload"
                  | Some original, Some current when String.equal original current ->
                      submit (Some original)
                  | _, Some _ ->
                      set_modal_error
                        "Runtime configuration revision is unavailable or changed while editing; close and reopen [e]")
          | Nav.Runtime_lane_delete { lane_id; opened_revision } -> (
              let confirm =
                String.trim (Model.modal_field_value ~key:"confirm_lane_id" modal)
              in
              if not (String.equal confirm lane_id) then
                set_modal_error
                  (Printf.sprintf "Type exact lane ID '%s' to confirm deletion"
                     lane_id)
              else
                let current_rev =
                  Option.map
                    (fun (meta : Wire_runtime.runtime_config_raw_meta) ->
                      meta.source_revision)
                    (Observed.to_option m.runtime.runtime_config_raw)
                in
                match current_rev with
                | None ->
                    let m_err, _ =
                      set_modal_error
                        "Runtime config revision not loaded yet — refreshing config revision"
                    in
                    ( m_err
                    , [
                        Cmd.Http_get
                          { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
                      ] )
                | Some cur when not (Wire_runtime.is_lowercase_sha256_hex cur)
                  ->
                    set_modal_error
                      "Observed runtime config revision is invalid; press [r] to reload"
                | Some cur -> (
                    match opened_revision with
                    | Some orig when not (String.equal orig cur) ->
                        set_modal_error
                          "Runtime configuration changed since delete dialog opened (CAS revision mismatch); close and retry"
                    | Some _ | None ->
                        ( mark_submitting m
                        , [
                            Cmd.Http_post
                              {
                                epoch = m.epoch;
                                req =
                                  Cmd.Post_runtime_lane_delete
                                    {
                                      lane_id;
                                      expected_source_revision = Some cur;
                                    };
                              };
                          ] )))
          | Nav.Task_create_form -> (
              let title =
                String.trim (Model.modal_field_value ~key:"task_title" modal)
              in
              let prio_raw =
                String.trim (Model.modal_field_value ~key:"task_priority" modal)
              in
              let goal_raw =
                String.trim (Model.modal_field_value ~key:"task_goal_id" modal)
              in
              let desc_raw =
                String.trim
                  (Model.modal_field_value ~key:"task_description" modal)
              in
              let prio_res =
                if String.equal prio_raw "" then Ok 3
                else
                  match int_of_string_opt prio_raw with
                  | Some p when p >= 1 && p <= 5 -> Ok p
                  | Some _ | None ->
                      Error "Priority must be an integer between 1 and 5"
              in
              match prio_res with
              | Error err -> set_modal_error err
              | Ok priority ->
                  let goal_id =
                    if String.equal goal_raw "" then None else Some goal_raw
                  in
                  let description =
                    if String.equal desc_raw "" then None else Some desc_raw
                  in
                  let expected_workspace = expected_workspace_of m in
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_task_create
                              {
                                title;
                                priority;
                                description;
                                goal_id;
                                expected_workspace;
                              };
                        };
                    ] ))
          | Nav.Task_transition_form { task_id } -> (
              let action_raw =
                String.trim (Model.modal_field_value ~key:"task_action" modal)
              in
              let notes_raw =
                String.trim (Model.modal_field_value ~key:"task_notes" modal)
              in
              match Wire_work.task_transition_action_of_string action_raw with
              | None ->
                  set_modal_error
                    "Action must be one of: claim, start, release, submit_for_verification"
              | Some action -> (
                  match action with
                  | Wire_work.Task_submit_for_verification
                    when String.equal notes_raw "" ->
                      set_modal_error
                        "Notes are required when submitting a task for verification"
                  | Wire_work.Task_claim
                  | Wire_work.Task_start
                  | Wire_work.Task_release
                  | Wire_work.Task_submit_for_verification ->
                      let notes =
                        if String.equal notes_raw "" then None
                        else Some notes_raw
                      in
                      let expected_workspace = expected_workspace_of m in
                      ( mark_submitting m
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_task_transition
                                  { task_id; action; notes; expected_workspace };
                            };
                        ] )))
          | Nav.Task_link_goal { task_id } -> (
              let goal_id =
                String.trim (Model.modal_field_value ~key:"link_goal_id" modal)
              in
              let assignable_res =
                match
                  List.find_opt
                    (fun (t : Wire_work.task) -> String.equal t.id task_id)
                    (Work_store.tasks m.work)
                with
                | Some tk -> (
                    match tk.status with
                    | Wire_work.Done _ | Wire_work.Cancelled _ ->
                        Error "Finished or cancelled tasks cannot be linked to a goal"
                    | Wire_work.Todo
                    | Wire_work.Claimed _
                    | Wire_work.InProgress _
                    | Wire_work.AwaitingVerification _ ->
                        Wire_work.check_goal_link_assignable tk)
                | None -> Ok ()
              in
              match assignable_res with
              | Error err -> set_modal_error err
              | Ok () -> (
                  match expected_workspace_of m with
                  | None ->
                      set_modal_error
                        "Server workspace identity must be loaded before linking a task to a goal"
                  | Some expected_workspace ->
                      ( mark_submitting m
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_task_link_goal
                                  { task_id; goal_id; expected_workspace };
                            };
                        ] )))
          | Nav.Goal_upsert_form id_opt -> (
              let title =
                String.trim (Model.modal_field_value ~key:"goal_title" modal)
              in
              let measure_kind =
                String.trim
                  (Model.modal_field_value ~key:"goal_measure_kind" modal)
              in
              let measure_spec =
                String.trim
                  (Model.modal_field_value ~key:"goal_measure_spec" modal)
              in
              let procedure =
                String.trim
                  (Model.modal_field_value ~key:"goal_procedure" modal)
              in
              let prio_raw =
                String.trim (Model.modal_field_value ~key:"goal_priority" modal)
              in
              let due_raw =
                String.trim (Model.modal_field_value ~key:"goal_due_date" modal)
              in
              if String.equal procedure "" then
                set_modal_error
                  "Procedure is required (non-blank observable verification steps)"
              else
                let measure_res =
                  match id_opt with
                  | Some _ when String.equal measure_spec "" ->
                      if String.equal measure_kind "" then Ok None
                      else
                        Error
                          "Enter a measure spec or clear measure kind to preserve stored measure"
                  | Some _ | None ->
                      let effective_kind =
                        if String.equal measure_kind "" then "done_when"
                        else measure_kind
                      in
                      Result.map Option.some
                        (Wire_work.parse_goal_measure_input
                           ~kind:effective_kind ~spec:measure_spec)
                in
                match measure_res with
                | Error err -> set_modal_error err
                | Ok measure -> (
                    let prio_res =
                      if String.equal prio_raw "" then Ok None
                      else
                        match int_of_string_opt prio_raw with
                        | Some p when p >= 1 && p <= 5 -> Ok (Some p)
                        | Some _ | None ->
                            Error "Priority must be an integer between 1 and 5"
                    in
                    match prio_res with
                    | Error err -> set_modal_error err
                    | Ok priority ->
                        let due_date =
                          if String.equal due_raw "" then None else Some due_raw
                        in
                        let expected_workspace = expected_workspace_of m in
                        ( mark_submitting m
                        , [
                            Cmd.Http_post
                              {
                                epoch = m.epoch;
                                req =
                                  Cmd.Post_goal_upsert
                                    {
                                      id = id_opt;
                                      title;
                                      measure;
                                      procedure;
                                      priority;
                                      due_date;
                                      expected_workspace;
                                    };
                              };
                          ] )))
          | Nav.Board_delete_post { post_id; _ } ->
              let confirm =
                String.trim
                  (Model.modal_field_value ~key:"confirm_post_delete" modal)
              in
              if
                not
                  (String.equal (String.lowercase_ascii confirm) "delete"
                  || String.equal confirm post_id)
              then
                set_modal_error
                  (Printf.sprintf
                     "Type 'delete' or exact post ID '%s' to confirm deletion"
                     post_id)
              else
                let modal_submission_id, submitting = Model.modal_mark_submitting_with_id modal m in
                ( submitting
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_board_delete { post_id; modal_submission_id };
                      };
                  ] )
          | Nav.Keeper_lifecycle_form { keeper } -> (
              let action_raw =
                String.lowercase_ascii
                  (String.trim
                     (Model.modal_field_value ~key:"lifecycle_action" modal))
              in
              let confirm =
                String.trim
                  (Model.modal_field_value ~key:"confirm_keeper" modal)
              in
              let ws_pair =
                Option.map
                  (fun (ws : Wire_work.expected_workspace) ->
                    (ws.base_path, ws.masc_root))
                  (expected_workspace_of m)
              in
              let op_res =
                match action_raw with
                | "boot" -> Ok (Wire_fleet.Keeper_boot, m)
                | "pause" -> Ok (Wire_fleet.Keeper_pause, m)
                | "resume" ->
                    let operator_operation_id, m1 =
                      Model.get_or_create_resume_op_id ~keeper m
                    in
                    Ok
                      (Wire_fleet.Keeper_resume { operator_operation_id }, m1)
                | "shutdown" ->
                    if String.equal confirm keeper then
                      Ok (Wire_fleet.Keeper_shutdown, m)
                    else
                      Error
                        (Printf.sprintf
                           "Type exact keeper name '%s' to confirm shutdown"
                           keeper)
                | "reset" ->
                    if String.equal confirm keeper then
                      Ok (Wire_fleet.Keeper_reset, m)
                    else
                      Error
                        (Printf.sprintf
                           "Type exact keeper name '%s' to confirm reset" keeper)
                | _ ->
                    Error
                      "Action must be one of: boot, pause, resume, shutdown, reset"
              in
              match op_res with
              | Error err -> set_modal_error err
              | Ok (op, m1) ->
                  let sub_id, m2 =
                    Model.modal_mark_submitting_with_id modal m1
                  in
                  let req_seq, m3 = Model.next_keeper_lifecycle_seq m2 in
                  ( m3
                  , [
                      Cmd.Http_post
                        {
                          epoch = m3.epoch;
                          req =
                            Cmd.Post_keeper_lifecycle
                              {
                                keeper;
                                op;
                                expected_workspace = ws_pair;
                                req_seq;
                                modal_submission_id = Some sub_id;
                              };
                        };
                    ] ))
          | Nav.Keeper_purge_confirm { keeper } -> (
              let confirm =
                String.trim
                  (Model.modal_field_value ~key:"confirm_purge_keeper" modal)
              in
              if not (String.equal confirm keeper) then
                set_modal_error
                  (Printf.sprintf
                     "Type exact keeper name '%s' to confirm permanent purge"
                     keeper)
              else
                match expected_workspace_of m with
                | None ->
                    set_modal_error
                      "Server workspace identity must be loaded before purging a keeper"
                | Some ws ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_purge
                                {
                                  keeper;
                                  expected_workspace =
                                    (ws.base_path, ws.masc_root);
                                };
                          };
                      ] ))
          | Nav.Addon_attach_form -> (
              let manifest_path =
                String.trim
                  (Model.modal_field_value ~key:"addon_manifest_path" modal)
              in
              let run_id =
                String.trim (Model.modal_field_value ~key:"addon_run_id" modal)
              in
              let binding_raw =
                String.trim
                  (Model.modal_field_value ~key:"addon_binding_json" modal)
              in
              let binding_res =
                match Yojson.Safe.from_string binding_raw with
                | `Assoc _ as obj -> Ok obj
                | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
                | `List _ ->
                    Error "Binding must be a JSON object (e.g. {})"
                | exception Yojson.Json_error msg ->
                    Error ("Invalid binding JSON: " ^ msg)
              in
              match binding_res with
              | Error err -> set_modal_error err
              | Ok binding ->
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_lane_addon_attach
                              { manifest_path; run_id; binding; from_modal = true };
                        };
                    ] ))
          | Nav.Addon_detach_confirm { instance_id; _ } ->
              let confirm =
                String.trim
                  (Model.modal_field_value ~key:"confirm_addon_detach" modal)
              in
              if
                not
                  (String.equal confirm instance_id)
              then
                set_modal_error
                  (Printf.sprintf
                     "Type exact instance ID '%s' to confirm"
                     instance_id)
              else
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_lane_addon_detach { instance_id };
                      };
                  ] )
          | Nav.Addon_invoke_action { instance_id; _ } -> (
              let action_name =
                String.trim
                  (Model.modal_field_value ~key:"addon_action_name" modal)
              in
              let payload_raw =
                String.trim
                  (Model.modal_field_value ~key:"addon_action_payload" modal)
              in
              let action_res =
                match Yojson.Safe.from_string payload_raw with
                | `Assoc fields ->
                    let fields =
                      if
                        String.equal action_name ""
                        || List.mem_assoc "action" fields
                      then fields
                      else ("action", `String action_name) :: fields
                    in
                    Ok (`Assoc fields)
                | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
                | `List _ ->
                    Error "Action payload must be a JSON object (e.g. {})"
                | exception Yojson.Json_error msg ->
                    Error ("Invalid action payload JSON: " ^ msg)
              in
              match action_res with
              | Error err -> set_modal_error err
              | Ok action ->
                  let request_id =
                    Printf.sprintf "tui-addon-act-%Ld" (Clock.Mono.to_ns now)
                  in
                  ( mark_submitting m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_lane_addon_action
                              {
                                instance_id;
                                expected_incarnation = instance_id;
                                request_id;
                                action;
                              };
                        };
                    ] ))
          | Nav.Setup_login_input_form { login_id } -> (
              (* The input goes to the route that started this login. *)
              match Runtime_store.setup_login_owner ~login_id m.runtime with
              | None ->
                  set_modal_error
                    "This login is no longer the latest one — start it again"
              | Some owner ->
              let trimmed =
                String.trim
                  (Model.modal_field_value ~key:"setup_login_input" modal)
              in
              let input =
                match String.lowercase_ascii trimmed with
                | "" | "key:enter" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_enter
                | "key:up" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_up
                | "key:down" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_down
                | "key:tab" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_tab
                | "key:eof" ->
                    Wire_runtime.Setup_login_key Wire_runtime.Login_key_eof
                | _ -> Wire_runtime.Setup_login_text trimmed
              in
              let m1 =
                {
                  m with
                  runtime =
                    Runtime_store.mark_setup_login_input_ready false m.runtime;
                }
              in
              ( mark_submitting m1
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req = Cmd.Post_setup_login_input { owner; login_id; input };
                    };
                ] ))
          | Nav.Keeper_control_confirm { keeper; action } -> (
              let typed = String.trim (Model.modal_field_value ~key:"confirm" modal) in
              if not (String.equal typed keeper) then
                set_modal_error
                  (Printf.sprintf "Confirmation mismatch: type %S exactly" keeper)
              else
                match action with
                | Nav.Keeper_act_shutdown ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_control_lifecycle
                                {
                                  keeper;
                                  action = `Shutdown;
                                  expected_workspace = None;
                                };
                          };
                      ] )
                | Nav.Keeper_act_reset ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_control_lifecycle
                                {
                                  keeper;
                                  action = `Reset;
                                  expected_workspace = None;
                                };
                          };
                      ] )
                | Nav.Keeper_act_apply_purge ->
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_checkpoints
                                { keeper; action = `Apply_purge };
                          };
                      ] )
                | Nav.Keeper_act_delete_history ->
                    let raw_ids =
                      Model.modal_field_value ~key:"snapshot_ids" modal
                    in
                    let snapshot_ids =
                      String.split_on_char ',' raw_ids
                      |> List.map String.trim
                      |> List.filter (fun s -> not (String.equal s ""))
                    in
                    if snapshot_ids = [] then
                      set_modal_error "At least one snapshot_id is required"
                    else
                      ( mark_submitting m
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_keeper_checkpoints
                                  { keeper; action = `Delete_history snapshot_ids };
                            };
                        ] ))
          | Nav.Keeper_clear_form keeper -> (
              let reason =
                String.trim (Model.modal_field_value ~key:"reason" modal)
              in
              let typed =
                String.trim (Model.modal_field_value ~key:"confirm" modal)
              in
              let pres_raw =
                String.lowercase_ascii
                  (String.trim
                     (Model.modal_field_value ~key:"preserve_system_prompt" modal))
              in
              if not (String.equal typed keeper) then
                set_modal_error
                  (Printf.sprintf "Confirmation mismatch: type %S exactly" keeper)
              else
                match pres_raw with
                | "true" | "false" ->
                    let preserve_system_prompt = String.equal pres_raw "true" in
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_keeper_clear
                                { keeper; reason; preserve_system_prompt };
                          };
                      ] )
                | _ ->
                    set_modal_error
                      "preserve_system_prompt must be 'true' or 'false'")
          | Nav.Discord_reply_form _ ->
              (match discord_reply_form m modal.kind with
               | Some (target, workspace) ->
                   let send (discord_replies, request) =
                     let inline_modal =
                       Some
                         { modal with
                           fields = []
                         ; active_field = 0
                         ; submitting = true
                         ; error = None
                         }
                     in
                     let nav = { m.nav with modal_edit_cursor = 0 } in
                     ({ m with discord_replies; inline_modal; nav },
                      [ Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_discord_reply { request; workspace } } ])
                   in
                   if Discord_reply_store.can_compose (discord_reply_attempt m modal.kind) then
                     let content =
                       Model.modal_field_raw_value
                         ~key:(Discord_reply_store.field_key Discord_reply_store.Content)
                         modal
                     in
                     (match
                        Discord_reply_store.delivery_of_value
                          (Model.modal_field_value
                             ~key:
                               (Discord_reply_store.field_key
                                  Discord_reply_store.Delivery)
                             modal)
                      with
                      | None ->
                          set_modal_error
                            (Say.resolve m.lang discord_reply_unknown_delivery)
                      | Some delivery ->
                          (match
                             Discord_reply_store.compose ~epoch:m.epoch ~workspace target
                               ~content ~delivery m.discord_replies
                           with
                           | Error held ->
                               set_modal_error
                                 (Say.resolve m.lang (discord_reply_held_back held))
                           | Ok composed -> send composed))
                   else
                     (match
                        Discord_reply_store.resume ~epoch:m.epoch ~workspace target
                          m.discord_replies
                      with
                      | Some resumed -> send resumed
                      | None -> (m, []))
               | None ->
                   set_modal_error
                     (Say.resolve m.lang
                        (Say.make ~ko:"워크스페이스 확인 후 다시 시도하세요"
                           ~en:"Retry after the workspace is identified")))
          | Nav.Keeper_operator_note_form keeper ->
              let text = String.trim (Model.modal_field_value ~key:"text" modal) in
              if String.length text > 4096 then
                set_modal_error "Operator note exceeds 4096-byte server cap"
              else
                let sub_id, submitting = Model.modal_mark_submitting_with_id modal m in
                post_keeper_operator_note ~keeper ~text ~modal_submission_id:(Some sub_id)
                  submitting
          | Nav.Tool_execute_form { tool_name; _ } -> (
              let tool_name =
                match tool_name with
                | Some name -> name
                | None -> Model.modal_field_value ~key:"tool_name" modal
              in
              let args_raw =
                String.trim (Model.modal_field_value ~key:"args_json" modal)
              in
              let args_str = if String.equal args_raw "" then "{}" else args_raw in
              if String.equal tool_name "" then
                set_modal_error "Tool name is required"
              else
                match Yojson.Safe.from_string args_str with
                | `Assoc _ as arguments ->
                    let runtime, rpc_id =
                      Runtime_store.next_mcp_rpc_id m.runtime
                    in
                    let req = Cmd.Post_mcp_tools_call { rpc_id; tool_name; arguments } in
                    let runtime =
                      {
                        runtime with
                        (* A new call: the previous call's result is not this one's. *)
                        mcp_call_result =
                          Observed.reserve (Cmd.read_of_post ~epoch:m.epoch ~now req)
                            Observed.unreported;
                        mcp_call_form = Some (rpc_id, modal.kind);
                      }
                    in
                    ( mark_submitting { m with runtime }
                    , [ Cmd.Http_post { epoch = m.epoch; req } ] )
                | `Null
                | `Bool _
                | `Int _
                | `Intlit _
                | `Float _
                | `String _
                | `List _ ->
                    set_modal_error "Arguments must be a JSON object ({ ... })"
                | exception Yojson.Json_error msg ->
                    set_modal_error ("Invalid JSON arguments: " ^ msg))
          | Nav.Skill_create_form -> (
              let source_id =
                String.trim (Model.modal_field_value ~key:"source_id" modal)
              in
              let package_id =
                String.trim (Model.modal_field_value ~key:"package_id" modal)
              in
              let kind_raw =
                String.lowercase_ascii
                  (String.trim (Model.modal_field_value ~key:"kind" modal))
              in
              let source_text =
                Model.modal_field_raw_value ~key:"source_text" modal
              in
              let kind_res =
                match kind_raw with
                | "instruction" -> Ok `Instruction
                | "composition" ->
                    Error
                      "Only 'instruction' skills are supported (composition skills are retired)"
                | _ -> Error "Kind must be 'instruction'"
              in
              if String.equal source_id "" then
                set_modal_error "source_id is required"
              else if String.equal package_id "" then
                set_modal_error "package_id is required"
              else if String.equal (String.trim source_text) "" then
                set_modal_error "source_text is required"
              else
                match kind_res with
                | Error msg -> set_modal_error msg
                | Ok kind ->
                    let modal_submission_id, next = Model.modal_mark_submitting_with_id modal m in
                    ( next
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_skill_editor_create
                                { modal_submission_id; source_id; package_id; kind; source_text };
                          };
                      ] ))
          | Nav.Skill_edit_form { reference } -> (
              let source_text =
                Model.modal_field_raw_value ~key:"source_text" modal
              in
              if String.equal (String.trim source_text) "" then
                set_modal_error "source_text is required"
              else
                match skill_write_reference reference with
                | None ->
                    set_modal_error
                      "Exact Skill reference JSON unavailable; refresh Skills first"
                | Some reference_json ->
                    let modal_submission_id, next = Model.modal_mark_submitting_with_id modal m in
                    ( next
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_skill_editor_save
                                { modal_submission_id; reference; reference_json; source_text };
                          };
                      ] ))
          | Nav.Skill_delete_confirm { reference } -> (
              let typed =
                String.trim (Model.modal_field_value ~key:"confirm" modal)
              in
              if not (String.equal (String.uppercase_ascii typed) "DELETE") then
                set_modal_error "Type DELETE to confirm skill deletion"
              else
                match skill_write_reference reference with
                | None ->
                    set_modal_error
                      "Exact Skill reference JSON unavailable; refresh Skills first"
                | Some reference_json ->
                    let modal_submission_id, next = Model.modal_mark_submitting_with_id modal m in
                    ( next
                    , [
                        Cmd.Http_delete
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Delete_skill_editor
                                { modal_submission_id; reference; reference_json; confirmed = true };
                          };
                      ] ))
          | Nav.Prompt_override_form { key } ->
              let value =
                Model.modal_field_raw_value ~key:"value" modal
              in
              if String.equal (String.trim value) "" then
                set_modal_error "Prompt text is required (use [x] or /prompt clear to reset)"
              else
                let modal_submission_id, next = Model.modal_mark_submitting_with_id modal m in
                ( next
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_prompt_override { modal_submission_id = Some modal_submission_id; key; value = Some value };
                      };
                  ] )
          | Nav.Preset_create_form ->
              let name =
                String.trim (Model.modal_field_value ~key:"name" modal)
              in
              let description =
                String.trim (Model.modal_field_value ~key:"description" modal)
              in
              if String.equal name "" then
                set_modal_error "Preset name is required"
              else
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_preset_create { name; description };
                      };
                  ] )
          | Nav.Runtime_param_set_form { param_key } ->
              let raw =
                String.trim (Model.modal_field_value ~key:"value" modal)
              in
              if String.equal raw "" then
                set_modal_error "Parameter value is required"
              else
                let value =
                  try Yojson.Safe.from_string raw
                  with Yojson.Json_error _ -> `String raw
                in
                let modal_submission_id, next = Model.modal_mark_submitting_with_id modal m in
                ( next
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_runtime_param_set { modal_submission_id = Some modal_submission_id; param_key; value };
                      };
                  ] )
          | Nav.Default_route_edit -> (
              let runtime_ids = Model.modal_field_value ~key:"runtime_ids" modal
                                |> Wire_runtime.parse_candidate_runtime_ids in
              match runtime_ids with
              | [runtime_id] ->
                  ( mark_submitting m,
                    [ Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_runtime_routing_action
                        { action = Wire_runtime.Route_set_default { runtime_id };
                          label = Say.make ~ko:"기본 라우트 변경 완료" ~en:"Default route updated" } } ] )
              | [] | _ :: _ :: _ -> set_modal_error "Enter exactly one default runtime ID")
          | Nav.Lane_rename_form { lane } ->
              let to_lane = Model.modal_field_value ~key:"to_lane" modal in
              if String.equal to_lane "" then
                set_modal_error "New lane name is required"
              else if not (Wire_runtime.is_named_routing_lane lane && Wire_runtime.is_named_routing_lane to_lane) then
                set_modal_error "Renaming requires two named lane IDs"
              else
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_runtime_routing_action
                            {
                              action = Wire_runtime.Route_rename { lane; to_lane };
                              label =
                                Say.make
                                  ~ko:(Printf.sprintf "레인 이름 변경: %s -> %s" lane to_lane)
                                  ~en:(Printf.sprintf "Lane renamed: %s -> %s" lane to_lane);
                            };
                      };
                  ] )
          | Nav.Addon_decl_form
                 { file_name = modal_fn; mode; expected_source_revision } ->
              let file_name =
                match mode with
                | `Save -> modal_fn
                | `Create -> Model.modal_field_value ~key:"file_name" modal
              in
              let source_text =
                Model.modal_field_raw_value ~key:"source_text" modal
              in
              let cas_ok =
                match mode with
                | `Create -> true
                | `Save -> (
                    match expected_source_revision with
                    | Some rev -> Wire_runtime.is_lowercase_sha256_hex rev
                    | None -> false)
              in
              if String.equal file_name "" || not (Filename.check_suffix file_name ".toml")
              then set_modal_error "file_name must end with .toml"
              else if String.equal (String.trim source_text) "" then
                set_modal_error "source_text is required"
              else if not cas_ok then
                set_modal_error
                  "Save requires a valid 64-hex expected_source_revision (reload declaration)"
              else
                let rev_to_send =
                  match mode with
                  | `Create -> None
                  | `Save -> expected_source_revision
                in
                ( mark_submitting m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_lane_addon_declaration_save
                            {
                              mode;
                              file_name;
                              source_text;
                              expected_source_revision = rev_to_send;
                            };
                      };
                  ] )
          | Nav.Addon_act_form { instance_id; expected_incarnation } -> (
              let raw = Model.modal_field_value ~key:"action" modal in
              match Yojson.Safe.from_string raw with
              | `Assoc _ as action ->
                  let runtime, request_id =
                    Runtime_store.next_addon_request_id m.runtime
                  in
                  ( mark_submitting { m with runtime }
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_lane_addon_act
                              {
                                instance_id;
                                expected_incarnation;
                                request_id;
                                action;
                              };
                        };
                    ] )
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
              | `List _ ->
                  set_modal_error "action must be a JSON object ({})"
              | exception Yojson.Json_error msg ->
                  set_modal_error
                    ("Invalid action JSON: "
                    ^ Chat_transcript.scrub_secrets_in_text msg))
          | Nav.Browser_interact_form { client_id; tab_id; expected_url } ->
              let action =
                String.lowercase_ascii (Model.modal_field_value ~key:"action" modal)
              in
              let raw_selector =
                let s = Model.modal_field_value ~key:"selector" modal in
                if String.equal s "" then None else Some s
              in
              let text =
                let t = Model.modal_field_raw_value ~key:"text" modal in
                if String.equal action "fill" then Some t
                else if String.equal (String.trim t) "" then None
                else Some t
              in
              let ys = Model.modal_field_value ~key:"y" modal in
              let y_parsed =
                if String.equal ys "" then Ok None
                else
                  match int_of_string_opt ys with
                  | Some v -> Ok (Some v)
                  | None -> Error "y must be an integer"
              in
              if String.equal action "" then
                set_modal_error "action is required"
              else (
                match y_parsed with
                | Error err -> set_modal_error err
                | Ok y_opt ->
                    let selector, y =
                      if String.equal action "scroll" then (None, y_opt)
                      else (raw_selector, None)
                    in
                    ( mark_submitting m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_browser_interact
                                {
                                  client_id;
                                  tab_id;
                                  expected_url;
                                  action;
                                  selector;
                                  text;
                                  x = None;
                                  y;
                                };
                          };
                      ] ))
          | Nav.Setup_login_start_form -> (
              let integration_id =
                String.trim
                  (Model.modal_field_value ~key:"setup_login_integration" modal)
              in
              let attempt, runtime = Runtime_store.begin_setup_login m.runtime in
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("계정 로그인 시작 요청 중: " ^ integration_id)
                         ~en:("Starting official CLI login for " ^ integration_id))
                    { m with runtime }
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_setup_login_start
                            {
                              owner = Wire_runtime.Setup_login_person;
                              attempt;
                              integration_id;
                              account_ref = None;
                              terminal_size =
                                Wire_runtime.clamp_setup_login_terminal_size
                                  ~rows:m.viewport.rows ~columns:m.viewport.cols;
                            };
                      };
                  ] ))
          | Nav.Ma_provider_login_form ->
              let integration_id =
                String.trim
                  (Model.modal_field_value ~key:"ma_login_integration" modal)
              in
              if String.equal integration_id "" then
                set_modal_error "Integration ID is required"
              else
                let attempt, runtime = Runtime_store.begin_setup_login m.runtime in
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("다중 계정 CLI 로그인 시작 중: " ^ integration_id)
                         ~en:("Starting Multi-Account CLI login for " ^ integration_id))
                    { m with runtime }
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_setup_login_start
                            {
                              owner = Wire_runtime.Setup_login_person;
                              attempt;
                              integration_id;
                              account_ref = None;
                              terminal_size =
                                Wire_runtime.clamp_setup_login_terminal_size
                                  ~rows:m.viewport.rows ~columns:m.viewport.cols;
                            };
                      };
                  ] )
          | Nav.Ma_provider_key_add_form ->
              let integration_id =
                String.trim
                  (Model.modal_field_value ~key:"ma_key_integration" modal)
              in
              let key =
                String.trim (Model.modal_field_value ~key:"ma_key_secret" modal)
              in
              if String.equal integration_id "" then
                set_modal_error "Integration ID is required"
              else if String.equal key "" then
                set_modal_error "API key is required"
              else
                (* Security: close immediately and never echo/log API key. *)
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("개인 API 키 계정 등록 중: " ^ integration_id)
                         ~en:("Registering personal API key for " ^ integration_id))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req = Cmd.Post_ma_setup_account_key { integration_id; key };
                      };
                  ] )
          | Nav.Ma_provider_key_replace_form { provider_account_id; _ } ->
              let key =
                String.trim (Model.modal_field_value ~key:"ma_key_secret" modal)
              in
              if String.equal key "" then
                set_modal_error "API key is required"
              else
                (* Security: close immediately and never echo/log API key. *)
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("개인 API 키 교체 중: " ^ provider_account_id)
                         ~en:("Rotating personal API key for " ^ provider_account_id))
                    m
                , [
                    Cmd.Http_put
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Put_ma_setup_account_key { provider_account_id; key };
                      };
                  ] )
          | Nav.Ma_provider_key_remove_confirm { provider_account_id; _ } ->
              let typed =
                String.trim
                  (Model.modal_field_value ~key:"confirm_provider_account_id"
                     modal)
              in
              if not (String.equal typed provider_account_id) then
                set_modal_error
                  (Printf.sprintf "Type exact provider_account_id (%s) to confirm"
                     provider_account_id)
              else
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:("개인 API 키 계정 삭제 중: " ^ provider_account_id)
                         ~en:("Removing personal key account: " ^ provider_account_id))
                    m
                , [
                    Cmd.Http_delete
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Delete_ma_setup_account_key { provider_account_id };
                      };
                  ] )
          | Nav.Ma_provider_verify_form { provider_account_id; _ } ->
              let model =
                String.trim
                  (Model.modal_field_value ~key:"ma_verify_model" modal)
              in
              if String.equal model "" then
                set_modal_error "Model name is required"
              else
                ( close_with_inflight_toast
                    ~msg:
                      (Say.make
                         ~ko:
                           (Printf.sprintf "프로바이더 검증 요청 중 (%s · %s)..."
                              provider_account_id model)
                         ~en:
                           (Printf.sprintf "Verifying provider account (%s · %s)..."
                              provider_account_id model))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_setup_account_verify
                            { provider_account_id; model };
                      };
                  ] )
          | Nav.Ma_keeper_create_form -> (
              let raw_id = Model.modal_field_value ~key:"ma_keeper_id" modal in
              match Wire_personal_keepers.validate_keeper_id raw_id with
              | Error reason -> set_modal_error reason
              | Ok keeper_id ->
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:("개인 키퍼 생성 중: " ^ keeper_id)
                           ~en:("Creating personal keeper: " ^ keeper_id))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req = Cmd.Post_auth_keeper_create { keeper_id };
                        };
                    ] ))
          | Nav.Ma_keeper_assign_form { keeper_id } -> (
              let raw_rt = Model.modal_field_value ~key:"ma_runtime_id" modal in
              match
                Wire_personal_keepers.validate_authz_id ~field:"runtime_id"
                  raw_rt
              with
              | Error reason -> set_modal_error reason
              | Ok runtime_id ->
                  ( close_with_inflight_toast
                      ~msg:
                        (Say.make
                           ~ko:
                             (Printf.sprintf "런타임 배정 중: %s -> %s" keeper_id
                                runtime_id)
                           ~en:
                             (Printf.sprintf "Assigning runtime: %s -> %s"
                                keeper_id runtime_id))
                      m
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_auth_keeper_assign
                              { keeper_id; runtime_id };
                        };
                    ] ))
          | Nav.Ma_keeper_turn_form { keeper_id; expected_conversation_id } -> (
              match m.personal_keepers.turn_in_flight with
              | Some (tk, _) ->
                  let msg =
                    if String.equal tk keeper_id then
                      Say.make
                        ~ko:
                          (Printf.sprintf
                             "%s에 대한 턴이 이미 전송 중입니다 — 완료 후 다시 시도하세요"
                             keeper_id)
                        ~en:
                          (Printf.sprintf
                             "A turn for %s is already in flight — wait for it to finish"
                             keeper_id)
                    else
                      Say.make
                        ~ko:
                          (Printf.sprintf
                             "다른 키퍼(%s)의 턴이 전송 중입니다 — 완료 후 다시 시도하세요"
                             tk)
                        ~en:
                          (Printf.sprintf
                             "A turn for %s is already in flight — wait for it to finish"
                             tk)
                  in
                  ( Model.with_toast ~now ~level:Model.Toast_warning msg
                      {
                        m with
                        inline_modal =
                          Some { modal with error = Some (Say.resolve m.lang msg) };
                      }
                  , [] )
              | None -> (
                  let raw_msg =
                    Model.modal_field_raw_value ~key:"ma_turn_message" modal
                  in
                  match Wire_personal_keepers.validate_turn_message raw_msg with
                  | Error Wire_personal_keepers.Message_blank ->
                      set_modal_error "Message cannot be empty"
                  | Error
                      (Wire_personal_keepers.Message_too_long
                         { bytes; max_bytes }) ->
                      set_modal_error
                        (Printf.sprintf
                           "Message is too long (%d bytes; max %d bytes)" bytes
                           max_bytes)
                  | Ok message ->
                      let preview =
                        let s = Text_util.sanitize_single_line message in
                        Masc_tui_term.Grapheme.truncate_to_width ~max_width:60
                          ~ellipsis:"..." s
                      in
                      let personal_keepers =
                        Personal_keepers_store.start_turn_in_flight ~keeper_id
                          ~preview m.personal_keepers
                      in
                      ( close_with_inflight_toast
                          ~msg:
                            (Say.make
                               ~ko:("개인 키퍼에 전송 중: " ^ keeper_id)
                               ~en:("Sending turn to personal keeper: " ^ keeper_id))
                          { m with personal_keepers }
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_auth_keeper_turn
                                  { keeper_id; message;
                                    expected_conversation_id = Some expected_conversation_id };
                            };
                        ] ))) ))
