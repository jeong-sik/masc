open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_term

let inspector_halfblock_max_px = 1280

let inspector_fetch_path ~(probe : Probe.observation) ~term_program ~in_tmux
    ~format_png url =
  if not (Wire_attachment.is_attachment_path url) then url
  else
    let eff_tp = if in_tmux then None else term_program in
    match
      Graphics.protocol_of_probe ~graphics:probe.graphics ~term_program:eff_tp
    with
    | Graphics.Unsupported_protocol ->
        Wire_attachment.attachment_render_path ~format:"png"
          ~max_px:inspector_halfblock_max_px url
    | Graphics.Kitty_protocol | Graphics.ITerm2_protocol ->
        if format_png then
          Wire_attachment.attachment_render_path ~format:"png" url
        else url

let remove_midi_temp_quietly path =
  try Sys.remove path with Sys_error _ -> ()
let rec execute t = function
  | Cmd.Batch cmds -> List.iter (execute t) cmds
  | Cmd.Http_get { epoch; req } -> Cmd_reads.execute_get t ~epoch req
  | Cmd.Http_post { epoch; req } -> Cmd_writes.execute_post t ~epoch req
  | Cmd.Http_put { epoch; req } -> Cmd_writes.execute_put t ~epoch req
  | Cmd.Http_delete { epoch; req } -> Cmd_writes.execute_delete t ~epoch req
  | Cmd.Http_post_stream { epoch; req } -> Cmd_streams.execute_post_stream t ~epoch req
  | Cmd.Sync_streams { epoch; streams } ->
      let on_event = Hub_messages.publish_hub_event ~worker:t.Executor_state.worker ~bus:t.Executor_state.bus ~epoch in
      (* Start a new subscription owner even for identical stream specs when
         the epoch changes, and discard the previous epoch's editor handoff. *)
      if not (Epoch.equal (Atomic.get t.Executor_state.stream_epoch) epoch) then begin
        Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
            t.Executor_state.planning_task_cache <- None;
            t.Executor_state.planning_graphql_cache <- None);
        ignore (Atomic.fetch_and_add t.Executor_state.wiki_editor_gen 1 : int);
        ignore (Atomic.exchange t.Executor_state.pending_editor None : Executor_state.pending_editor option);
        Cmd_streams.hang_up_models t;
        ignore
          (Sse_hub.sync_streams t.Executor_state.sse_hub ~on_event [] : (Sse_hub.sync_diff, string) result)
      end;
      Atomic.set t.Executor_state.stream_epoch epoch;
      let specs = List.map Hub_messages.stream_spec_of_id streams in
      (match Sse_hub.sync_streams t.Executor_state.sse_hub ~on_event specs with
      | Ok _ -> ()
      | Error msg ->
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Http_reply
               {
                 epoch;
                 reply =
                   Msg.Reply_action_ack
                     {
                       label =
                         Say.make ~ko:"SSE 스트림 동기화" ~en:"SSE stream sync";
                       ack_scope = Msg.Ack_toast_only;
                       for_modal = None;
                       result = Error (Msg.Transport (Health.Protocol_error msg));
                     };
               }))
  | Cmd.Set_bearer_token tok -> Executor_credential.set_bearer_token t tok
  | Cmd.Reset_bearer_token_to_default -> Executor_credential.reset_bearer_token_to_default t
  | Cmd.Update_workspace_guard { instance_id; workspace_sha256 } ->
      Executor_credential.update_workspace_guard t ~instance_id ~workspace_sha256
  | Cmd.Voice_cmd vc -> Voice_runner.dispatch t.Executor_state.voice_runner (Executor_voice.voice_cmd_of_store vc)
  | Cmd.Open_keeper_gift_windows keeper ->
      let path = Wire_wardrobe.gift_windows_dashboard_path ~keeper in
      execute t (Cmd.Open_external_url (Http_client.build_url (Executor_state.current_endpoint t) ~path))
  | Cmd.Copy_clipboard text ->
      let epoch = Atomic.get t.Executor_state.stream_epoch in
      Executor_state.fork_safe t (fun () ->
          let in_tmux = Option.is_some (Sys.getenv_opt "TMUX") in
          match Desktop_handoff.copy_text_to_clipboard_async t ~in_tmux text with
          | Some outcome ->
              Desktop_handoff.publish_clipboard_outcome t ~epoch ~bytes:(String.length text)
                outcome
          | None -> ())
  | Cmd.Render_memory_diagram
      {
        epoch;
        request_id;
        keeper;
        event_identity;
        kind;
        mode;
        theme_preset;
        ko;
        tz_offset_sec;
        now_unix;
        max_width;
        pele_timeout_s;
        chart;
      } ->
      Memory_diagram_render.execute_render_memory_diagram t ~epoch ~request_id ~keeper ~event_identity
        ~kind ~mode ~theme_preset ~ko ~tz_offset_sec ~now_unix ~max_width
        ~pele_timeout_s ~chart
  | Cmd.Cancel_memory_diagram -> Memory_diagram_render.cancel_active_memory_diagram t
  | Cmd.Hang_up_models -> Cmd_streams.hang_up_models t
  | Cmd.Fetch_artifact_and_copy { epoch; id; revision } ->
      Executor_state.fork_safe t (fun () ->
          let path = Wire_artifacts.published_artifact_detail_path ~id ?revision () in
          match
            Executor_http.fetch_and_decode_get ~timeout_sec:Cmd.heavy_timeout_sec t ~path
              ~decode:Wire_artifacts.decode_published_artifact_detail_read
              |> Cmd_reads.artifact_read_result
          with
          | Ok detail ->
              Ui_bus.publish_snapshot t.Executor_state.bus ~key:(Executor_bus.Key_get (epoch, path))
                (Msg.Http_reply
                   {
                     epoch;
                     reply = Msg.Reply_artifact_detail { id; result = Ok detail };
                   });
              let in_tmux = Option.is_some (Sys.getenv_opt "TMUX") in
              (match
                 Desktop_handoff.copy_text_to_clipboard_async t ~in_tmux detail.content
               with
               | Some outcome ->
                   Desktop_handoff.publish_clipboard_outcome t ~epoch
                     ~bytes:(String.length detail.content) outcome
               | None -> ())
          | Error err ->
              Ui_bus.publish_stream_receipt t.Executor_state.bus
                (Msg.Http_reply
                   {
                     epoch;
                     reply =
                       Msg.Reply_action_ack
                         {
                           label =
                             Say.make ~ko:"아티팩트 본문 복사"
                               ~en:"Copy artifact body";
                           ack_scope = Msg.Ack_toast_only;
                           for_modal = None;
                           result = Error err;
                         };
                   }))
  | Cmd.Export_artifact
      { epoch; id; revision; filename_stem; ext; content_opt; open_after } ->
      Executor_state.fork_safe t (fun () ->
          let content_res =
            match content_opt with
            | Some body -> Ok body
            | None -> (
                let path =
                  Wire_artifacts.published_artifact_detail_path ~id ?revision ()
                in
                match
                  Executor_http.fetch_and_decode_get ~timeout_sec:Cmd.heavy_timeout_sec t ~path
                    ~decode:Wire_artifacts.decode_published_artifact_detail_read
                    |> Cmd_reads.artifact_read_result
                with
                | Ok detail ->
                    Ui_bus.publish_snapshot t.Executor_state.bus ~key:(Executor_bus.Key_get (epoch, path))
                      (Msg.Http_reply
                         {
                           epoch;
                           reply =
                             Msg.Reply_artifact_detail { id; result = Ok detail };
                         });
                    Ok detail.content
                | Error err -> Error err)
          in
          match content_res with
          | Error err ->
              Ui_bus.publish_stream_receipt t.Executor_state.bus
                (Msg.Http_reply
                   {
                     epoch;
                     reply =
                       Msg.Reply_action_ack
                         {
                           label =
                             Say.make ~ko:"아티팩트 내보내기"
                               ~en:"Export artifact";
                           ack_scope = Msg.Ack_toast_only;
                           for_modal = None;
                           result = Error err;
                         };
                   })
          | Ok content -> (
              let save_res =
                let primary_dir =
                  Desktop_handoff.resolve_artifact_export_dir ~base_path:t.Executor_state.cli.base_path ()
                in
                let fallback_dir =
                  Filename.concat
                    (Filename.concat t.Executor_state.cli.base_path Common.masc_dirname)
                    "exports"
                in
                let fname =
                  Desktop_handoff.build_artifact_export_filename ~filename_stem ~id ~ext
                in
                let try_write_in dir =
                  try
                    Fs_compat.mkdir_p dir;
                    let full_path = Filename.concat dir fname in
                    Eio_unix.run_in_systhread (fun () ->
                        try
                          match Fs_compat.save_file_atomic full_path content with
                          | Ok () -> Ok full_path
                          | Error detail -> Error detail
                        with
                        | Sys_error detail -> Error detail
                        | Unix.Unix_error (code, fn, arg) ->
                            Error
                              (Printf.sprintf "%s(%s): %s" fn arg
                                 (Unix.error_message code)))
                  with
                  | Sys_error detail -> Error detail
                  | Unix.Unix_error (code, fn, arg) ->
                      Error
                        (Printf.sprintf "%s(%s): %s" fn arg
                           (Unix.error_message code))
                in
                let write_res =
                  match try_write_in primary_dir with
                  | Ok _ as ok -> ok
                  | Error _ when not (String.equal primary_dir fallback_dir) ->
                      try_write_in fallback_dir
                  | Error _ as err -> err
                in
                match write_res with
                | Ok full_path ->
                    if open_after then
                      match
                        Desktop_handoff.run_cancellable_systhread ~closed:t.Executor_state.closed
                          (fun ~cancelled ->
                            Desktop_handoff.open_local_export_file ~cancelled full_path)
                      with
                      | Some (Ok ()) -> Ok full_path
                      | Some (Error open_err) ->
                          Error
                            (Printf.sprintf "saved %s (open failed: %s)"
                               full_path open_err)
                      | None ->
                          Error
                            (Printf.sprintf "saved %s (open cancelled)"
                               full_path)
                    else Ok full_path
                | Error detail -> Error detail
              in
              match save_res with
              | Ok saved_path ->
                  let label =
                    if open_after then
                      Say.make
                        ~ko:("저장 및 열기: " ^ saved_path)
                        ~en:("Exported & opened: " ^ saved_path)
                    else
                      Say.make
                        ~ko:("저장됨: " ^ saved_path)
                        ~en:("Exported: " ^ saved_path)
                  in
                  Ui_bus.publish_stream_receipt t.Executor_state.bus
                    (Msg.Http_reply
                       {
                         epoch;
                         reply =
                           Msg.Reply_action_ack
                             {
                               label;
                               ack_scope = Msg.Ack_toast_only;
                               for_modal = None;
                               result = Ok ();
                             };
                       })
              | Error detail ->
                  Ui_bus.publish_stream_receipt t.Executor_state.bus
                    (Msg.Http_reply
                       {
                         epoch;
                         reply =
                           Msg.Reply_action_ack
                             {
                               label =
                                 Say.make ~ko:"아티팩트 내보내기"
                                   ~en:"Export artifact";
                               ack_scope = Msg.Ack_toast_only;
                               for_modal = None;
                               result =
                                 Error (Msg.Transport (Health.Other_io detail));
                             };
                       })))
  | Cmd.Upload_attachment_file { epoch; target; path } ->
      Executor_state.fork_safe t (fun () ->
          let ep = Executor_state.current_endpoint t in
          let fname = Some (Filename.basename path) in
          let res =
            match
              Http_client.upload_attachment_file ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~path ep
            with
            | Ok att -> Ok att
            | Error err -> Error (Http_client.http_error_to_string err)
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Attachment_uploaded { epoch; target; filename = fname; result = res }))
  | Cmd.Paste_clipboard_image { epoch; target } ->
      Executor_state.fork_safe t (fun () ->
          let res =
            match
              Desktop_handoff.run_cancellable_systhread ~closed:t.Executor_state.closed (fun ~cancelled ->
                  Clipboard.read_image ~cancelled ())
            with
            | None -> Error "clipboard read cancelled"
            | Some (Error err) -> Error (Clipboard.error_to_string err)
            | Some (Ok bytes) -> (
                let ep = Executor_state.current_endpoint t in
                match
                  Http_client.upload_attachment ~io:t.Executor_state.io ~clock:t.Executor_state.clock
                    ~filename:"clipboard.png" ~bytes ep
                with
                | Ok att -> Ok att
                | Error err -> Error (Http_client.http_error_to_string err))
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Attachment_uploaded
               { epoch; target; filename = Some "clipboard.png"; result = res }))
  | Cmd.Fetch_inspector_image { epoch; url; format_png } ->
      Executor_state.fork_safe t (fun () ->
          let ep = Executor_state.current_endpoint t in
          let probe = Probe.current_observation () in
          let fetch_path =
            inspector_fetch_path ~probe ~term_program:t.Executor_state.term_program
              ~in_tmux:t.Executor_state.in_tmux ~format_png url
          in
          let res =
            match
              Http_client.get_attachment_bytes ~io:t.Executor_state.io ~clock:t.Executor_state.clock
                ~timeout_sec:Cmd.inspector_image_timeout_sec ep ~path:fetch_path
            with
            | Error err -> Error (Http_client.http_error_to_string err)
            | Ok bytes ->
                let dims = Png_decode.image_dimensions bytes in
                let decoded = Some (Png_decode.decode_rgba bytes) in
                Ok (bytes, dims, decoded)
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Inspector_image_fetched { epoch; url; result = res }))
  | Cmd.Export_attachment { epoch; url; filename_stem; ext; open_after } ->
      Executor_state.fork_safe t (fun () ->
          let ep = Executor_state.current_endpoint t in
          let fetch_path =
            if Wire_attachment.is_attachment_path url then
              Wire_attachment.attachment_render_path ~download:true url
            else url
          in
          match
            Http_client.get_attachment_bytes ~io:t.Executor_state.io ~clock:t.Executor_state.clock ep
              ~path:fetch_path
          with
          | Error err ->
              Ui_bus.publish_stream_receipt t.Executor_state.bus
                (Msg.Http_reply
                   {
                     epoch;
                     reply =
                       Msg.Reply_action_ack
                         {
                           label =
                             Say.make ~ko:"첨부 파일 내보내기"
                               ~en:"Export attachment";
                           ack_scope = Msg.Ack_toast_only;
                           for_modal = None;
                           result = Error (Executor_http.msg_error_of_http err);
                         };
                   })
          | Ok bytes -> (
              let primary_dir =
                Desktop_handoff.resolve_artifact_export_dir ~base_path:t.Executor_state.cli.base_path ()
              in
              let fallback_dir =
                Filename.concat
                  (Filename.concat t.Executor_state.cli.base_path Common.masc_dirname)
                  "exports"
              in
              let id_hint = Filename.basename url in
              let fname =
                Desktop_handoff.build_artifact_export_filename ~filename_stem ~id:id_hint ~ext
              in
              let try_write_in dir =
                try
                  Fs_compat.mkdir_p dir;
                  let full_path = Filename.concat dir fname in
                  Eio_unix.run_in_systhread (fun () ->
                      try
                        match Fs_compat.save_file_atomic full_path bytes with
                        | Ok () -> Ok full_path
                        | Error detail -> Error detail
                      with
                      | Sys_error detail -> Error detail
                      | Unix.Unix_error (code, fn, arg) ->
                          Error
                            (Printf.sprintf "%s(%s): %s" fn arg
                               (Unix.error_message code)))
                with
                | Sys_error detail -> Error detail
                | Unix.Unix_error (code, fn, arg) ->
                    Error
                      (Printf.sprintf "%s(%s): %s" fn arg
                         (Unix.error_message code))
              in
              let write_res =
                match try_write_in primary_dir with
                | Ok _ as ok -> ok
                | Error _ when not (String.equal primary_dir fallback_dir) ->
                    try_write_in fallback_dir
                | Error _ as err -> err
              in
              let save_res =
                match write_res with
                | Error detail -> Error detail
                | Ok full_path ->
                    if open_after then
                      match
                        Desktop_handoff.run_cancellable_systhread ~closed:t.Executor_state.closed
                          (fun ~cancelled ->
                            Desktop_handoff.open_local_export_file ~cancelled full_path)
                      with
                      | Some (Ok ()) -> Ok full_path
                      | Some (Error open_err) ->
                          Error
                            (Printf.sprintf "saved %s (open failed: %s)"
                               full_path open_err)
                      | None ->
                          Error
                            (Printf.sprintf "saved %s (open cancelled)"
                               full_path)
                    else Ok full_path
              in
              match save_res with
              | Ok saved_path ->
                  let label =
                    if open_after then
                      Say.make
                        ~ko:(Printf.sprintf "외부 앱으로 열기: %s" saved_path)
                        ~en:(Printf.sprintf "Opened externally: %s" saved_path)
                    else
                      Say.make
                        ~ko:(Printf.sprintf "이미지 저장됨: %s" saved_path)
                        ~en:(Printf.sprintf "Saved image: %s" saved_path)
                  in
                  Ui_bus.publish_stream_receipt t.Executor_state.bus
                    (Msg.Http_reply
                       {
                         epoch;
                         reply =
                           Msg.Reply_action_ack
                             {
                               label;
                               ack_scope = Msg.Ack_toast_only;
                               for_modal = None;
                               result = Ok ();
                             };
                       })
              | Error detail ->
                  Ui_bus.publish_stream_receipt t.Executor_state.bus
                    (Msg.Http_reply
                       {
                         epoch;
                         reply =
                           Msg.Reply_action_ack
                             {
                               label =
                                 Say.make ~ko:"첨부 파일 내보내기"
                                   ~en:"Export attachment";
                               ack_scope = Msg.Ack_toast_only;
                               for_modal = None;
                               result =
                                 Error (Msg.Transport (Health.Other_io detail));
                             };
                       })))
  | Cmd.Play_media { epoch; source; mime_type; label } ->
      Executor_state.fork_safe t (fun () ->
          let emit_play_ack ~toast_label result =
            Ui_bus.publish_stream_receipt t.Executor_state.bus
              (Msg.Http_reply
                 {
                   epoch;
                   reply =
                     Msg.Reply_action_ack
                       {
                         label = toast_label;
                         ack_scope = Msg.Ack_toast_only;
                         for_modal = None;
                         result;
                       };
                 })
          in
          let ext_of_mime mime fallback_name =
            let mapped = Wire_attachment.extension_of_mime mime in
            if not (String.equal mapped ".bin") then mapped
            else
              let e = Filename.extension fallback_name in
              if String.equal e "" then ".bin" else e
          in
          let read_head_bytes path =
            try
              In_channel.with_open_bin path (fun ic ->
                  let buf = Bytes.create 512 in
                  let n = In_channel.input ic buf 0 512 in
                  Bytes.sub_string buf 0 n)
            with Sys_error _ | Unix.Unix_error _ -> ""
          in
          let prepared =
            match source with
            | `Local local_path ->
                let head =
                  Eio_unix.run_in_systhread (fun () ->
                      read_head_bytes local_path)
                in
                let eff_mime =
                  match Wire_attachment.sniff_mime head with
                  | Some m -> m
                  | None -> (
                      match mime_type with
                      | Some m -> Wire_attachment.normalize_mime m
                      | None -> "application/octet-stream")
                in
                Ok (local_path, false, eff_mime)
            | `Remote (url, name_hint) -> (
                let ep = Executor_state.current_endpoint t in
                let fetch_path =
                  if Wire_attachment.is_attachment_path url then
                    Wire_attachment.attachment_render_path ~download:true url
                  else url
                in
                match
                  Http_client.get_attachment_bytes ~io:t.Executor_state.io ~clock:t.Executor_state.clock ep
                    ~path:fetch_path
                with
                | Error err -> Error (Executor_http.msg_error_of_http err)
                | Ok bytes -> (
                    let eff_mime =
                      match Wire_attachment.sniff_mime bytes with
                      | Some m -> m
                      | None -> (
                          match mime_type with
                          | Some m -> Wire_attachment.normalize_mime m
                          | None -> "application/octet-stream")
                    in
                    let ext = ext_of_mime eff_mime name_hint in
                    let write_res =
                      Eio_unix.run_in_systhread (fun () ->
                          try
                            let tmp = Filename.temp_file "masc-media-" ext in
                            Out_channel.with_open_bin tmp (fun oc ->
                                Out_channel.output_string oc bytes);
                            Ok tmp
                          with
                          | Sys_error detail -> Error detail
                          | Unix.Unix_error (code, fn, arg) ->
                              Error
                                (Printf.sprintf "%s(%s): %s" fn arg
                                   (Unix.error_message code)))
                    in
                    match write_res with
                    | Ok tmp -> Ok (tmp, true, eff_mime)
                    | Error detail ->
                        Error (Msg.Transport (Health.Other_io detail))))
          in
          match prepared with
          | Error err ->
              emit_play_ack
                ~toast_label:(Say.make ~ko:"미디어 재생" ~en:"Play media")
                (Error err)
          | Ok (path, temp_cleanup, eff_mime) -> (
              match
                Eio_unix.run_in_systhread (fun () ->
                    Media_player.play_file t.Executor_state.media_player
                      ~base_path:t.Executor_state.cli.base_path ~temp_cleanup
                      ~mime_type:eff_mime ~label ~path ())
              with
              | Ok (Media_player.Playing shown) ->
                  emit_play_ack
                    ~toast_label:
                      (Say.make
                         ~ko:(Printf.sprintf "재생 중: %s (/stop 으로 중지)" shown)
                         ~en:(Printf.sprintf "Playing: %s (/stop to stop)" shown))
                    (Ok ())
              | Ok (Media_player.Opened_external shown) ->
                  emit_play_ack
                    ~toast_label:
                      (Say.make
                         ~ko:(Printf.sprintf "외부 플레이어로 열기: %s" shown)
                         ~en:(Printf.sprintf "Opened in external player: %s" shown))
                    (Ok ())
              | Ok (Media_player.Handoff_alphatex midi_path) -> (
                  let rendered =
                    Eio_unix.run_in_systhread (fun () ->
                        Fun.protect
                          ~finally:(fun () ->
                            if temp_cleanup then
                              remove_midi_temp_quietly midi_path)
                          (fun () ->
                            match Music_launch.executable () with
                            | Error detail -> Error detail
                            | Ok executable -> (
                                match Filename.temp_dir "masc-midi-play-" "" with
                                | exception Sys_error detail -> Error detail
                                | wav_dir -> (
                                    let wav_path =
                                      Filename.concat wav_dir "playback.wav"
                                    in
                                    let remove_wav_dir () =
                                      remove_midi_temp_quietly wav_path;
                                      (try Unix.rmdir wav_dir
                                       with Unix.Unix_error _ -> ())
                                    in
                                    match
                                      Music_launch.render_midi_wav ~executable
                                        ~midi_path ~wav_path
                                    with
                                    | Error detail ->
                                        remove_wav_dir ();
                                        Error detail
                                    | Ok () ->
                                        if Atomic.get t.Executor_state.closed then (
                                          remove_wav_dir ();
                                          Error "playback cancelled")
                                        else (
                                          match
                                            Media_player.play_file t.Executor_state.media_player
                                              ~base_path:t.Executor_state.cli.base_path
                                              ~temp_cleanup:true
                                              ~mime_type:"audio/wav" ~label
                                              ~path:wav_path ()
                                          with
                                          | Ok outcome -> Ok outcome
                                          | Error detail ->
                                              remove_wav_dir ();
                                              Error detail)))))
                  in
                  match rendered with
                  | Ok (Media_player.Playing shown) ->
                      emit_play_ack
                        ~toast_label:
                          (Say.make
                             ~ko:(Printf.sprintf "재생 중: %s (/stop 으로 중지)" shown)
                             ~en:(Printf.sprintf "Playing: %s (/stop to stop)" shown))
                        (Ok ())
                  | Ok (Media_player.Opened_external shown) ->
                      emit_play_ack
                        ~toast_label:
                          (Say.make
                             ~ko:(Printf.sprintf "외부 플레이어로 열기: %s" shown)
                             ~en:(Printf.sprintf "Opened in external player: %s" shown))
                        (Ok ())
                  | Ok (Media_player.Handoff_alphatex _) ->
                      emit_play_ack
                        ~toast_label:(Say.make ~ko:"미디어 재생" ~en:"Play media")
                        (Error
                           (Msg.Transport
                              (Health.Other_io
                                 "unexpected MIDI handoff for synthesized WAV")))
                  | Error detail ->
                      emit_play_ack
                        ~toast_label:(Say.make ~ko:"미디어 재생" ~en:"Play media")
                        (Error (Msg.Transport (Health.Other_io detail))))
              | Error detail ->
                  emit_play_ack
                    ~toast_label:(Say.make ~ko:"미디어 재생" ~en:"Play media")
                    (Error (Msg.Transport (Health.Other_io detail)))))
  | Cmd.Stop_media_playback ->
      let epoch = Atomic.get t.Executor_state.stream_epoch in
      Executor_state.fork_safe t (fun () ->
          let stopped =
            Eio_unix.run_in_systhread (fun () -> Media_player.stop t.Executor_state.media_player)
          in
          let label =
            match stopped with
            | Some shown ->
                Say.make
                  ~ko:(Printf.sprintf "재생 중지됨: %s" shown)
                  ~en:(Printf.sprintf "Stopped playback: %s" shown)
            | None ->
                Say.make ~ko:"재생 중인 미디어가 없습니다"
                  ~en:"No active media playback"
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Http_reply
               {
                 epoch;
                 reply =
                   Msg.Reply_action_ack
                     {
                       label;
                       ack_scope = Msg.Ack_toast_only;
                       for_modal = None;
                       result = Ok ();
                     };
               }))
  | Cmd.Open_memory_postcard { keeper; memory_id } ->
      let path = "/dashboard#/keepers/" ^ Wire_common.percent_encode keeper
                 ^ "/memory?postcard=" ^ Wire_common.percent_encode memory_id in
      execute t (Cmd.Open_external_url (Http_client.build_url (Executor_state.current_endpoint t) ~path))
  | Cmd.Open_external_url url ->
      if Desktop_handoff.is_safe_external_url url then
        Executor_state.fork_safe t (fun () ->
            match
              Desktop_handoff.run_cancellable_systhread ~closed:t.Executor_state.closed (fun ~cancelled ->
                  Desktop_handoff.open_url_sync ~cancelled url)
            with
            | Some (Ok ()) | None -> ()
            | Some (Error detail) ->
                Ui_bus.publish_stream_receipt t.Executor_state.bus
                  (Msg.Http_reply
                     {
                       epoch = Atomic.get t.Executor_state.stream_epoch;
                       reply =
                         Msg.Reply_action_ack
                           {
                             label =
                               Say.make ~ko:"외부 링크 열기"
                                 ~en:"Open external URL";
                             ack_scope = Msg.Ack_toast_only;
                             for_modal = None;
                             result =
                               Error (Msg.Transport (Health.Other_io detail));
                           };
                     }))
  | Cmd.Open_editor_escape_hatch target -> Terminal_handoff.execute_editor_escape_hatch t target
  | Cmd.Open_terminal_program program -> Terminal_handoff.execute_terminal_program t program
  | Cmd.Start_local_server -> Owned_local_server.execute_start_local_server t
  | Cmd.Restart_tui -> t.Executor_state.on_restart ()
  | Cmd.Quit reason -> t.Executor_state.on_quit reason

let execute_all t cmds = List.iter (execute t) (Cmd.flatten cmds)

let shutdown ?(preserve_owned_server = false) t =
  Atomic.set t.Executor_state.closed true;
  ignore (Atomic.fetch_and_add t.Executor_state.wiki_editor_gen 1 : int);
  ignore (Atomic.exchange t.Executor_state.pending_editor None : Executor_state.pending_editor option);
  Memory_diagram_render.cancel_active_memory_diagram t;
  Media_player.shutdown t.Executor_state.media_player;
  Voice_runner.stop t.Executor_state.voice_runner;
  Sse_hub.shutdown t.Executor_state.sse_hub;
  if not preserve_owned_server then
    match Atomic.exchange t.Executor_state.owned_server None with
    | Some owned -> Owned_local_server.stop_owned_server_async owned
    | None -> ()
