open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_term

let editor_file_path ~base_path = function
  | Cmd.Edit_keeper_toml keeper ->
      Some
        (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path
           (Common.safe_filename keeper))
  | Cmd.Edit_runtime_toml | Cmd.Edit_wiki_page _ -> None

(* A link whose target is gone also opens as "no file". Saving would put a new
   file in place of the link, so a TOML is missing only when nothing is at its
   path. *)
let read_local_toml path =
  match Safe_ops.read_file_opt_result path with
  | (Ok (Some _) | Error _) as read -> read
  | Ok None -> (
      match Unix.lstat path with
      | (_ : Unix.stats) ->
          Error
            (Safe_ops.Read_failed
               { path; detail = "a link to a missing file, or it changed during the read" })
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
      | exception Unix.Unix_error (error, _, _) ->
          Error (Safe_ops.Read_failed { path; detail = Unix.error_message error }))

type keeper_toml_save =
  | Saved
  | Changed_since_opened
  | Unfinished of string

(* The server writes a Keeper file under the same lock, so nothing changes
   between the comparison and the write. The UI loop runs this, so it does not
   wait for another writer. *)
let save_keeper_toml ~ko ~path ~found edited =
  match Fs_compat.mkdir_p (Filename.dirname path) with
  | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
  | exception ex -> Unfinished (Printexc.to_string ex)
  | () -> (
      match
        File_lock_eio.try_with_durable_lock_observed
          ~lock_path:(File_lock_eio.lock_file_path path) (fun () ->
            match read_local_toml path with
            | Error err -> Unfinished (Safe_ops.read_file_error_to_string err)
            | Ok now when not (Option.equal String.equal now found) ->
                Changed_since_opened
            | Ok _ -> (
                match Fs_compat.save_file_atomic path edited with
                | Ok () -> Saved
                | Error err -> Unfinished err))
      with
      | File_lock_eio.Lock_held_elsewhere ->
          Unfinished
            (if ko then "다른 곳에서 이 파일을 쓰고 있습니다."
             else "Another writer holds this file.")
      | File_lock_eio.Lock_attempted
          ( File_lock_eio.Lock_not_acquired error
          | File_lock_eio.Body_completed { release_error = Some error; _ } ) ->
          Unfinished (File_lock_eio.durable_lock_error_to_string error)
      | File_lock_eio.Lock_attempted
          (File_lock_eio.Body_completed { value; release_error = None }) ->
          value)

let has_pending_editor t =
  Option.is_some (Atomic.get t.Executor_state.pending_editor)
  || Option.is_some (Atomic.get t.Executor_state.pending_runtime_editor)

let run_pending_editor ?(can_launch = fun () -> true)
    ?(can_launch_music = fun _ -> true)
    ?(can_launch_runtime = fun () -> true) t =
  if not (Atomic.get t.Executor_state.closed) then begin
    (match Atomic.exchange t.Executor_state.pending_editor None with
     | Some (Executor_state.Local_editor fn) ->
         if not (Atomic.get t.Executor_state.editor_active) && can_launch () then fn ()
     | Some (Executor_state.Music_editor (selected, fn)) ->
         if not (Atomic.get t.Executor_state.editor_active) && can_launch_music selected then fn ()
     | None -> ());
    match Atomic.exchange t.Executor_state.pending_runtime_editor None with
    | Some fn -> fn (not (Atomic.get t.Executor_state.editor_active) && can_launch_runtime ())
    | None -> ()
  end

let run_editor_roundtrip t ~suffix ?reference initial =
  ignore (Atomic.fetch_and_add t.Executor_state.wiki_editor_gen 1 : int);
  Atomic.set t.Executor_state.editor_active true;
  Fun.protect
    ~finally:(fun () -> Atomic.set t.Executor_state.editor_active false)
    (fun () ->
      t.Executor_state.editor_handoff.Executor_state.pause_terminal ();
      match
        Eio_unix.run_in_systhread (fun () ->
            Masc_cli_editor.roundtrip
              ~restore:(fun () -> ())
              ~reenter:(fun () -> ())
              ~suffix ?reference initial)
      with
      | res ->
          t.Executor_state.editor_handoff.Executor_state.resume_terminal ();
          res
      | exception (Eio.Cancel.Cancelled _ as ex) ->
          Eio.Cancel.protect t.Executor_state.editor_handoff.Executor_state.resume_terminal;
          raise ex
      | exception ex ->
          Eio.Cancel.protect t.Executor_state.editor_handoff.Executor_state.resume_terminal;
          Error (Masc_cli_editor.Form_unreadable (Printexc.to_string ex)))

let run_terminal_program t ~executable args =
  let theme = t.Executor_state.music_theme () in
  Atomic.set t.Executor_state.editor_active true;
  Fun.protect
    ~finally:(fun () -> Atomic.set t.Executor_state.editor_active false)
    (fun () ->
      t.Executor_state.editor_handoff.Executor_state.pause_terminal ();
      match
        Eio_unix.run_in_systhread (fun () -> Music_launch.run ~theme ~executable args)
      with
      | res ->
          t.Executor_state.editor_handoff.Executor_state.resume_terminal ();
          res
      | exception (Eio.Cancel.Cancelled _ as ex) ->
          Eio.Cancel.protect t.Executor_state.editor_handoff.Executor_state.resume_terminal;
          raise ex
      | exception ex ->
          Eio.Cancel.protect t.Executor_state.editor_handoff.Executor_state.resume_terminal;
          Error (Printexc.to_string ex))

(* The score viewer draws with Kitty graphics and needs the measured size of
   one terminal cell; [None] when either is missing. *)
let kitty_cell_pixels () =
  let probe = Probe.current_observation () in
  match
    ( Graphics.protocol_of_probe ~graphics:probe.Probe.graphics
        ~term_program:(Graphics.effective_term_program ~getenv:Sys.getenv_opt),
      probe.Probe.cell_pixels )
  with
  | Graphics.Kitty_protocol, Some (width, height) when width > 0 && height > 0 ->
      Some (width, height)
  | Graphics.Kitty_protocol, (Some _ | None)
  | (Graphics.ITerm2_protocol | Graphics.Unsupported_protocol), _ ->
      None

let music_launch_error t ~epoch result =
  Ui_bus.publish_stream_receipt t.Executor_state.bus
    (Msg.Http_reply { epoch; reply = Msg.Reply_action_ack {
       label = Say.make ~ko:"Music Studio 열기" ~en:"Open Music Studio";
       ack_scope = Msg.Ack_toast_only; for_modal = None; result = Error result } })

let launch_music_viewer t ~executable program =
  match Music_launch.with_launch ~cell_pixels:(kitty_cell_pixels ()) program
          (fun launch ->
             Result.bind (Music_launch.args ~base_path:t.Executor_state.cli.base_path launch)
               (run_terminal_program t ~executable)) with
  | Ok () -> ()
  | Error detail ->
      music_launch_error t ~epoch:(Atomic.get t.Executor_state.stream_epoch) (Msg.Transport (Health.Other_io detail))

let execute_local_terminal_program t program =
  if not (Atomic.get t.Executor_state.editor_active) then
    match Music_launch.executable () with
    | Ok executable -> launch_music_viewer t ~executable program
    | Error detail ->
        music_launch_error t ~epoch:(Atomic.get t.Executor_state.stream_epoch) (Msg.Transport (Health.Other_io detail))

let open_music_lane t ~selected program =
  let epoch = Atomic.get t.Executor_state.stream_epoch in
  let report detail = music_launch_error t ~epoch (Msg.Transport (Health.Other_io detail)) in
  if not (Host_address.url_host_is_loopback (Executor_state.current_endpoint t).host) then
    report "For a remote Music Studio Lane, open Lanes → Add-ons → Music Studio in its Dashboard"
  else if not (Atomic.get t.Executor_state.editor_active) then begin
    let generation = Atomic.fetch_and_add t.Executor_state.wiki_editor_gen 1 + 1 in
    ignore (Atomic.exchange t.Executor_state.pending_editor None : Executor_state.pending_editor option);
    let endpoint = Executor_state.current_endpoint t in
    let current () =
      let actual = Executor_state.current_endpoint t in
      not (Atomic.get t.Executor_state.closed) && not (Atomic.get t.Executor_state.editor_active)
      && Atomic.get t.Executor_state.wiki_editor_gen = generation
      && Epoch.equal (Atomic.get t.Executor_state.stream_epoch) epoch
      && Http_client.equal_credential actual.credential endpoint.credential
      && actual.guard = endpoint.guard in
    Executor_state.fork_safe t (fun () ->
      match Executor_http.fetch_and_decode_get_with_endpoint ~timeout_sec:(Cmd.timeout_sec_for_get Cmd.Get_lane_addons)
              t endpoint ~path:Wire_music.capabilities_path ~decode:Wire_music.decode_capabilities with
      | Error error -> if current () then music_launch_error t ~epoch error
      | Ok capability ->
          let prepared = Eio_unix.run_in_systhread (fun () ->
            let open Result.Syntax in
            let* base_path =
              Result.map_error Workspace_root.error_message t.Executor_state.cli.base_path in
            let* executable = Music_launch.executable () in
            Music_launch.lane_executable ~base_path ~executable ~selected capability) in
          if current () then
            match prepared with
            | Error detail -> report detail
            | Ok executable ->
                let launch () = if current () then launch_music_viewer t ~executable program in
                Atomic.set t.Executor_state.pending_editor (Some (Executor_state.Music_editor (selected, launch)));
                t.Executor_state.on_editor_ready ())
  end

let execute_terminal_program t program =
  match program with
  | Cmd.Score_view _ -> execute_local_terminal_program t program
  | Cmd.Music_lane id -> open_music_lane t ~selected:(Some id) program
  | Cmd.Music_workbench | Cmd.Music_open_file _ | Cmd.Music_import_midi _ ->
      open_music_lane t ~selected:None program

let can_edit_local_toml t =
  Host_address.url_host_is_loopback (Executor_state.current_endpoint t).host
  || Option.is_some (Atomic.get t.Executor_state.owned_server)

let remote_editor_blocked_message =
  "Remote server attached: edit config via Settings (local $EDITOR blocked)"

let runtime_editor_notice t ~epoch ?(ack_scope = Msg.Ack_toast_only) label result =
  Ui_bus.publish_stream_receipt t.Executor_state.bus
    (Msg.Http_reply
       { epoch; reply = Msg.Reply_action_ack { label; ack_scope; for_modal = None; result } })

let execute_runtime_editor t ~epoch ~ko =
  if not (Atomic.get t.Executor_state.editor_active)
     && Atomic.compare_and_set t.Executor_state.runtime_editor_busy false true
  then begin
    let endpoint = Executor_state.current_endpoint t in
    let path = Wire_runtime_config.runtime_config_raw_path in
    let is_current () =
      not (Atomic.get t.Executor_state.closed)
      && Epoch.equal (Atomic.get t.Executor_state.stream_epoch) epoch
      && Executor_state.current_endpoint t = endpoint
    in
    let release () = Atomic.set t.Executor_state.runtime_editor_busy false in
    let notify ?ack_scope label result =
      if is_current () then runtime_editor_notice t ~epoch ?ack_scope label result
    in
    let error message = Error (Msg.Transport (Health.Other_io message)) in
    let save (source : Wire_runtime_config.runtime_edit_source) text =
      Fun.protect ~finally:release (fun () ->
        Eio.Fiber.yield ();
        if is_current () then begin
          let body = Wire_runtime_config.encode_runtime_edit source ~text |> Yojson.Safe.to_string in
          let receipt =
            match Http_client.post_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~content_type:"application/json" ~body endpoint ~path with
            | Ok raw -> Executor_http.decode_raw_json t ~decode:(Wire_runtime_config.decode_runtime_edit_commit ~path:source.path ~text) raw
            | Error failure -> Error (Executor_http.msg_error_of_http failure)
          in
          (* A conflict response contains the server source. Only the recovery
             instruction belongs in the UI incident. *)
          let recover label =
            notify label
              (error (if ko then "Ctrl+E로 초안을 복구하세요." else "Press Ctrl+E to recover your draft."))
          in
          match receipt with
          | Ok Wire_runtime_config.Durable ->
              Atomic.set t.Executor_state.runtime_editor_draft None;
              notify ~ack_scope:Msg.Ack_refresh_view
                (Say.make ~ko:"런타임 설정을 저장했습니다" ~en:"Runtime configuration saved") (Ok ())
          | Ok Wire_runtime_config.Durable_with_warnings ->
              Atomic.set t.Executor_state.runtime_editor_draft None;
              notify ~ack_scope:Msg.Ack_refresh_view
                (Say.make ~ko:"런타임 설정 저장됨 · 파일 잠금 해제 미확인"
                   ~en:"Runtime configuration saved · File unlock unconfirmed") (Ok ())
          | Ok Wire_runtime_config.Durability_unconfirmed ->
              notify (Say.make ~ko:"디스크 저장 미확인 · Ctrl+E로 확인" ~en:"Runtime durability unconfirmed · Check with Ctrl+E")
                (error (if ko then "Ctrl+E로 서버 원문과 초안을 다시 확인하세요." else "Press Ctrl+E to compare the server source and your draft."))
          | Error (Msg.Workspace_mismatch _ as failure) ->
              notify (Say.make ~ko:"작업 공간 재확인 후 Ctrl+E로 초안 복구" ~en:"Reconnect to the workspace, then recover with Ctrl+E")
                (Error failure)
          | Error (Msg.Http_error { status = 409; _ }) ->
              recover (Say.make ~ko:"런타임 설정이 바뀌었습니다 · Ctrl+E로 초안 비교" ~en:"Runtime configuration changed · Compare draft with Ctrl+E")
          | Error (Msg.Http_error { status = (401 | 403); _ }) ->
              recover (Say.make ~ko:"런타임 설정 저장 권한이 없습니다" ~en:"Runtime configuration write was refused")
          | Error (Msg.Http_error { status = 400; _ } as failure) ->
              let detail = Msg.http_error_summary failure in
              recover (Say.make ~ko:(Say.resolve Say.Lang_ko detail ^ " · Ctrl+E로 초안 복구")
                ~en:(Say.resolve Say.Lang_en detail ^ " · Recover draft with Ctrl+E"))
          | Error (Msg.Http_error _ | Msg.Decode_error _ | Msg.Transport _) ->
              recover (Say.make ~ko:"런타임 저장 결과 미확인 · Ctrl+E로 확인" ~en:"Runtime save unconfirmed · Check with Ctrl+E")
        end)
    in
    let open_source (source : Wire_runtime_config.runtime_edit_source) allowed =
      let submitted = ref false in
      Fun.protect ~finally:(fun () -> if not !submitted then release ()) (fun () ->
        if allowed && is_current () then begin
          let initial, reference =
            match Atomic.get t.Executor_state.runtime_editor_draft with
            | Some draft when Executor_state.same_editor_workspace draft.Executor_state.endpoint endpoint
                              && String.equal draft.Executor_state.source.path source.path ->
                if Runtime_commit_wire.equal_config_source_revision draft.Executor_state.source.revision source.revision
                then draft.Executor_state.text, None
                else if String.equal draft.Executor_state.text source.text
                then (Atomic.set t.Executor_state.runtime_editor_draft None; source.text, None)
                else source.text, Some draft.Executor_state.text
            | Some _ | None -> source.text, None
          in
          match run_editor_roundtrip t ~suffix:".toml" ?reference initial with
          | Error abort ->
              notify (Say.make ~ko:"런타임 편집기 종료" ~en:"Runtime editor closed")
                (error (Masc_cli_editor.abort_detail ~ko abort))
          | Ok text when String.equal text source.text ->
              if not (String.equal initial source.text) then Atomic.set t.Executor_state.runtime_editor_draft None;
              notify (Say.make ~ko:"런타임 설정 변경 없음" ~en:"No runtime configuration changes") (Ok ())
          | Ok text ->
              Atomic.set t.Executor_state.runtime_editor_draft (Some { Executor_state.endpoint; source; text });
              if is_current () then begin
                Executor_state.fork_safe t (fun () -> save source text);
                submitted := true
              end
        end)
    in
    Executor_state.fork_safe t (fun () ->
      let handed_off = ref false in
      Fun.protect ~finally:(fun () -> if not !handed_off then release ()) (fun () ->
        Eio.Fiber.yield ();
        if is_current () then
          match Executor_http.fetch_and_decode_get_with_endpoint ~timeout_sec:Cmd.heavy_timeout_sec t endpoint
                  ~path:Wire_runtime_config.runtime_config_raw_read_path
                  ~decode:Wire_runtime_config.decode_runtime_config_raw_source with
          | Error failure ->
              notify (Say.make ~ko:"런타임 원문 조회 실패" ~en:"Could not load runtime configuration") (Error failure)
          | Ok source when is_current () ->
              Atomic.set t.Executor_state.pending_runtime_editor (Some (open_source source));
              handed_off := true;
              t.Executor_state.on_editor_ready ()
          | Ok _ -> ()))
  end

(* The text written over this page and not saved. Once the page has moved on,
   the editor opens the page and shows that text beside it. *)
let wiki_text_to_edit t ~endpoint (detail : Wire_wiki.wiki_page_detail) =
  let page = detail.slug and as_it_is = detail.body_markdown in
  match Executor_state.wiki_draft t ~endpoint ~page with
  | Some draft ->
      if String.equal draft.text as_it_is then begin
        (* It was saved after all: only the answer was lost. *)
        Executor_state.forget_wiki_draft t ~endpoint ~page;
        (as_it_is, None)
      end
      else if String.equal draft.over.sha256 detail.sha256 then (draft.text, None)
      else (as_it_is, Some draft.text)
  | None -> (as_it_is, None)

let execute_editor_escape_hatch t target =
  let epoch = Atomic.get t.Executor_state.stream_epoch in
  let ko = Say.equal_lang t.Executor_state.cli.lang Say.Lang_ko in
  let emit_ack ?(ack_scope = Msg.Ack_toast_only) ~label result =
    Ui_bus.publish_stream_receipt t.Executor_state.bus
      (Msg.Http_reply
         {
           epoch;
           reply =
             Msg.Reply_action_ack
               { label; ack_scope; for_modal = None; result };
         })
  in
  let not_edited why =
    emit_ack ~label:why
      (Error (Msg.Transport (Health.Other_io (Say.resolve t.Executor_state.cli.lang why))))
  in
  match target with
  | Cmd.Edit_runtime_toml -> execute_runtime_editor t ~epoch ~ko
  | Cmd.Edit_keeper_toml name ->
      if Atomic.get t.Executor_state.editor_active then ()
      else if not (can_edit_local_toml t) then
        emit_ack
          ~label:
            (Say.make
               ~ko:"원격 서버 연결: 설정 화면에서 편집하세요 (로컬 $EDITOR 차단)"
               ~en:remote_editor_blocked_message)
          (Error
             (Msg.Transport (Health.Other_io remote_editor_blocked_message)))
      else (
        let read_failed detail =
          emit_ack
            ~label:(Say.make ~ko:"Keeper TOML 읽기 실패" ~en:"Read Keeper TOML")
            (Error (Msg.Transport (Health.Other_io detail)))
        in
        match
          Result.map
            (fun base_path -> editor_file_path ~base_path target)
            t.Executor_state.cli.base_path
        with
      | Error why -> read_failed (Workspace_root.error_message why)
      | Ok None -> ()
      | Ok (Some path) -> (
          match read_local_toml path with
          | Error err ->
              (* An empty form here would replace the file on save. *)
              read_failed (Safe_ops.read_file_error_to_string err)
          | Ok found -> (
          let drafts = t.Executor_state.keeper_toml_drafts in
          let forget_draft () =
            Atomic.set drafts (List.remove_assoc path (Atomic.get drafts))
          in
          let current = Option.value found ~default:"" in
          let initial, reference =
            match List.assoc_opt path (Atomic.get drafts) with
            | None -> current, None
            | Some draft when Option.equal String.equal draft.Executor_state.found found ->
                draft.Executor_state.edited, None
            | Some draft when String.equal draft.Executor_state.edited current ->
                (forget_draft (); current, None)
            | Some draft -> current, Some draft.Executor_state.edited
          in
          match run_editor_roundtrip t ~suffix:".toml" ?reference initial with
          | Error abort ->
              let detail = Masc_cli_editor.abort_detail ~ko abort in
              emit_ack
                ~label:(Say.make ~ko:"편집기 종료" ~en:"Editor aborted")
                (Error (Msg.Transport (Health.Other_io detail)))
          | Ok edited ->
              if String.equal edited current then begin
                if not (String.equal initial current) then forget_draft ();
                emit_ack
                  ~label:(Say.make ~ko:"변경 사항 없음" ~en:"No changes made")
                  (Ok ())
              end
              else begin
                Atomic.set drafts
                  ((path, { Executor_state.found; edited })
                  :: List.remove_assoc path (Atomic.get drafts));
                match save_keeper_toml ~ko ~path ~found edited with
                | Saved ->
                    forget_draft ();
                    emit_ack ~ack_scope:Msg.Ack_editor_saved
                      ~label:
                        (Say.make ~ko:"TOML 파일 저장 완료"
                           ~en:"Saved TOML file")
                      (Ok ());
                    Cmd_reads.execute_get t ~epoch (Cmd.Get_config_schema (Wire_config.Target_keeper name))
                | Changed_since_opened ->
                    emit_ack
                      ~label:
                        (Say.make ~ko:"Keeper TOML이 그새 바뀌었습니다 · Ctrl+E로 초안 비교"
                           ~en:"Keeper TOML changed · Compare draft with Ctrl+E")
                      (Error
                         (Msg.Transport
                            (Health.Other_io
                               (if ko then "Ctrl+E로 초안을 복구하세요."
                                else "Press Ctrl+E to recover your draft."))))
                | Unfinished reason ->
                    emit_ack
                      ~label:
                        (Say.make ~ko:"TOML 저장을 마치지 못했습니다 · Ctrl+E로 확인"
                           ~en:"TOML save did not finish · Check with Ctrl+E")
                      (Error (Msg.Transport (Health.Other_io reason)))
              end)))
  | Cmd.Edit_wiki_page page ->
      if Atomic.get t.Executor_state.editor_active then ()
      else
        let my_gen = Atomic.fetch_and_add t.Executor_state.wiki_editor_gen 1 + 1 in
        ignore (Atomic.exchange t.Executor_state.pending_editor None : Executor_state.pending_editor option);
        let path = Wire_wiki.wiki_page_path ~page in
        let endpoint = Executor_state.current_endpoint t in
        let is_still_current () =
          Executor_state.sender_is_current t ~epoch ~sender:endpoint
          && (not (Atomic.get t.Executor_state.editor_active))
          && Atomic.get t.Executor_state.wiki_editor_gen = my_gen
        in
        Executor_state.fork_safe t (fun () ->
            match
              Executor_http.fetch_and_decode_get_with_endpoint
                ~timeout_sec:(Cmd.timeout_sec_for_get (Cmd.Get_wiki_page { page }))
                t endpoint ~path ~decode:Wire_wiki.decode_wiki_page
            with
            | Error err ->
                if is_still_current () then
                  emit_ack
                    ~label:(Say.make ~ko:"Wiki 문서 불러오기" ~en:"Load Wiki page")
                    (Error err)
            | Ok None ->
                if is_still_current () then
                  not_edited
                    (Say.make
                       ~ko:("이 이름의 Wiki 문서가 없습니다: " ^ page)
                       ~en:("No Wiki page has this name: " ^ page))
            | Ok (Some detail) ->
                if is_still_current () then begin
                  let launch () =
                    if is_still_current () then
                      let initial, reference = wiki_text_to_edit t ~endpoint detail in
                      match run_editor_roundtrip t ~suffix:".md" ?reference initial with
                      | Error abort ->
                          let detail_str =
                            Masc_cli_editor.abort_detail ~ko abort
                          in
                          emit_ack
                            ~label:
                              (Say.make ~ko:"편집기 종료" ~en:"Editor aborted")
                            (Error (Msg.Transport (Health.Other_io detail_str)))
                      | Ok edited when String.equal edited detail.body_markdown ->
                          if not (String.equal edited initial) then
                            Executor_state.forget_wiki_draft t ~endpoint ~page;
                          emit_ack
                            ~label:
                              (Say.make ~ko:"변경 사항 없음"
                                 ~en:"No changes made")
                            (Ok ())
                      | Ok edited when String.equal (String.trim edited) "" ->
                          Executor_state.forget_wiki_draft t ~endpoint ~page;
                          not_edited
                            (Say.make
                               ~ko:("빈 글은 저장하지 않습니다: " ^ page)
                               ~en:("An empty page is not saved: " ^ page))
                      | Ok edited ->
                          let over : Wire_wiki.wiki_version =
                            { revision = detail.frontmatter.revision; sha256 = detail.sha256 }
                          in
                          Executor_state.keep_wiki_draft t ~page
                            { endpoint; over; text = edited };
                          let save : Wire_wiki.wiki_save =
                            {
                              slug = page;
                              replaces = Some over;
                              title = detail.frontmatter.title;
                              summary = detail.frontmatter.summary;
                              source = detail.frontmatter.source;
                              tags = detail.frontmatter.tags;
                              body = edited;
                              note = "edited via $EDITOR";
                            }
                          in
                          if Executor_state.sender_is_current t ~epoch ~sender:endpoint then
                            Cmd_writes.execute_post t ~epoch
                              (Cmd.Post_wiki_page { save; modal_submission_id = None })
                          else
                            not_edited
                              (Say.make
                                 ~ko:"연결이 바뀌어 저장하지 않았습니다. 원래 계정에서 Ctrl+E로 초안을 여세요."
                                 ~en:"Connection changed. Open the draft with Ctrl+E on the original account.")
                  in
                  Atomic.set t.Executor_state.pending_editor (Some (Executor_state.Local_editor launch));
                  if not (is_still_current ()) then
                    ignore
                      (Atomic.exchange t.Executor_state.pending_editor None
                        : Executor_state.pending_editor option)
                  else t.Executor_state.on_editor_ready ()
                end)
