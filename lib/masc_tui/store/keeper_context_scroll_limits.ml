open Masc_tui_core
open Masc_tui_protocol

let exact_input ~body_h ~inner_w ~theme (ks : Keeper_context_store.keeper_state) =
  match Keeper_context_store.part_content_for_selected ks
  with
  | None -> 0
  | Some pc ->
      let cache_rows =
        match Keeper_context_store.cache_outcome_for_selected_turn ks
        with
        | Some _ when body_h > 2 -> 4
        | Some _ | None -> 0
      in
      let parts_h = max 1 (body_h - cache_rows) in
      let parts_r = Rect.make ~x:0 ~y:0 ~w:inner_w ~h:parts_h in
      let right_r =
        if parts_r.w >= 72 then
          match
            Masc_tui_ui.Layout.split_h ~gap:2 parts_r
              [ Masc_tui_ui.Layout.Ratio 0.44; Masc_tui_ui.Layout.Flex 1 ]
          with
          | [ _; r ] -> r
          | _ -> parts_r
        else
          match
            Masc_tui_ui.Layout.split_v ~gap:1 parts_r
              [ Masc_tui_ui.Layout.Ratio 0.48; Masc_tui_ui.Layout.Flex 1 ]
          with
          | [ _; b ] -> b
          | _ -> parts_r
      in
      let text_h = max 1 (right_r.h - 1) in
      Detail_text.markdown_max_scroll ~theme ~width:(max 1 right_r.w) ~height:text_h pc.text

let prompt_blocks ~body_pane_h ~(pane : Rect.t) ~theme (ks : Keeper_context_store.keeper_state) (m : Model.t) =
  match ks.prompt_blocks_mode with
  | Keeper_context_store.Prompt_mode_block_text -> (
      match
        ( Keeper_context_store.selected_turn_entry ks,
          Keeper_context_store.selected_prompt_block ks,
          Keeper_context_store.prompt_capture_for_selected_turn
            ks )
      with
      | Some entry, Some block, Some capture -> (
          let block_text =
            Keeper_context_store.block_text_in_capture capture entry.record block
          in
          match block_text with
          | Keeper_context_store.Block_text text
          | Keeper_context_store.Block_text_capture_only text
            ->
              let text_r = Keeper_context_store.prompt_block_text_rect pane block_text in
              Detail_text.markdown_max_scroll ~theme
                ~width:(max 1 text_r.w)
                ~height:(max 1 text_r.h) text
          | Keeper_context_store.Block_capture_unrelated
          | Keeper_context_store.Block_text_not_captured
            ->
              0)
      | Some _, Some _, None
      | Some _, None, _
      | None, _, _ ->
          0)
  | Keeper_context_store.Prompt_mode_block_diff -> (
      match Keeper_context_store.prompt_diff_for_selected_turn ks
      with
      | None -> 0
      | Some diff ->
          let selected_block =
            Option.map
              (fun (b : Turn_record.prompt_block) ->
                b.block)
              (Keeper_context_store.selected_prompt_block ks)
          in
          let rows =
            Chat_secrets.prompt_diff_rows ~width:pane.w ~lang:m.lang ~selected_block diff
          in
          max 0 (List.length rows - body_pane_h))
  | Keeper_context_store.Prompt_mode_system_prompt -> (
      match Keeper_context_store.prompt_capture_for_selected_turn ks
      with
      | Some { pc_system_prompt = Some text; _ } ->
          Detail_text.markdown_max_scroll ~theme
            ~width:(max 1 pane.w) ~height:body_pane_h text
      | Some { pc_system_prompt = None; _ } | None -> 0)
  | Keeper_context_store.Prompt_mode_assembled -> (
      match Keeper_context_store.prompt_capture_for_selected_turn ks
      with
      | Some { pc_assembled = Some text; _ } ->
          Detail_text.markdown_max_scroll ~theme
            ~width:(max 1 pane.w) ~height:body_pane_h text
      | Some { pc_assembled = None; _ } | None -> 0)

let composition ~body_h (ks : Keeper_context_store.keeper_state) =
  match Keeper_context_store.selected_turn_entry ks with
  | None -> 0
  | Some entry ->
      let r = entry.record in
      let used = ref 0 in
      if body_h > 1 then
        used := !used + if body_h >= 14 then 2 else 1;
      if !used < body_h then incr used;
      (match Observed.to_option ks.turn_records with
      | Some page
        when List.length page.entries >= 2 && !used < body_h
        ->
          incr used
      | Some _ | None -> ());
      if Option.is_some r.model_input_window && !used < body_h
      then incr used;
      let has_comp =
        match r.input_components with
        | Some cs ->
            List.exists
              (fun (c : Turn_record.input_component) ->
                c.bytes > 0)
              cs
        | None ->
            List.exists
              (fun (b : Turn_record.prompt_block) ->
                b.bytes > 0)
              r.blocks
      in
      if has_comp && !used + 1 < body_h then
        used := !used + 2;
      (match entry.diff_vs_prev with
      | Some d
        when (d.added <> [] || d.removed <> []
             || d.changed <> [])
             && !used < body_h ->
          incr used
      | Some _ | None -> ());
      if !used + 1 < body_h then incr used;
      let avail = max 1 (body_h - !used) in
      let forecast_rows =
        match ks.next_request with
        | Observed.Value { data = fc; _ } ->
            1 + List.length fc.candidates
        | Observed.Loading _
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ->
            1
      in
      max 0 (forecast_rows - avail)

let input_map ~body_h (ks : Keeper_context_store.keeper_state) =
  match Keeper_context_store.selected_turn_entry ks with
  | None -> 0
  | Some entry ->
      let r = entry.record in
      let n_rows =
        match r.input_components with
        | Some cs when cs <> [] -> List.length cs
        | Some _ | None -> List.length r.blocks
      in
      let vis = max 1 (body_h - 2) in
      max 0 (n_rows - vis)

let response ~body_h ~inner_w (ks : Keeper_context_store.keeper_state) =
  match Keeper_context_store.selected_turn_entry ks with
  | None -> 0
  | Some entry ->
      let r = entry.record in
      let wrap_w = max 12 (inner_w - 4) in
      let tr_rows =
        match Keeper_context_store.transcript_for_selected_turn ks
        with
        | Some tr when tr.found ->
            let sum_lines xs =
              if xs = [] then 0
              else
                1
                + List.fold_left
                    (fun acc
                         (l :
                           Wire_turn_records.transcript_line) ->
                      acc
                      + List.length
                          (Chat_tool_output.wrap_plain_lines
                             ~width:wrap_w l.content))
                    0 xs
            in
            sum_lines tr.user + sum_lines tr.assistant
        | Some _ -> 1
        | None -> (
            match ks.turn_transcript with
            | Observed.Loading _ | Observed.Failed _ -> 1
            | Observed.Value _
            | Observed.Absent
            | Observed.Unreported ->
                0)
      in
      let ev_rows =
        if r.execution_ids = [] then 0
        else if ks.call_evidence_auth_denied then 2
        else
          let ev_tbl :
              ( string
              , Wire_keeper_tool_calls.tool_call_entry )
              Hashtbl.t =
            Hashtbl.create 16
          in
          (match
             Keeper_context_store.call_evidence_for_selected_turn ks
           with
          | Some calls ->
              List.iter
                (fun (c :
                       Wire_keeper_tool_calls.tool_call_entry) ->
                  match c.execution_id with
                  | Some eid -> Hashtbl.replace ev_tbl eid c
                  | None -> ())
                calls
          | None -> ());
          1
          + List.fold_left
              (fun acc eid_val ->
                let eid = Ids.Execution_id.to_string eid_val in
                match Hashtbl.find_opt ev_tbl eid with
                | Some c
                  when not
                         (String.equal (String.trim c.output)
                            "") ->
                    acc + 2
                | Some _ | None -> acc + 1)
              0 r.execution_ids
      in
      let total = 1 + tr_rows + ev_rows in
      max 0 (total - body_h)

let tool_call_detail ~(right_r : Rect.t) (ks : Keeper_context_store.keeper_state) =
  match Keeper_context_store.selected_tool_call ks with
  | None -> 0
  | Some call ->
      let lines = Chat_tool_output.flattened_tool_call_lines ks call in
      let header_rows =
        if
          Option.is_some call.execution_id
          || Option.is_some call.original_bytes
        then 3
        else 2
      in
      let tree_h = max 1 (right_r.h - header_rows) in
      max 0 (List.length lines - tree_h)
