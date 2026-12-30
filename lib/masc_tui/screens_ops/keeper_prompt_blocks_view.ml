open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* Names follow the injection sites Prompt_block_id documents. *)
let block_name : Prompt_block_id.t -> Say.t = function
  | Prompt_block_id.Keeper_instructions ->
      Say.make ~ko:"Keeper 지시문" ~en:"Keeper instructions"
  | Prompt_block_id.Dynamic_context -> Say.make ~ko:"턴 맥락" ~en:"Turn context"
  | Prompt_block_id.Active_goals -> Say.make ~ko:"진행 중 Goal" ~en:"Active goals"
  | Prompt_block_id.Direct_input_source ->
      Say.make ~ko:"직접 작업 출처" ~en:"Direct input source"
  | Prompt_block_id.Completion_authority ->
      Say.make ~ko:"완료 승인 기록" ~en:"Completion authority"
  | Prompt_block_id.Goals_awaiting_proof ->
      Say.make ~ko:"증명 기다리는 Goal" ~en:"Goals awaiting proof"
  | Prompt_block_id.Constitution_amendments ->
      Say.make ~ko:"세계 조항" ~en:"World articles"
  | Prompt_block_id.Temporal_summary ->
      Say.make ~ko:"시간 요약" ~en:"Temporal summary"
  | Prompt_block_id.Memory_os_recall ->
      Say.make ~ko:"Memory 회상" ~en:"Memory OS recall"
  | Prompt_block_id.Librarian_working_context ->
      Say.make ~ko:"사서 작업 맥락" ~en:"Librarian working context"
  | Prompt_block_id.Recalled_memory ->
      Say.make ~ko:"불러온 기억" ~en:"Recalled memory"
  | Prompt_block_id.Recalled_memory_status ->
      Say.make ~ko:"회상 판정" ~en:"Recall judgment"
  | Prompt_block_id.Operator_note ->
      Say.make ~ko:"운영자가 전한 말" ~en:"Words from the operator"
  | Prompt_block_id.Arrived_stimuli ->
      Say.make ~ko:"턴 중 도착" ~en:"Arrived during the turn"
  | Prompt_block_id.Meter -> Say.make ~ko:"계기판" ~en:"Meter"

let format_bytes n =
  Format_val.format_value Format_val.Bytes (float_of_int (Int.max 0 n))

type block_change_kind =
  | Change_none
  | Change_added
  | Change_removed
  | Change_modified

(* How the selected turn's block stands against the active comparison turn
   (live server prompt-diff when loaded, otherwise turn-record diff_vs_prev). *)
let change_kind ~(st : Keeper_context_store.keeper_state)
    (entry : Wire_turn_records.turn_record_entry)
    (block : Turn_record.prompt_block) =
  match Keeper_context_store.prompt_diff_for_selected_turn st with
  | Some diff -> (
      let found =
        List.find_opt
          (function
            | Wire_prompt_capture.Block_diff_added { id; _ }
            | Wire_prompt_capture.Block_diff_removed { id; _ }
            | Wire_prompt_capture.Block_diff_changed { id; _ }
            | Wire_prompt_capture.Block_diff_unchanged { id; _ } ->
                Prompt_block_id.equal id block.block)
          diff.pd_blocks
      in
      match found with
      | Some (Wire_prompt_capture.Block_diff_added _) -> Change_added
      | Some (Wire_prompt_capture.Block_diff_removed _) -> Change_removed
      | Some (Wire_prompt_capture.Block_diff_changed _) -> Change_modified
      | Some (Wire_prompt_capture.Block_diff_unchanged _) | None -> Change_none)
  | None -> (
      if Option.is_some st.compare_turn_ref then Change_none
      else
        match entry.diff_vs_prev with
        | None -> Change_none
        | Some diff ->
            let same (b : Turn_record.prompt_block) =
              Prompt_block_id.equal b.block block.block
            in
            if List.exists same diff.added then Change_added
            else if
              List.exists
                (fun ((_, next) :
                       Turn_record.prompt_block * Turn_record.prompt_block) ->
                  same next)
                diff.changed
            then Change_modified
            else Change_none)

let is_recalled_memory_block = function
  | Prompt_block_id.Recalled_memory
  | Prompt_block_id.Memory_os_recall
  | Prompt_block_id.Recalled_memory_status ->
      true
  | Prompt_block_id.Keeper_instructions
  | Prompt_block_id.Dynamic_context
  | Prompt_block_id.Active_goals
  | Prompt_block_id.Direct_input_source
  | Prompt_block_id.Completion_authority
  | Prompt_block_id.Goals_awaiting_proof
  | Prompt_block_id.Constitution_amendments
  | Prompt_block_id.Temporal_summary
  | Prompt_block_id.Librarian_working_context
  | Prompt_block_id.Operator_note
  | Prompt_block_id.Arrived_stimuli
  | Prompt_block_id.Meter ->
      false

let destination_label ~(st : Keeper_context_store.keeper_state)
    (block : Turn_record.prompt_block) =
  let label_of = function
    | Wire_prompt_capture.Dest_system_prompt -> "sys"
    | Wire_prompt_capture.Dest_extra_context -> "ctx"
    | Wire_prompt_capture.Dest_unverified -> "?"
  in
  match Keeper_context_store.prompt_capture_for_selected_turn st with
  | Some capture -> (
      match
        List.find_opt
          (fun (b : Wire_prompt_capture.prompt_captured_block) ->
            Prompt_block_id.equal b.pcb_id block.block
            && b.pcb_bytes = block.bytes
            && String.equal (Agent_core_sha256.to_hex b.pcb_sha256) block.digest)
          capture.pc_blocks
      with
      | Some b -> label_of b.pcb_destination
      | None -> Glyph.to_utf8 Glyph.Missing_absent)
  | None -> (
      match Keeper_context_store.selected_turn_capture_indexed st with
      | Some idx -> (
          match
            List.find_opt
              (fun (b : Wire_prompt_capture.prompt_index_block) ->
                Prompt_block_id.equal b.pib_id block.block
                && b.pib_bytes = block.bytes
                && String.equal (Agent_core_sha256.to_hex b.pib_sha256) block.digest)
              idx.pie_blocks
          with
          | Some b -> label_of b.pib_destination
          | None -> Glyph.to_utf8 Glyph.Missing_absent)
      | None -> Glyph.to_utf8 Glyph.Missing_absent)

let columns : Table.column list =
  [
    {
      id = "idx";
      header = Say.literal "#";
      priority = 0;
      min_width = 3;
      max_width = Some 4;
      weight = 1;
      align = Table.Right;
    };
    {
      id = "name";
      header = Say.make ~ko:"블록" ~en:"Block";
      priority = 0;
      min_width = 14;
      max_width = None;
      weight = 4;
      align = Table.Left;
    };
    {
      id = "dest";
      header = Say.make ~ko:"위치" ~en:"Dest";
      priority = 2;
      min_width = 3;
      max_width = Some 4;
      weight = 1;
      align = Table.Left;
    };
    {
      id = "bytes";
      header = Say.make ~ko:"크기" ~en:"Bytes";
      priority = 0;
      min_width = 7;
      max_width = Some 10;
      weight = 1;
      align = Table.Right;
    };
    {
      id = "share";
      header = Say.literal "%";
      priority = 1;
      min_width = 4;
      max_width = Some 5;
      weight = 1;
      align = Table.Right;
    };
    {
      id = "change";
      header = Say.literal "Δ";
      priority = 1;
      min_width = 2;
      max_width = Some 2;
      weight = 1;
      align = Table.Left;
    };
  ]

let diff_tone_style ~bg ~theme = function
  | Keeper_context_store.Diff_tone_header ->
      Typography.structure ~bg ~bold:true theme
  | Keeper_context_store.Diff_tone_hunk ->
      Typography.status ~bg ~bold:true theme Theme.Status_active
  | Keeper_context_store.Diff_tone_added ->
      Typography.status ~bg theme Theme.Status_ok
  | Keeper_context_store.Diff_tone_removed ->
      Typography.status ~bg theme Theme.Status_critical
  | Keeper_context_store.Diff_tone_context -> Typography.primary ~bg theme
  | Keeper_context_store.Diff_tone_meta -> Typography.whisper ~bg theme

let draw_right_pane grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    ~(st : Keeper_context_store.keeper_state) ~focused
    (record : Turn_record.t) (block_opt : Turn_record.prompt_block option) =
  let bg = Color.of_rgb theme.surface_1 in
  let hdr_style =
    if focused then Typography.anchor ~bg:(Color.of_rgb theme.selection_bg) theme
    else Typography.anchor ~bg theme
  in
  let prefix = if focused then Glyph.to_utf8 Glyph.Focus_caret ^ " " else "" in
  let turn_ref_s = Ids.Turn_ref.to_string record.turn_ref in
  let hdr =
    match (st.prompt_blocks_mode, block_opt) with
    | Keeper_context_store.Prompt_mode_block_text, Some block ->
        let dest = destination_label ~st block in
        Printf.sprintf "%s%s · %s · %s · %s" prefix
          (Say.resolve model.lang (block_name block.block))
          (Prompt_block_id.to_string block.block)
          (format_bytes block.bytes) dest
    | Keeper_context_store.Prompt_mode_block_text, None ->
        Printf.sprintf "%s%s · %s" prefix
          (Ops_common.say model ~ko:"블록 본문" ~en:"Block Text")
          turn_ref_s
    | Keeper_context_store.Prompt_mode_block_diff, (Some _ | None) -> (
        let base_s =
          match Keeper_context_store.effective_compare_turn_ref st with
          | Some b -> Printf.sprintf "%s -> %s" b turn_ref_s
          | None -> turn_ref_s
        in
        let blk_s =
          match block_opt with
          | Some b -> " · " ^ Say.resolve model.lang (block_name b.block)
          | None -> ""
        in
        Printf.sprintf "%s%s · %s%s" prefix
          (Ops_common.say model ~ko:"턴 비교 Diff" ~en:"Turn Diff")
          base_s blk_s)
    | Keeper_context_store.Prompt_mode_system_prompt, (Some _ | None) ->
        let bytes_s =
          match Keeper_context_store.prompt_capture_for_selected_turn st with
          | Some { pc_system_prompt = Some s; _ } ->
              " · " ^ format_bytes (String.length s)
          | Some { pc_system_prompt = None; _ } | None -> ""
        in
        Printf.sprintf "%sSystem prompt · %s%s" prefix turn_ref_s bytes_s
    | Keeper_context_store.Prompt_mode_assembled, (Some _ | None) ->
        let bytes_s =
          match Keeper_context_store.prompt_capture_for_selected_turn st with
          | Some { pc_assembled = Some s; _ } ->
              " · " ^ format_bytes (String.length s)
          | Some { pc_assembled = None; _ } | None -> ""
        in
        Printf.sprintf "%s%s · %s%s" prefix
          (Ops_common.say model ~ko:"추가 맥락 (Assembled)"
             ~en:"Extra Context (Assembled)")
          turn_ref_s bytes_s
  in
  ignore
    (Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:rect.y ~max_w:rect.w
       ~style:hdr_style hdr);
  let body_r =
    Rect.make ~x:rect.x ~y:(rect.y + 1) ~w:rect.w ~h:(Int.max 0 (rect.h - 1))
  in
  let say_lines ~ko ~en =
    Chat_tool_output.wrap_plain_lines ~width:body_r.w
      (Ops_common.say model ~ko ~en)
    |> List.iteri (fun i line ->
           if i < body_r.h then
             ignore
               (Ops_common.put_line ~clip:body_r grid ~x:body_r.x
                  ~y:(body_r.y + i) ~max_w:body_r.w
                  ~style:(Typography.whisper ~bg theme)
                  line))
  in
  let draw_text (r : Rect.t) text =
    if Rect.is_empty r then ()
    else
      ignore
        (Markdown.draw grid ~rect:r ~theme ~osc8:false ~scroll:st.scroll_offset
           (Ops_common.scrub_secrets_in_text text))
  in
  if Rect.is_empty body_r then ()
  else if
    (not (Rbac.can_admin model.auth_session))
    || st.prompt_capture_auth_denied
  then
    say_lines
      ~ko:"블록 본문과 턴 비교는 관리자 세션에서 확인할 수 있습니다 (/prompt-capture)"
      ~en:"Block text needs an admin session (/prompt-capture)"
  else
    match st.prompt_blocks_mode with
    | Keeper_context_store.Prompt_mode_block_text -> (
        match block_opt with
        | None ->
            say_lines ~ko:"이 턴에 기록된 블록이 없습니다."
              ~en:"No blocks recorded for this turn."
        | Some block -> (
            match Keeper_context_store.prompt_capture_for_selected_turn st with
            | None ->
                Ops_common.draw_observed_empty grid ~rect:body_r ~theme
                  ~lang:model.lang st.prompt_capture
                  ~empty_msg:
                    (Say.make
                       ~ko:
                         (Printf.sprintf
                            "이 턴(%s)의 프롬프트 캡처가 남아 있지 않아요"
                            turn_ref_s)
                       ~en:
                         (Printf.sprintf
                            "No prompt capture retained for turn %s"
                            turn_ref_s))
            | Some capture -> (
                let capture_ref = capture.pc_turn_ref in
                let block_text =
                  Keeper_context_store.block_text_in_capture capture record
                    block
                in
                let text_r =
                  Keeper_context_store.prompt_block_text_rect rect block_text
                in
                match block_text with
                | Keeper_context_store.Block_text text -> draw_text text_r text
                | Keeper_context_store.Block_text_rewritten text ->
                    ignore
                      (Ops_common.put_line ~clip:body_r grid ~x:body_r.x
                         ~y:body_r.y ~max_w:body_r.w
                         ~style:(Typography.whisper ~bg theme)
                         (if
                            Prompt_block_id.equal block.block
                              Prompt_block_id.Dynamic_context
                          then
                            Ops_common.say model
                              ~ko:
                                "서버 사본 · sha256 다름 · 시크릿과 연결 앱 개인 기억을 제외했습니다"
                              ~en:
                                "The server's copy · sha256 differs · secrets and connector personal memory removed"
                          else
                            Ops_common.say model
                              ~ko:"서버 사본 · sha256 다름 · 시크릿을 가렸습니다"
                              ~en:
                                "The server's copy · sha256 differs · secrets redacted"));
                    draw_text text_r text
                | Keeper_context_store.Block_text_differs ->
                    say_lines
                      ~ko:
                        (Printf.sprintf
                           "이 턴의 본문은 남아 있지 않습니다. 캡처(%s)의 같은 블록은 내용이 다릅니다."
                           capture_ref)
                      ~en:
                        (Printf.sprintf
                           "This turn's text is not kept. The same block in capture (%s) has other content."
                           capture_ref)
                | Keeper_context_store.Block_text_not_captured ->
                    say_lines
                      ~ko:
                        (Printf.sprintf "이 턴의 캡처(%s)에는 이 블록이 없습니다."
                           capture_ref)
                      ~en:
                        (Printf.sprintf "Turn capture (%s) has no such block."
                           capture_ref))))
    | Keeper_context_store.Prompt_mode_block_diff -> (
        match Keeper_context_store.effective_compare_turn_ref st with
        | None -> (
            match st.prompt_captures with
            | Observed.Loading _ | Observed.Unreported | Observed.Failed _ ->
                Ops_common.draw_observed_empty grid ~rect:body_r ~theme
                  ~lang:model.lang st.prompt_captures
                  ~empty_msg:
                    (Say.make ~ko:"비교할 이전 캡처 턴이 없습니다"
                       ~en:"No earlier captured turn to compare against")
            | Observed.Value _ | Observed.Absent ->
                say_lines
                  ~ko:
                    "이 턴보다 앞선 프롬프트 캡처 기록이 없어 턴 비교 Diff를 만들 수 없습니다."
                  ~en:
                    "No earlier captured turn is retained to compute a turn diff.")
        | Some _ -> (
            match Keeper_context_store.prompt_diff_for_selected_turn st with
            | None ->
                Ops_common.draw_observed_empty grid ~rect:body_r ~theme
                  ~lang:model.lang st.prompt_diff
                  ~empty_msg:
                    (Say.make
                       ~ko:"비교 대상 턴 중 하나의 프롬프트 캡처가 없습니다"
                       ~en:
                         "Prompt capture is unavailable for one of the compared turns")
            | Some diff ->
                let selected_block =
                  Option.map
                    (fun (b : Turn_record.prompt_block) -> b.block)
                    block_opt
                in
                let rows =
                  Chat_secrets.prompt_diff_rows ~width:body_r.w ~lang:model.lang
                    ~selected_block diff
                in
                let vis_h = Int.max 1 body_r.h in
                let max_skip = Int.max 0 (List.length rows - vis_h) in
                let skip = Int.min max_skip (Int.max 0 st.scroll_offset) in
                let y = ref body_r.y and bot = Rect.bottom body_r in
                List.iter
                  (fun (tone, line) ->
                    if !y < bot then begin
                      let style = diff_tone_style ~bg ~theme tone in
                      ignore
                        (Cell_grid.put_text ~clip:body_r grid ~x:body_r.x ~y:!y
                           ~style line);
                      incr y
                    end)
                  (List.drop skip rows)))
    | Keeper_context_store.Prompt_mode_system_prompt -> (
        match Keeper_context_store.prompt_capture_for_selected_turn st with
        | None ->
            Ops_common.draw_observed_empty grid ~rect:body_r ~theme
              ~lang:model.lang st.prompt_capture
              ~empty_msg:
                (Say.make
                   ~ko:
                     (Printf.sprintf
                        "이 턴(%s)의 프롬프트 캡처가 남아 있지 않아요"
                        turn_ref_s)
                   ~en:
                     (Printf.sprintf "No prompt capture retained for turn %s"
                        turn_ref_s))
        | Some { pc_system_prompt = Some text; _ } -> draw_text body_r text
        | Some { pc_system_prompt = None; _ } ->
            say_lines
              ~ko:"이 턴에는 별도 시스템 프롬프트 영역이 기록되지 않았습니다."
              ~en:"No separate system prompt partition was recorded for this turn.")
    | Keeper_context_store.Prompt_mode_assembled -> (
        match Keeper_context_store.prompt_capture_for_selected_turn st with
        | None ->
            Ops_common.draw_observed_empty grid ~rect:body_r ~theme
              ~lang:model.lang st.prompt_capture
              ~empty_msg:
                (Say.make
                   ~ko:
                     (Printf.sprintf
                        "이 턴(%s)의 프롬프트 캡처가 남아 있지 않습니다"
                        turn_ref_s)
                   ~en:
                     (Printf.sprintf "No prompt capture retained for turn %s"
                        turn_ref_s))
        | Some { pc_assembled = Some text; _ } -> draw_text body_r text
        | Some { pc_assembled = None; _ } ->
            say_lines ~ko:"이 턴에는 조립된 추가 맥락이 없습니다."
              ~en:"No assembled extra context was recorded for this turn.")

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    ~(st : Keeper_context_store.keeper_state) =
  let bg = Color.of_rgb theme.surface_1 in
  let pad_x = Ops_common.pad_x_for ~model rect in
  let content = Card.pad_inner ~pad_x rect in
  if Rect.is_empty content then ()
  else
    match Keeper_context_store.selected_turn_entry st with
    | None ->
        Ops_common.draw_observed_empty grid ~rect:content ~theme
          ~lang:model.lang st.turn_records
          ~empty_msg:
            (Say.make ~ko:"기록된 턴 레코드가 없습니다"
               ~en:"No turn records observed yet")
    | Some entry ->
        let blocks = entry.record.blocks in
        let total =
          List.fold_left
            (fun acc (b : Turn_record.prompt_block) -> acc + b.bytes)
            0 blocks
        in
        let layout = Keeper_context_store.prompt_blocks_layout content in
        let header = layout.Keeper_context_store.pb_header in
        let y = ref header.y in
        let bot = Rect.bottom header in
        if !y < bot then begin
          let mode_lbl =
            Say.resolve model.lang
              (Keeper_context_store.prompt_blocks_mode_label
                 st.prompt_blocks_mode)
          in
          let history_s =
            match Observed.to_option st.prompt_captures with
            | Some idx ->
                Ops_common.say model
                  ~ko:(Printf.sprintf " · 캡처 %d턴" (List.length idx.pci_entries))
                  ~en:(Printf.sprintf " · %d captured" (List.length idx.pci_entries))
            | None -> ""
          in
          let compare_s =
            let diff_active =
              Keeper_context_store.equal_prompt_blocks_mode
                st.prompt_blocks_mode
                Keeper_context_store.Prompt_mode_block_diff
              || Option.is_some
                   (Keeper_context_store.prompt_diff_for_selected_turn st)
            in
            if not diff_active then ""
            else
              match Keeper_context_store.effective_compare_turn_ref st with
              | Some base -> Printf.sprintf " · vs %s" base
              | None -> ""
          in
          ignore
            (Ops_common.put_line ~clip:header grid ~x:header.x ~y:!y
               ~max_w:header.w
               ~style:(Typography.whisper ~bg theme)
               (Ops_common.say model
                  ~ko:
                    (Printf.sprintf "블록 %d개 · %s · 조립 순서 · [%s]%s%s"
                       (List.length blocks) (format_bytes total) mode_lbl
                       history_s compare_s)
                  ~en:
                    (Printf.sprintf "%d blocks · %s · assembly order · [%s]%s%s"
                       (List.length blocks) (format_bytes total) mode_lbl
                       history_s compare_s)));
          incr y
        end;
        if !y < bot then begin
          Card.draw_hairline ~pad_x:0 ~bg
            ~label:
              (Ops_common.say model
                 ~ko:
                   "블록 ([↑↓] 선택 · [Space] 본문/Diff/System/추가맥락 · [w] 비교기준 · [PgUp/PgDn] 넘김)"
                 ~en:
                   "Blocks ([↑↓] Select · [Space] Text/Diff/System/Extra · [w] Base · [PgUp/PgDn] Scroll)")
            grid ~rect:header ~y:!y ~theme
        end;
        let list_r = layout.Keeper_context_store.pb_blocks in
        let text_r = layout.Keeper_context_store.pb_text in
        let is_zoomed = Model.is_zoomed_active model in
        let list_focused =
          if is_zoomed then Pane_focus.pane_focused model 0
          else Pane_focus.pane_focused model 1
        in
        let text_focused =
          if is_zoomed then Pane_focus.pane_focused model 1
          else Pane_focus.pane_focused model 2
        in
        if Rect.is_empty list_r then ()
        else if blocks = [] then
          ignore
            (Ops_common.put_line ~clip:list_r grid ~x:list_r.x ~y:list_r.y
               ~max_w:list_r.w
               ~style:(Typography.whisper ~bg theme)
               (Ops_common.say model ~ko:"이 턴에 기록된 블록이 없습니다"
                  ~en:"No blocks recorded for this turn"))
        else
          let rows =
            List.mapi
              (fun idx (b : Turn_record.prompt_block) ->
                let share =
                  if total > 0 then Printf.sprintf "%d" (b.bytes * 100 / total)
                  else Glyph.to_utf8 Glyph.Missing_absent
                in
                let name_fg =
                  if is_recalled_memory_block b.block then
                    Some (Color.of_rgb theme.status_ai)
                  else None
                in
                let chg, chg_fg =
                  match change_kind ~st entry b with
                  | Change_added -> ("+", Color.of_rgb theme.status_ok)
                  | Change_removed -> ("-", Color.of_rgb theme.status_critical)
                  | Change_modified -> ("~", Color.of_rgb theme.status_attention)
                  | Change_none -> ("", Color.of_rgb theme.text_muted)
                in
                {
                  Table.id = Int.to_string idx;
                  cells =
                    [
                      ("idx", Table.text_cell (Int.to_string (idx + 1)));
                      ( "name"
                      , Table.text_cell ?fg:name_fg
                          (Say.resolve model.lang (block_name b.block)) );
                      ( "dest"
                      , Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                          (destination_label ~st b) );
                      ("bytes", Table.text_cell (format_bytes b.bytes));
                      ( "share"
                      , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                          share );
                      ("change", Table.text_cell ~fg:chg_fg chg);
                    ];
                })
              blocks
          in
          let selected =
            Text_util.clamp_index (List.length blocks) st.selected_block_idx
          in
          ignore
            (Table.draw grid ~rect:list_r ~theme ~caps:Ops_common.default_caps
               ~lang:model.lang ~selected ~focused:list_focused ~columns rows);
        if not (Rect.is_empty text_r) then
          draw_right_pane grid ~rect:text_r ~theme ~model ~st
            ~focused:text_focused entry.record
            (Keeper_context_store.selected_prompt_block st)
