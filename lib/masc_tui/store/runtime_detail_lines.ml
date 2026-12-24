open Masc_tui_core
open Masc_tui_protocol

let addon_catalog_preview_lines ~width (p : Wire_runtime.addon_package_preview)
    : Detail_text.styled_line list =
  let w = max 20 width in
  let lines = ref [] in
  let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
  push (Printf.sprintf "%s (%s @ %s)" p.title p.id p.revision);
  push ("Manifest: " ^ p.manifest_path);
  push
    (Printf.sprintf "Category: %s · Execution: %s"
       (Option.value ~default:"uncategorized" p.ui_category)
       p.execution_kind);
  (match p.image_name, p.image_state with
  | Some img, Some st ->
      push (Printf.sprintf "Image: %s [%s]" img st)
  | Some img, None -> push ("Image: " ^ img)
  | None, Some st -> push ("Image state: " ^ st)
  | None, None -> ());
  Option.iter (fun d -> push ("Directory: " ^ d)) p.directory;
  if p.command <> [] then
    List.iter (fun s -> push s)
      (Detail_text.wrap_lines ~width:w
         ("Command: "
          ^ Chat_secrets.scrub_secrets_in_text (String.concat " " p.command)));
  push ~tone:Detail_text.Line_accent
    (Printf.sprintf "Exported tools (%d):" (List.length p.exported_tools));
  List.iter (fun t -> push ("  · " ^ t)) p.exported_tools;
  if p.contributions <> [] then (
    push ~tone:Detail_text.Line_accent
      (Printf.sprintf "Contributions (%d):" (List.length p.contributions));
    List.iter (fun c -> push ("  · " ^ c)) p.contributions);
  List.rev !lines

let preset_runtime_warning_say : Wire_runtime.preset_runtime_warning -> Say.t =
  let of_server = Chat_secrets.scrub_secrets_in_text in
  function
  | Preset_disk_unconfirmed detail ->
      let detail = of_server detail in
      Say.make
        ~ko:("runtime.toml 이 디스크에 남았는지 확인하지 못했습니다: " ^ detail)
        ~en:("Whether runtime.toml reached the disk is not known: " ^ detail)
  | Preset_commit_warning { code; detail } ->
      Say.literal (Printf.sprintf "%s: %s" code (of_server detail))
  | Preset_jobs_kept reason ->
      let reason = of_server reason in
      Say.make
        ~ko:("내부 작업은 이전 설정으로 돕니다: " ^ reason)
        ~en:("Internal jobs go by the settings from before: " ^ reason)
  | Preset_jobs_idle reason ->
      let reason = of_server reason in
      Say.make
        ~ko:("내부 작업은 아직 돌지 않습니다: " ^ reason)
        ~en:("No internal job runs yet: " ^ reason)

let preset_restored_lines (rep : Wire_runtime.preset_restore_report) =
  let runtime, warnings =
    match rep.runtime_outcome with
    | Wire_runtime.Preset_runtime_unchanged ->
        (Say.make ~ko:"그대로" ~en:"unchanged", [])
    | Wire_runtime.Preset_runtime_committed { comments_lost; warnings } ->
        ( Say.make ~ko:"바뀜" ~en:"changed"
        , (if comments_lost then
            [
              ( Detail_text.Line_warn
              , Say.make
                  ~ko:
                    "다시 쓴 설정 안의 주석은 파일에서 사라졌습니다. 되돌려도 \
                     돌아오지 않습니다."
                  ~en:
                    "Comments inside the settings that were rewritten are gone \
                     from the file. Taking the restore back does not bring them \
                     back." );
            ]
          else [])
          @ List.map
              (fun warning -> (Detail_text.Line_warn, preset_runtime_warning_say warning))
              warnings )
  in
  let applied =
    Say.make
      ~ko:
        (Printf.sprintf "복원했습니다: 오버라이드 %d · 지침 %d · runtime.toml %s · 백업 %s"
           rep.overrides_applied_count rep.instructions_applied_count
           runtime.Say.ko rep.autosave)
      ~en:
        (Printf.sprintf
           "Restored: %d overrides · %d instructions · runtime.toml %s · backup \
            %s"
           rep.overrides_applied_count rep.instructions_applied_count
           runtime.Say.en rep.autosave)
  in
  let skipped =
    match rep.skipped with
    | [] -> []
    | _ :: _ as skipped ->
        (Detail_text.Line_warn, Say.make ~ko:"건너뛴 것:" ~en:"Skipped:")
        :: List.map
             (fun (key, reason) ->
               ( Detail_text.Line_warn
               , Say.literal
                   (Printf.sprintf "  %s: %s" key
                      (Chat_secrets.scrub_secrets_in_text reason)) ))
             skipped
  in
  ((Detail_text.Line_ok, applied) :: warnings) @ skipped

let runtime_pp_detail_lines ~width (m : Model.t) : Detail_text.styled_line list =
  let w = max 1 width in
  let rt = m.runtime in
  let lang = m.lang in
  let folded =
    Model.equal_fold_mode m.nav.detail_payload_fold Model.Fold_compact
  in
  let lines = ref [] in
  let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
  let push_all ?(tone = Detail_text.Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let push_kv ?(tone = Detail_text.Line_plain) ~prefix s =
    push_all ~tone (Detail_text.wrap_prefixed_lines ~width:w ~prefix s)
  in
  (match rt.pp_section with
  | Runtime_store.Sec_prompts -> (
      match Runtime_store.selected_prompt_item rt with
      | None ->
          push
            (Say.resolve lang
               (Say.make ~ko:"선택된 프롬프트가 없습니다"
                  ~en:"No prompt selected"))
      | Some p ->
          let vars =
            if p.template_variables = [] then "none"
            else String.concat ", " p.template_variables
          in
          push_kv ~prefix:"Key: "
            (Printf.sprintf "%s · Source: %s%s" p.key p.source
               (if p.override_default_moved then " [DEFAULT MOVED]" else ""));
          push_kv ~prefix:"Category: "
            (Printf.sprintf "%s · Surface: %s · Vars: %s" p.category
               p.operator_surface vars);
          push_kv ~prefix:"Description: "
            (Chat_secrets.scrub_secrets_in_text p.description);
          let body_wrapped =
            String.split_on_char '\n'
              (Chat_secrets.scrub_secrets_in_text p.effective)
            |> List.concat_map (Detail_text.wrap_lines ~width:w)
          in
          let body_n = List.length body_wrapped in
          if folded && body_n > 20 then (
            push ~tone:Detail_text.Line_section "Effective Prompt Body";
            push_all (Detail_text.take_n 16 body_wrapped);
            push_all ~tone:Detail_text.Line_accent
              (Detail_text.wrap_lines ~width:w
                 (Say.resolve lang
                    (Say.make
                       ~ko:
                         (Printf.sprintf "▸ … +%d줄 더 있음 — [Space] 펼치기"
                            (body_n - 16))
                       ~en:
                         (Printf.sprintf "▸ … +%d more lines — [Space] expand"
                            (body_n - 16))))))
          else (
            push ~tone:Detail_text.Line_section
              (if body_n > 20 then
                 Say.resolve lang
                   (Say.make
                      ~ko:
                        (Printf.sprintf "▾ Effective Prompt Body (%d줄 · [Space] 접기)"
                           body_n)
                      ~en:
                        (Printf.sprintf
                           "▾ Effective Prompt Body (%d lines · [Space] fold)"
                           body_n))
               else "Effective Prompt Body");
            push_all body_wrapped))
  | Runtime_store.Sec_presets -> (
      match Runtime_store.selected_preset_manifest rt with
      | None ->
          push
            (Say.resolve lang
               (Say.make ~ko:"선택된 프리셋이 없습니다 ([n]으로 생성)"
                  ~en:"No preset selected (press [n] to create)"))
      | Some pm -> (
          push_kv ~prefix:"Preset: "
            (Printf.sprintf "%s (%s)" pm.name pm.created_at);
          push_kv ~prefix:"Description: "
            (Chat_secrets.scrub_secrets_in_text pm.description);
          push_all
            (Detail_text.wrap_lines ~width:w
               (Printf.sprintf
                  "Overrides: %d · Keepers: %d · Assignments: %d · Lanes: %d"
                  pm.override_count (List.length pm.keepers) pm.assignment_count
                  pm.lane_count));
          let detail = Runtime_store.preset_detail_for ~name:pm.name rt in
          (match rt.preset_restore with
          | Some (name, restore) when String.equal name pm.name ->
              List.iter
                (fun (tone, say) ->
                  push_all ~tone (Detail_text.wrap_lines ~width:w (Say.resolve lang say)))
                (match restore with
                | Runtime_store.Restore_asked when Option.is_none detail -> []
                | Runtime_store.Restore_asked ->
                    [
                      ( Detail_text.Line_warn
                      , Say.make
                          ~ko:"[a] 를 한 번 더 누르면 복원합니다 · [Esc] 취소"
                          ~en:"Press [a] again to restore · [Esc] to cancel" );
                    ]
                | Runtime_store.Restore_sent ->
                    [
                      ( Detail_text.Line_plain
                      , Say.make
                          ~ko:"복원하는 중입니다. 서버의 답을 기다립니다"
                          ~en:"Restoring. Waiting for the server to answer" );
                    ]
                | Runtime_store.Restore_failed reason ->
                    [
                      ( Detail_text.Line_error
                      , Say.make
                          ~ko:("복원하지 못했습니다: " ^ reason)
                          ~en:("The restore failed: " ^ reason) );
                    ]
                | Runtime_store.Restore_unknown reason ->
                    [
                      ( Detail_text.Line_warn
                      , Say.make
                          ~ko:("복원됐는지 알 수 없습니다: " ^ reason)
                          ~en:("Whether it was restored is not known: " ^ reason) );
                      ( Detail_text.Line_plain
                      , Say.make
                          ~ko:
                            ("서버가 아직 복원하는 중일 수 있습니다. [r] 로 다시 \
                              읽으세요. 아래 saved_settings 가 matches 면 \
                              복원됐습니다. differs 여도 복원됐을 수 있습니다. \
                              목록의 _autosave 가 「state before restoring "
                            ^ pm.name
                            ^ "」이고 방금 만들어졌으면 복원은 이미 시작됐습니다. \
                               그때 또 복원하면 복원 전 상태가 없어집니다")
                          ~en:
                            ("The server may still be at work. Press [r] to read \
                              again. It is restored when saved_settings below \
                              says matches, and may be when it says differs. If \
                              _autosave in the list was made just now and is the \
                              state before restoring "
                            ^ pm.name
                            ^ ", the restore has begun, and another one would \
                               leave nothing of the state from before") );
                    ]
                | Runtime_store.Restore_unread reason ->
                    [
                      ( Detail_text.Line_warn
                      , Say.make
                          ~ko:
                            ("복원했습니다. 답을 읽지 못해서 무엇을 건너뛰었는지는 \
                              알 수 없습니다: " ^ reason)
                          ~en:
                            ("Restored. What it skipped is not known, since the \
                              answer could not be read: " ^ reason) );
                    ]
                | Runtime_store.Restore_done report ->
                    preset_restored_lines report)
          | Some _ | None -> ());
          match detail with
          | None -> (
              push "";
              match rt.preset_detail with
              | Observed.Loading _ ->
                  push
                    (Say.resolve lang
                       (Say.make ~ko:"프리셋 상세 불러오는 중…"
                          ~en:"Loading preset detail…"))
              | Observed.Failed { reason; _ } ->
                  push_all ~tone:Detail_text.Line_error
                    (Detail_text.wrap_lines ~width:w
                       (Say.resolve lang
                          (Say.make
                             ~ko:
                               ("프리셋 상세 조회 실패: "
                               ^ Chat_secrets.scrub_secrets_in_text reason)
                             ~en:
                               ("Preset detail failed: "
                               ^ Chat_secrets.scrub_secrets_in_text reason))))
              | Observed.Value _ | Observed.Absent | Observed.Unreported ->
                  push
                    (Say.resolve lang
                       (Say.make ~ko:"[Enter]를 눌러 상세 diff 로드"
                          ~en:"Press [Enter] to load full preset diff")))
          | Some d ->
              push ~tone:Detail_text.Line_section "Saved Settings & Default Comparison";
              push_kv ~prefix:"  saved_settings: "
                (Printf.sprintf "%s%s" d.saved_settings_status
                   (match d.saved_settings_reason with
                   | Some r ->
                       " (" ^ Chat_secrets.scrub_secrets_in_text r ^ ")"
                   | None -> ""));
              push_kv ~prefix:"  default_prompts: "
                (Printf.sprintf "%s (%d changes)" d.default_prompts_status
                   d.default_prompts_changes_count);
              push_kv ~prefix:"  directory: " d.directory;
              push ~tone:Detail_text.Line_section "Prompt Overrides";
              push_all
                (Detail_text.wrap_lines ~width:w
                   (if d.override_keys = [] then "  none"
                    else "  " ^ String.concat ", " d.override_keys));
              push ~tone:Detail_text.Line_section "Keeper Instructions";
              push_all
                (Detail_text.wrap_lines ~width:w
                   (if d.keeper_files = [] then "  none"
                    else "  " ^ String.concat ", " d.keeper_files));
              push ~tone:Detail_text.Line_section "Exact Lanes";
              push_all
                (Detail_text.wrap_lines ~width:w
                   (if d.lane_ids = [] then "  none"
                    else "  " ^ String.concat ", " d.lane_ids));
              (match d.jobs_back_to_default with
              | Some [] -> ()
              | Some (_ :: _ as jobs) ->
                  push_all
                    (Detail_text.wrap_lines ~width:w
                       (Say.resolve lang
                          (Say.make
                             ~ko:"  복원하면 이 프리셋에 없는 작업의 설정을 지웁니다:"
                             ~en:"  a restore takes out the settings of the jobs the preset does not hold:")));
                  List.iter
                    (fun ({ job; on_now; lacks } :
                           Wire_runtime.preset_job_back_to_default) ->
                      let tone, words =
                        match (lacks, on_now) with
                        | None, true ->
                            ( Detail_text.Line_plain
                            , Say.make ~ko:"기본 순서를 따릅니다"
                                ~en:"follows the default order" )
                        | None, false ->
                            ( Detail_text.Line_warn
                            , Say.make
                                ~ko:"지금 꺼져 있고, 복원하면 다시 켜집니다"
                                ~en:"is off now and runs again" )
                        | Some Wire_runtime.Lacks_output_limit, (true | false) ->
                            ( Detail_text.Line_warn
                            , Say.make
                                ~ko:"답 길이 한도가 없어 돌지 않습니다"
                                ~en:"has no output limit then, so it does not run" )
                        | Some Wire_runtime.Lacks_model, (true | false) ->
                            ( Detail_text.Line_warn
                            , Say.make
                                ~ko:"따를 기본 순서가 없어 돌지 않습니다"
                                ~en:
                                  "has no default order to follow, so it does \
                                   not run" )
                        | Some Wire_runtime.Lacks_able_account, (true | false) ->
                            ( Detail_text.Line_warn
                            , Say.make
                                ~ko:
                                  "기본 순서에 이 일을 할 수 있는 계정이 없어 돌지 \
                                   않습니다"
                                ~en:
                                  "does not run, since no account of the \
                                   default order can do it" )
                      in
                      push_all ~tone
                        (Detail_text.wrap_lines ~width:w
                           (Printf.sprintf "    %s: %s" job
                              (Say.resolve lang words))))
                    jobs
              | None ->
                  push_all
                    (Detail_text.wrap_lines ~width:w
                       (Say.resolve lang
                          (Say.make
                             ~ko:"  지금 runtime.toml 로는, 복원하면 기본으로 돌아갈 작업을 알 수 없습니다"
                             ~en:"  the jobs a restore sends back to the default cannot be told from runtime.toml as it is"))));
              List.iter
                (fun (k, r) ->
                  push_kv ~prefix:"  assign " (Printf.sprintf "@%s -> %s" k r))
                (Detail_text.take_n 12 d.assignments)))
  | Runtime_store.Sec_params -> (
      match Runtime_store.selected_runtime_param rt with
      | None ->
          push
            (Say.resolve lang
               (Say.make ~ko:"선택된 파라미터가 없습니다"
                  ~en:"No runtime parameter selected"))
      | Some p ->
          push_kv ~prefix:"Param: "
            (Printf.sprintf "%s (%s)" p.key
               (if p.has_override then "overridden" else "default"));
          push_kv ~prefix:"Current: "
            (Chat_secrets.scrub_secrets_in_text
               (Yojson.Safe.to_string p.current));
          push_kv ~prefix:"Default: "
            (Chat_secrets.scrub_secrets_in_text
               (Yojson.Safe.to_string p.default));
          push_kv ~prefix:"Type: " (Option.value p.value_type ~default:"unknown");
          push_kv ~prefix:"Choices: "
            (if p.choices = [] then "free-form"
             else String.concat ", " p.choices);
          push_kv ~prefix:"Description: "
            (Chat_secrets.scrub_secrets_in_text
               (Option.value p.description ~default:"—")))
  | Runtime_store.Sec_async_requests -> (
      (match Observed.to_option rt.async_requests with
      | Some { state = Wire_runtime.Async_ready c; _ } ->
          push_all
            (Detail_text.wrap_lines ~width:w
               (Printf.sprintf
                  "Broker: ready · active=%d · runtime_owned=%d · unknown=%d · errors=%d"
                  c.active c.runtime_owned c.ownership_unknown
                  c.record_errors_count))
      | Some
          {
            state = Wire_runtime.Async_unavailable { status; error_detail };
            _;
          } ->
          push_all
            (Detail_text.wrap_lines ~width:w
               (Printf.sprintf "Broker: %s (counts unavailable)" status));
          Option.iter
            (fun e ->
              push_kv ~tone:Detail_text.Line_error ~prefix:"Error: "
                (Chat_secrets.scrub_secrets_in_text e))
            error_detail
      | None -> ());
      match Runtime_store.selected_async_request rt with
      | None -> (
          match Observed.to_option rt.async_requests with
          | Some { state = Wire_runtime.Async_unavailable _; _ } ->
              push_all
                (Detail_text.wrap_lines ~width:w
                   (Say.resolve lang
                      (Say.make
                         ~ko:"비동기 브로커 미가용 — 활성 요청 수 미보고"
                         ~en:
                           "Async broker unavailable — request counts not reported")))
          | Some { state = Wire_runtime.Async_ready _; _ } | None ->
              push
                (Say.resolve lang
                   (Say.make ~ko:"활성 비동기 요청 없음"
                      ~en:"No active async requests")))
      | Some r -> (
          push ~tone:Detail_text.Line_section "Request Detail";
          push_kv ~prefix:"Request ID: " r.request_id;
          push_kv ~prefix:"Keeper: "
            (Printf.sprintf "@%s · Submitted By: %s" r.keeper_name
               r.submitted_by);
          push_kv ~prefix:"Status: "
            (Printf.sprintf "%s · Ownership: %s" r.status
               (Option.value r.worker_ownership ~default:"—"));
          push_kv ~prefix:"Elapsed: "
            (Printf.sprintf "%s · Ok: %s"
               (match r.elapsed_sec with
               | Some s -> Printf.sprintf "%.1fs" s
               | None -> "—")
               (match r.ok with
               | Some true -> "true"
               | Some false -> "false"
               | None -> "pending"));
          match r.result_preview with
          | None -> ()
          | Some pv ->
              let pv_wrapped =
                String.split_on_char '\n'
                  (Chat_secrets.scrub_secrets_in_text pv)
                |> List.concat_map (Detail_text.wrap_lines ~width:w)
              in
              let pv_n = List.length pv_wrapped in
              if folded && pv_n > 16 then (
                push ~tone:Detail_text.Line_section "Result Preview";
                push_all (Detail_text.take_n 12 pv_wrapped);
                push_all ~tone:Detail_text.Line_accent
                  (Detail_text.wrap_lines ~width:w
                     (Say.resolve lang
                        (Say.make
                           ~ko:
                             (Printf.sprintf "▸ … +%d줄 더 있음 — [Space] 펼치기"
                                (pv_n - 12))
                           ~en:
                             (Printf.sprintf
                                "▸ … +%d more lines — [Space] expand" (pv_n - 12))))))
              else (
                push ~tone:Detail_text.Line_section
                  (if pv_n > 16 then
                     Say.resolve lang
                       (Say.make
                          ~ko:
                            (Printf.sprintf "▾ Result Preview (%d줄 · [Space] 접기)"
                               pv_n)
                          ~en:
                            (Printf.sprintf
                               "▾ Result Preview (%d lines · [Space] fold)" pv_n))
                   else "Result Preview");
                push_all pv_wrapped))));
  List.rev !lines
