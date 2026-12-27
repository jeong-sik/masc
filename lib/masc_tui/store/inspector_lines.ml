open Masc_tui_core
open Masc_tui_protocol

let tool_inspector_lines ~width ~theme (m : Model.t) ~tool_name :
    Detail_text.styled_line list =
  let w = max 1 width in
  let rt = m.runtime in
  let lang = m.lang in
  let folded = Model.equal_fold_mode m.nav.inspector_fold Model.Fold_compact in
  let entry_opt = Runtime_tools_store.tool_entry ~name:tool_name rt in
  let schema_opt = Runtime_mcp_store.mcp_tool_schema_for ~name:tool_name rt in
  let lines = ref [] in
  let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
  let push_all ?(tone = Detail_text.Line_plain) xs =
    List.iter (fun s -> push ~tone s) xs
  in
  let push_kv ?(tone = Detail_text.Line_plain) ~prefix s =
    push_all ~tone (Detail_text.wrap_prefixed_lines ~width:w ~prefix s)
  in
  let access_unreadable (e : Wire_tool_catalog.tool_catalog_entry) =
    let unreadable = function
      | Wire_tool_catalog.Field_unreadable _ -> true
      | Wire_tool_catalog.Field_reported _ | Wire_tool_catalog.Field_not_reported -> false
    in
    unreadable e.required_permission || unreadable e.visibility
  in
  let push_access (e : Wire_tool_catalog.tool_catalog_entry) =
    let field_s to_string = function
      | Wire_tool_catalog.Field_reported value -> to_string value
      | Wire_tool_catalog.Field_not_reported -> "—"
      | Wire_tool_catalog.Field_unreadable message ->
          "ERR (" ^ Masc_tui_core.Text_util.sanitize_single_line message ^ ")"
    in
    let tone = if access_unreadable e then Detail_text.Line_warn else Detail_text.Line_plain in
    push_kv ~tone ~prefix:"Access: "
      (Printf.sprintf "Catalog permission=%s · Catalog visibility=%s"
         (field_s Masc_domain.permission_to_string e.required_permission)
         (field_s Wire_tool_catalog.tool_visibility_to_wire e.visibility))
  in
  (match entry_opt with
  | None -> push_kv ~prefix:"Tool: " tool_name
  | Some e ->
      let direct_s =
        match e.direct_call_allowed with
        | Some true -> "yes"
        | Some false -> "no"
        | None -> "—"
      in
      let surf_s =
        if e.surfaces = [] then "—" else String.concat ", " e.surfaces
      in
      let pub_s =
        if e.public_names = [] then "—" else String.concat ", " e.public_names
      in
      push_kv ~prefix:"Surface: "
        (Printf.sprintf "%s · Direct=%s · Public: %s" surf_s direct_s pub_s);
      if not (String.equal e.name e.backend_name) then
        push_kv ~prefix:(Say.resolve lang (Say.make ~ko:"실행 도구 " ~en:"Backend ")) e.backend_name;
      Option.iter (fun (s : Wire_tool_catalog.tool_observation) ->
        push_kv ~prefix:(Say.resolve lang (Say.make ~ko:"지연 시간 표본 " ~en:"Timed calls "))
          (Printf.sprintf "%d/%d" s.duration_observed_count s.calls))
        e.observation;
      if e.doc_refs <> [] then
        push_kv ~prefix:"Docs: " (String.concat ", " e.doc_refs);
      if access_unreadable e then push_access e);
  (match schema_opt with
  | Some s ->
      let req_s =
        if s.required_params = [] then "none"
        else String.concat ", " s.required_params
      in
      let all_s =
        if s.param_names = [] then "{}"
        else String.concat ", " s.param_names
      in
      let full_s = Printf.sprintf "req=[%s] · params=[%s]" req_s all_s in
      let param_n = List.length s.param_names in
      let req_n = List.length s.required_params in
      let is_long_schema =
        param_n > 6
        || Masc_tui_term.Grapheme.display_width full_s > max 1 (w - 8)
      in
      if folded && is_long_schema then
        push_all ~tone:Detail_text.Line_accent
          (Detail_text.wrap_lines ~width:w
             (Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf
                        "▸ Schema: %d개 파라미터 (필수 %d개) — [Space] 펼치기"
                        param_n req_n)
                   ~en:
                     (Printf.sprintf
                        "▸ Schema: %d params (req: %d) — [Space] expand"
                        param_n req_n))))
      else (
        if is_long_schema then
          push ~tone:Detail_text.Line_section
            (Say.resolve lang
               (Say.make
                  ~ko:
                    (Printf.sprintf "▾ Schema (%d개 파라미터 · [Space] 접기)"
                       param_n)
                  ~en:
                    (Printf.sprintf "▾ Schema (%d params · [Space] fold)"
                       param_n)));
        push_kv ~prefix:"Schema: " full_s)
  | None -> ());
  (match rt.mcp_call_result with
  | Observed.Loading _ ->
      push_kv ~prefix:"MCP Run: "
        (Say.resolve lang (Say.make ~ko:"실행 중…" ~en:"Executing…"))
  | Observed.Failed { reason; _ } ->
      push_kv ~tone:Detail_text.Line_error ~prefix:"MCP Err: "
        (Chat_secrets.scrub_secrets_in_text reason)
  | Observed.Value { data = res; _ } when String.equal res.tool_name tool_name ->
      let out_body =
        match (res.raw_error, res.content_texts, res.structured_json) with
        | Some e, _, _ -> "ERR: " ^ Chat_secrets.scrub_secrets_in_text e
        | None, (_ :: _ as texts), _ ->
            let prefix = if res.is_error then "ERR: " else "OK: " in
            prefix
            ^ Chat_secrets.scrub_secrets_in_text (String.concat "\n" texts)
        | None, [], Some j ->
            let prefix = if res.is_error then "ERR: " else "OK: " in
            prefix
            ^ Chat_secrets.scrub_secrets_in_text
                (Yojson.Safe.pretty_to_string j)
        | None, [], None -> if res.is_error then "ERR" else "OK (empty)"
      in
      let wrapped_out =
        Detail_text.wrap_prefixed_lines ~width:w ~prefix:"MCP Out: " out_body
      in
      let total_out = List.length wrapped_out in
      let out_tone = if res.is_error then Detail_text.Line_error else Detail_text.Line_plain in
      if folded && total_out > 6 then (
        push_all ~tone:out_tone (List.take 6 wrapped_out);
        push_all ~tone:Detail_text.Line_accent
          (Detail_text.wrap_lines ~width:w
             (Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf
                        "  ▸ … +%d줄 더 있음 — [Space] 펼치기"
                        (total_out - 6))
                   ~en:
                     (Printf.sprintf
                        "  ▸ … +%d more lines — [Space] expand"
                        (total_out - 6))))))
      else (
        if total_out > 6 then
          push ~tone:Detail_text.Line_section
            (Say.resolve lang
               (Say.make
                  ~ko:(Printf.sprintf "▾ MCP Out (%d줄 · [Space] 접기)" total_out)
                  ~en:
                    (Printf.sprintf "▾ MCP Out (%d lines · [Space] fold)"
                       total_out)));
        push_all ~tone:out_tone wrapped_out)
  | Observed.Value _ | Observed.Absent | Observed.Unreported -> ());
  (match entry_opt with
  | Some e when not (access_unreadable e) -> push_access e
  | Some _ | None -> ());
  let desc_opt =
    match entry_opt with
    | Some e when Option.is_some e.description -> e.description
    | Some _ | None -> Option.bind schema_opt (fun s -> s.description)
  in
  (match desc_opt with
  | Some desc when not (String.equal (String.trim desc) "") ->
      let md_lines = Masc_tui_ui.Markdown.render_lines ~width:w ~theme desc in
      List.iter
        (fun (rl : Masc_tui_ui.Markdown.rendered_line) ->
          let txt =
            rl.spans
            |> List.map (fun (sp : Masc_tui_ui.Markdown.styled_span) -> sp.text)
            |> String.concat ""
          in
          push txt)
        md_lines
  | Some _ | None -> ());
  List.rev !lines

let skill_inspector_lines ~width (m : Model.t) ~reference : Detail_text.styled_line list =
  let w = max 1 width in
  let rt = m.runtime in
  let lang = m.lang in
  let folded = Model.equal_fold_mode m.nav.inspector_fold Model.Fold_compact in
  match Runtime_skills_store.skill_editor_loaded_for ~reference rt with
  | None -> []
  | Some loaded ->
      let lines = ref [] in
      let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
      let push_all ?(tone = Detail_text.Line_plain) xs =
        List.iter (fun s -> push ~tone s) xs
      in
      let sources_s =
        match Observed.to_option rt.skill_editor_sources with
        | Some (_ :: _ as xs) -> String.concat ", " xs
        | Some [] | None -> "—"
      in
      let tools_s =
        match Observed.to_option rt.skill_editor_tools with
        | Some xs -> Int.to_string (List.length xs)
        | None -> "—"
      in
      let access_s = Wire_skills.skill_access_to_string loaded.access in
      let stale = Observed.is_stale rt.skill_editor_loaded in
      if stale then
        push_all ~tone:Detail_text.Line_warn
          (Detail_text.wrap_lines ~width:w
             (Say.resolve lang
                (Say.make ~ko:"이전 원문입니다. 최신 판을 다시 확인하세요."
                   ~en:"Showing an older read. Refresh to check the current Skill.")));
      let history = Option.bind rt.last_skill_write (fun receipt ->
          Wire_skills.history_for_reference ~stale receipt.status loaded.reference_json)
      in
      (match history with
       | Some history ->
           let origin =
             match history.root with
             | Workspace_root -> Say.make ~ko:"작업 공간" ~en:"workspace"
             | Source_root ->
                 let source = history.previous.identity.source_id in
                 Say.make ~ko:(source ^ " 소스 폴더") ~en:(source ^ " source folder")
           in
           let label = Say.resolve lang (Say.make ~ko:"편집 전 보관한 원문" ~en:"Text archived before editing") in
           push_all ~tone:Detail_text.Line_accent
             (Detail_text.wrap_lines ~width:w (label ^ " · " ^ Say.resolve lang origin));
           push_all (Detail_text.wrap_lines ~width:w history.path)
       | None -> ());
      if folded then
        push_all ~tone:Detail_text.Line_accent
          (Detail_text.wrap_lines ~width:w
             (Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf
                        "▸ %s · %s · rev=%s · 소스=%s · 도구 %s개 ([Space] 상세)"
                        loaded.reference access_s loaded.snapshot_revision
                        sources_s tools_s)
                   ~en:
                     (Printf.sprintf
                        "▸ %s · %s · rev=%s · sources=%s · %s tools ([Space] details)"
                        loaded.reference access_s loaded.snapshot_revision
                        sources_s tools_s))))
      else (
        push_all
          (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"Reference: "
             (Printf.sprintf "%s · Access: %s · Rev: %s" loaded.reference
                access_s loaded.snapshot_revision));
        push_all
          (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"Writable Sources: "
             (Printf.sprintf "%s · Authoring Tools: %s" sources_s tools_s)));
      (match Observed.to_option rt.skill_editor_preview with
      | None -> ()
      | Some pv ->
          push ~tone:Detail_text.Line_section "Preview";
          if pv.diagnostics = [] then
            push_all (Detail_text.wrap_lines ~width:w "  preview: valid (0 diagnostics)")
          else
            let diag_n = List.length pv.diagnostics in
            let shown_diags =
              if folded && diag_n > 6 then List.take 4 pv.diagnostics
              else pv.diagnostics
            in
            List.iter
              (fun d ->
                push_all ~tone:Detail_text.Line_warn
                  (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"  [DIAG] "
                     (Chat_secrets.scrub_secrets_in_text d)))
              shown_diags;
            if folded && diag_n > 6 then
              push_all ~tone:Detail_text.Line_accent
                (Detail_text.wrap_lines ~width:w
                   (Say.resolve lang
                      (Say.make
                         ~ko:
                           (Printf.sprintf
                              "  ▸ … +%d개 진단 더 있음 — [Space] 펼치기"
                              (diag_n - 4))
                         ~en:
                           (Printf.sprintf
                              "  ▸ … +%d more diagnostics — [Space] expand"
                              (diag_n - 4))))));
      push ~tone:Detail_text.Line_section "SKILL.md Source";
      let clean_src = Chat_secrets.scrub_secrets_in_text loaded.source_text in
      List.iter
        (fun raw_ln -> push_all (Detail_text.wrap_lines ~width:w raw_ln))
        (String.split_on_char '\n' clean_src);
      List.rev !lines

let exact_run_inspector_lines ~width (m : Model.t) ~run_id : Detail_text.styled_line list =
  let w = max 1 width in
  let lang = m.lang in
  let folded = Model.equal_fold_mode m.nav.inspector_fold Model.Fold_compact in
  match Runtime_lane_runs_store.exact_run_detail_for ~run_id m.runtime with
  | None -> []
  | Some detail ->
      let lines = ref [] in
      let push ?(tone = Detail_text.Line_plain) s = lines := Detail_text.styled_line ~tone s :: !lines in
      let push_all ?(tone = Detail_text.Line_plain) xs =
        List.iter (fun s -> push ~tone s) xs
      in
      let opt_s = function Some s -> s | None -> "—" in
      let elapsed_s =
        match detail.elapsed_s with
        | Some e -> Printf.sprintf "%.2fs" e
        | None -> "—"
      in
      push_all
        (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"Run ID: "
           (Printf.sprintf "%s · Kind: %s · Lane: %s" detail.run_id
              detail.run_kind detail.lane));
      push_all
        (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"Status: "
           (Printf.sprintf "%s · Elapsed: %s · Slot: %s" detail.status elapsed_s
              (opt_s detail.selected_slot)));
      push_all
        (Detail_text.wrap_prefixed_lines ~width:w ~prefix:"Subject: "
           (Printf.sprintf "%s · Actor: %s · Skill Evidence: %s"
              (opt_s detail.subject_id) (opt_s detail.actor)
              (opt_s detail.skill_evidence_state)));
      let push_json_section ~always_fold_when_compact heading j_opt =
        match j_opt with
        | None -> ()
        | Some j ->
            let pretty =
              Chat_secrets.scrub_secrets_in_text
                (Yojson.Safe.pretty_to_string j)
            in
            let wrapped =
              String.split_on_char '\n' pretty
              |> List.concat_map (Detail_text.wrap_lines ~width:w)
            in
            let n = List.length wrapped in
            if always_fold_when_compact && folded then (
              push ~tone:Detail_text.Line_section heading;
              push_all ~tone:Detail_text.Line_accent
                (Detail_text.wrap_lines ~width:w
                   (Say.resolve lang
                      (Say.make
                         ~ko:
                           (Printf.sprintf
                              "▸ %s (%d줄 접힘) — [Space] 펼치기" heading n)
                         ~en:
                           (Printf.sprintf
                              "▸ %s (%d lines folded) — [Space] expand" heading
                              n)))))
            else if folded && n > 16 then (
              push ~tone:Detail_text.Line_section heading;
              push_all (List.take 12 wrapped);
              push_all ~tone:Detail_text.Line_accent
                (Detail_text.wrap_lines ~width:w
                   (Say.resolve lang
                      (Say.make
                         ~ko:
                           (Printf.sprintf
                              "▸ … +%d줄 더 있음 — [Space] 펼치기" (n - 12))
                         ~en:
                           (Printf.sprintf
                              "▸ … +%d more lines — [Space] expand" (n - 12))))))
            else (
              let hdr =
                if always_fold_when_compact || n > 16 then
                  Say.resolve lang
                    (Say.make
                       ~ko:(Printf.sprintf "▾ %s (%d줄 · [Space] 접기)" heading n)
                       ~en:
                         (Printf.sprintf "▾ %s (%d lines · [Space] fold)"
                            heading n))
                else heading
              in
              push ~tone:Detail_text.Line_section hdr;
              push_all wrapped)
      in
      push_json_section ~always_fold_when_compact:false "Input"
        detail.input_json;
      push_json_section ~always_fold_when_compact:false "Output"
        detail.output_json;
      push_json_section ~always_fold_when_compact:true "Raw Payload"
        (Some detail.raw_json);
      List.rev !lines

let file_peek_display_lines ~width ~wrapped (content : string) :
    (int option * string) list =
  let raw_lines = String.split_on_char '\n' content in
  if not wrapped then List.mapi (fun i ln -> (Some (i + 1), ln)) raw_lines
  else
    let body_w = max 0 (width - 2) in
    let lnum_w = min 6 body_w in
    let text_w = max 1 (body_w - lnum_w) in
    let acc = ref [] in
    List.iteri
      (fun i ln ->
        let num = i + 1 in
        match Detail_text.wrap_lines ~width:text_w ln with
        | [] -> acc := (Some num, "") :: !acc
        | first :: rest ->
            acc := (Some num, first) :: !acc;
            List.iter (fun r -> acc := (None, r) :: !acc) rest)
      raw_lines;
    List.rev !acc

let log_detail_fold_above = 12

let log_detail_visible_tree_lines ~fold (tree_lines : Masc_tui_ui.Json_tree.line list) =
  let total = List.length tree_lines in
  if Model.equal_fold_mode fold Model.Fold_compact && total > log_detail_fold_above then
    (List.take 8 tree_lines, total - 8)
  else (tree_lines, 0)
