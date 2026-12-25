open Masc_tui_core
open Masc_tui_protocol

let board_comment_reading_rect ~bp t rect =
  let card = Masc_tui_ui.Card.inner_rect rect in
  let vote_row =
    match t.Knowledge_state.armed_vote with
    | Some (Knowledge_state.Vote_comment _, _) -> 1
    | Some (Knowledge_state.Vote_post _, _) | None -> 0
  in
  Rect.inset ~top:(1 + vote_row) card
  |> Masc_tui_ui.Card.pad_inner
       ~pad_x:(Masc_tui_ui.Layout.card_pad_x_for_width bp card.w)

let reading_turn = function
  | Knowledge_state.Reading_ordinary_fact { keeper; turns; turn_index; _ } ->
      Option.map (fun turn -> keeper, turn) (List.nth_opt turns turn_index)
  | Knowledge_state.Reading_activity _ | Knowledge_state.Reading_source_fact _ | Knowledge_state.Reading_source_invalidation _ | Knowledge_state.Reading_diff_item _ -> None

let next_reading_turn t =
  match t.Knowledge_state.memory_reading with
  | Some (Knowledge_state.Reading_ordinary_fact ({ turns = _ :: _ :: _; _ } as row)) ->
      let turn_index = (row.turn_index + 1) mod List.length row.turns in
      { t with Knowledge_state.memory_reading = Some (Knowledge_state.Reading_ordinary_fact { row with turn_index; transcript = Knowledge_state.Turn_loading });
               memory_reading_scroll = 0 }
  | Some (Knowledge_state.Reading_ordinary_fact _ | Knowledge_state.Reading_activity _ | Knowledge_state.Reading_source_fact _
         | Knowledge_state.Reading_source_invalidation _ | Knowledge_state.Reading_diff_item _) | None -> t

let settle_reading_turn ~keeper ~turn_ref transcript t =
  match t.Knowledge_state.memory_reading with
  | Some (Knowledge_state.Reading_ordinary_fact row as entry) ->
      (match reading_turn entry with
       | Some (owner, turn) when String.equal keeper owner && String.equal turn_ref turn.turn_ref ->
           { t with Knowledge_state.memory_reading = Some (Knowledge_state.Reading_ordinary_fact { row with transcript }) }
       | Some _ | None -> t)
  | Some (Knowledge_state.Reading_activity _ | Knowledge_state.Reading_source_fact _ | Knowledge_state.Reading_source_invalidation _ | Knowledge_state.Reading_diff_item _) | None -> t

let memory_reading_matches_scope ~keeper_opt = function
  | Knowledge_state.Reading_activity { keeper; _ }
  | Knowledge_state.Reading_ordinary_fact { keeper; _ }
  | Knowledge_state.Reading_source_fact { keeper; _ }
  | Knowledge_state.Reading_source_invalidation { keeper; _ } ->
      Option.equal String.equal keeper_opt (Some keeper)
  | Knowledge_state.Reading_diff_item { keeper; _ } ->
      Option.equal String.equal keeper_opt keeper

type reading_line_tone =
  | Reading_anchor
  | Reading_primary
  | Reading_structure of { bold : bool }
  | Reading_whisper of { italic : bool }
  | Reading_status of { tone : Theme.status_token; bold : bool }

type reading_line_content =
  | Reading_plain of reading_line_tone * string
  | Reading_markdown of Masc_tui_ui.Markdown.rendered_line

type reading_line = {
  rail : Theme.status_token option;
  content : reading_line_content;
}

let split_graphemes_to_width ~max_w text =
  let clusters = Masc_tui_term.Grapheme.split_clusters text in
  let lines = ref [] in
  let cur = Buffer.create 64 in
  let cur_w = ref 0 in
  let flush () =
    lines := Buffer.contents cur :: !lines;
    Buffer.clear cur;
    cur_w := 0
  in
  List.iter
    (fun (bytes, width) ->
      let gw = Int.max 1 width in
      if !cur_w + gw > max_w && !cur_w > 0 then flush ();
      Buffer.add_string cur bytes;
      cur_w := !cur_w + gw)
    clusters;
  if !cur_w > 0 || !lines = [] then flush ();
  List.rev !lines

let wrap_single_paragraph ~max_width text =
  let max_w = Int.max 1 max_width in
  if String.equal text "" then [ "" ]
  else if Masc_tui_term.Grapheme.display_width text <= max_w then [ text ]
  else
    let words = String.split_on_char ' ' text in
    let lines = ref [] in
    let cur = Buffer.create 64 in
    let cur_w = ref 0 in
    let flush () =
      lines := Buffer.contents cur :: !lines;
      Buffer.clear cur;
      cur_w := 0
    in
    let push_long_word word =
      match split_graphemes_to_width ~max_w word with
      | [] -> ()
      | chunks ->
          let rec emit = function
            | [] -> ()
            | [ last ] ->
                Buffer.add_string cur last;
                cur_w := Masc_tui_term.Grapheme.display_width last
            | hd :: tl ->
                lines := hd :: !lines;
                emit tl
          in
          emit chunks
    in
    List.iter
      (fun word ->
        let ww = Masc_tui_term.Grapheme.display_width word in
        if !cur_w = 0 then begin
          if ww <= max_w then begin
            Buffer.add_string cur word;
            cur_w := ww
          end
          else push_long_word word
        end
        else if !cur_w + 1 + ww <= max_w then begin
          Buffer.add_char cur ' ';
          Buffer.add_string cur word;
          cur_w := !cur_w + 1 + ww
        end
        else begin
          flush ();
          if ww <= max_w then begin
            Buffer.add_string cur word;
            cur_w := ww
          end
          else push_long_word word
        end)
      words;
    if !cur_w > 0 || !lines = [] then flush ();
    List.rev !lines

let wrap_lines ~max_width text =
  let max_w = Int.max 1 max_width in
  let paragraphs = String.split_on_char '\n' text in
  List.concat_map (wrap_single_paragraph ~max_width:max_w) paragraphs

let reading_say (lang : Say.lang) ~ko ~en = Say.resolve lang (Say.make ~ko ~en)

type world_support_change = Support_gained | Support_lost

let world_support_change item =
  let payload = match item with
    | Knowledge_state.World_added e -> e.payload
    | Knowledge_state.World_updated e -> e.after
    | Knowledge_state.World_current _ | Knowledge_state.World_retracted _ | Knowledge_state.Keeper_added _ | Knowledge_state.Keeper_updated _
    | Knowledge_state.Keeper_retracted _ | Knowledge_state.Keeper_invalidated _ -> `Null in
  match Wire_common.optional_nonblank_string payload "kind" with
  | Ok (Some "claim_joined") -> Some Support_gained
  | Ok (Some "claim_shrank") -> Some Support_lost
  | Ok (Some _ | None) | Error _ -> None

let world_change_label ~lang item =
  match world_support_change item, item with
  | Some Support_gained, _ -> reading_say lang ~ko:"지지 추가" ~en:"Support gained"
  | Some Support_lost, _ -> reading_say lang ~ko:"지지 감소" ~en:"Support reduced"
  | None, Knowledge_state.World_current _ -> reading_say lang ~ko:"현재 공유" ~en:"Currently shared"
  | None, Knowledge_state.World_added _ -> reading_say lang ~ko:"추가" ~en:"Added"
  | None, Knowledge_state.World_updated _ -> reading_say lang ~ko:"수정" ~en:"Updated"
  | None, Knowledge_state.World_retracted _ -> reading_say lang ~ko:"철회" ~en:"Retracted"
  | None, (Knowledge_state.Keeper_added _ | Knowledge_state.Keeper_updated _ | Knowledge_state.Keeper_retracted _ | Knowledge_state.Keeper_invalidated _) -> ""

let reading_sanitize_single_line = Text_util.sanitize_single_line

let memory_date at =
  match Memory_instant.utc_seconds at with
  | Some whole -> Wire_common.format_unix_rfc3339 whole
  | None -> Glyph.to_utf8 Glyph.Missing_absent

let memory_change_time ~rev ~at =
  match rev, at with
  | Some revision, _ -> Printf.sprintf "@r%d" revision
  | None, Some t -> memory_date t
  | None, None -> ""

let memory_successor_source ~lang = function
  | Some Wire_memory_diff.Current_snapshot ->
    Some (reading_say lang ~ko:"현재 스냅샷에서 찾은 후속 사실" ~en:"Successor body from the current snapshot")
  | Some Archived_fact ->
    Some (reading_say lang ~ko:"보관 이력에서 찾은 후속 사실" ~en:"Successor body from the archive")
  | Some (Same_commit | Held_before) | None -> None

let reading_format_age = Memory_instant.age

let reading_activity_kind_spec ~lang = function
  | Wire_keeper_memory.Activity_created ->
      ("+", reading_say lang ~ko:"생성" ~en:"Created", Theme.Status_ok)
  | Wire_keeper_memory.Activity_reobserved ->
      ("↻", reading_say lang ~ko:"재관측" ~en:"Reobserved", Theme.Status_active)
  | Wire_keeper_memory.Activity_revised ->
      ("~", reading_say lang ~ko:"수정" ~en:"Revised", Theme.Status_active)
  | Wire_keeper_memory.Activity_absorbed ->
      ("⊕", reading_say lang ~ko:"흡수" ~en:"Absorbed", Theme.Status_ai)
  | Wire_keeper_memory.Activity_retracted ->
      ("-", reading_say lang ~ko:"철회" ~en:"Retracted", Theme.Status_critical)
  | Wire_keeper_memory.Activity_removed ->
      ("✕", reading_say lang ~ko:"삭제" ~en:"Removed", Theme.Status_critical)
  | Wire_keeper_memory.Activity_invalidated ->
      ("!", reading_say lang ~ko:"무효화" ~en:"Invalidated", Theme.Status_attention)
  | Wire_keeper_memory.Activity_relation_unavailable ->
      ( "?"
      , reading_say lang ~ko:"관계 미확인" ~en:"Relation N/A"
      , Theme.Status_attention )

let reading_relation_label ~lang = function
  | Wire_memory_diff.Revision -> reading_say lang ~ko:"개정" ~en:"rev"
  | Wire_memory_diff.Program_revision ->
      reading_say lang ~ko:"규칙 개정" ~en:"prog-rev"
  | Wire_memory_diff.Program_absorption ->
      reading_say lang ~ko:"흡수" ~en:"absorb"

let reading_heat_label = function
  | Wire_memory_diff.Heat_hot -> "HOT"
  | Wire_memory_diff.Heat_warm -> "WARM"
  | Wire_memory_diff.Heat_cold -> "COLD"
  | Wire_memory_diff.Heat_never_retrieved -> "0x"

let reading_json_kv_summary = function
  | `Assoc fields ->
      List.filter_map
        (fun (k, v) ->
          match v with
          | `String s -> Some (k, reading_sanitize_single_line s)
          | `Int n -> Some (k, string_of_int n)
          | `Float f -> Some (k, Printf.sprintf "%.2f" f)
          | `Bool b -> Some (k, string_of_bool b)
          | `Null | `List _ | `Assoc _ | `Intlit _ -> None)
        fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []

let reading_format_basis_lines ~lang = function
  | Wire_keeper_memory.Basis_observed ->
      [ reading_say lang ~ko:"관측 (Observed)" ~en:"Observed" ]
  | Wire_keeper_memory.Basis_observed_board { post_id; comment_id } ->
      let c_part =
        match comment_id with Some c -> " / comment:" ^ c | None -> ""
      in
      [
        Printf.sprintf "%s (board post:%s%s)"
          (reading_say lang ~ko:"관측 · Board" ~en:"Observed · Board")
          post_id c_part;
      ]
  | Wire_keeper_memory.Basis_derived derivs ->
      List.map
        (fun (d : Wire_keeper_memory.memory_derivation_ref) ->
          Printf.sprintf "%s %s ← [%s]"
            (reading_say lang ~ko:"유도 규칙" ~en:"Derived rule")
            d.rule_id
            (String.concat ", " d.premise_ids))
        derivs

let project_memory_reading_lines ~theme ~width ~lang ~now_unix entry =
  let text_w = Int.max 1 (width - 2) in
  let acc = ref [] in
  let push ?rail ~tone text =
    acc := { rail; content = Reading_plain (tone, text) } :: !acc
  in
  let push_wrapped ?rail ~tone text =
    List.iter (fun ln -> push ?rail ~tone ln) (wrap_lines ~max_width:text_w text)
  in
  let push_markdown ?rail text =
    Masc_tui_ui.Markdown.render_lines ~theme ~width:text_w text
    |> List.iter (fun line -> acc := { rail; content = Reading_markdown line } :: !acc)
  in
  let push_blank () = push ~tone:Reading_primary "" in
  let push_section ?rail label =
    push ?rail ~tone:(Reading_structure { bold = true }) label
  in
  let push_kv key value =
    push_wrapped ~tone:Reading_primary (Printf.sprintf "%s: %s" key value)
  in
  (match entry with
  | Knowledge_state.Reading_activity { keeper; event; notes } ->
      let g, lbl, tone = reading_activity_kind_spec ~lang event.kind in
      push_wrapped ~rail:tone ~tone:(Reading_status { tone; bold = true })
        (Printf.sprintf "%s %s  ·  @%s  ·  r%d  ·  %s (%s)" g lbl keeper
           event.revision
           (memory_date event.recorded_at_unix)
           (reading_format_age ~now_unix event.recorded_at_unix));
      push_wrapped ~tone:(Reading_whisper { italic = true })
        ("ID: " ^ event.identity);
      push_blank ();
      (match event.reason with
      | Some r when not (String.equal (String.trim r) "") ->
          push_section ~rail:Theme.Status_attention
            (reading_say lang ~ko:"사유 (Reason)" ~en:"Reason");
          push_markdown ~rail:Theme.Status_attention r;
          push_blank ()
      | Some _ | None -> ());
      push_section ~rail:Theme.Status_critical
        (Printf.sprintf "%s (%d)"
           (reading_say lang ~ko:"이전 기억 (Before)" ~en:"Before")
           (List.length event.before));
      if event.before = [] then
        push ~tone:(Reading_whisper { italic = true })
          (reading_say lang ~ko:"(없음 — 신규 생성)" ~en:"(none — newly created)")
      else
        List.iteri
          (fun idx (f : Wire_keeper_memory.memory_activity_fact) ->
            push_wrapped ~rail:Theme.Status_critical
              ~tone:(Reading_whisper { italic = false })
              (Printf.sprintf "#%d  %s" (idx + 1) f.memory_id);
            let claim_s =
              Option.value f.claim
                ~default:
                  (reading_say lang ~ko:"(본문 미기록)" ~en:"(claim unavailable)")
            in
            push_markdown ~rail:Theme.Status_critical claim_s)
          event.before;
      push_blank ();
      push_section ~rail:Theme.Status_ok
        (Printf.sprintf "%s (%d)"
           (reading_say lang ~ko:"이후 기억 (After)" ~en:"After")
           (List.length event.after));
      if event.after = [] then
        push ~tone:(Reading_whisper { italic = true })
          (reading_say lang ~ko:"(없음 — 철회/삭제/무효화)"
             ~en:"(none — retracted/removed/invalidated)")
      else
        List.iteri
          (fun idx (f : Wire_keeper_memory.memory_activity_fact) ->
            push_wrapped ~rail:Theme.Status_ok
              ~tone:(Reading_whisper { italic = false })
              (Printf.sprintf "#%d  %s" (idx + 1) f.memory_id);
            let claim_s =
              Option.value f.claim
                ~default:
                  (reading_say lang ~ko:"(본문 미기록)" ~en:"(claim unavailable)")
            in
            push_markdown ~rail:Theme.Status_ok claim_s)
          event.after;
      if notes <> [] then begin
        push_blank ();
        push_section (reading_say lang ~ko:"저널 노트 (Notes)" ~en:"Journal Notes");
        List.iter
          (fun n ->
            push_wrapped ~tone:(Reading_whisper { italic = true }) ("· " ^ n))
          notes
      end
  | Knowledge_state.Reading_ordinary_fact ({ keeper; revision; fact; turns; turn_index; transcript } as row) ->
      let cat_s = Wire_keeper_memory.memory_fact_category_to_string fact.category in
      let orig_s = Wire_keeper_memory.memory_fact_origin_to_string fact.origin in
      push_wrapped ~rail:Theme.Status_active ~tone:Reading_anchor
        (Printf.sprintf "@%s  ·  [%s]  ·  %s  ·  r%d" keeper cat_s orig_s
           revision);
      push_markdown ~rail:Theme.Status_ok fact.claim;
      (match reading_turn (Knowledge_state.Reading_ordinary_fact row) with
       | None -> ()
       | Some (_, turn) ->
           push_blank ();
           let heading = Printf.sprintf
             (match lang with Say.Lang_ko -> "%d턴의 대화" | Say.Lang_en -> "Conversation in turn %d") turn.number in
           let choice = if List.length turns > 1 then
               Printf.sprintf " · %d/%d · %s" (turn_index + 1) (List.length turns)
                 (reading_say lang ~ko:"[t] 다음 턴" ~en:"[t] Next turn") else "" in
           push_section (heading ^ choice);
           if turn.included then push_wrapped ~tone:Reading_primary
             (reading_say lang ~ko:"이 턴의 입력에 포함" ~en:"Included in this turn's assembled input");
           if turn.searches > 0 then push_wrapped ~tone:Reading_primary
             (Printf.sprintf (match lang with Say.Lang_ko -> "검색 결과에 %d회 등장"
                             | Say.Lang_en -> "Returned by %d searches") turn.searches);
           let message group lines = if lines <> [] then begin
             push_section group;
             List.iter (fun (line : Wire_turn_records.transcript_line) -> push_markdown line.content) lines
           end in
           (match transcript with
            | Knowledge_state.Turn_loading -> push_wrapped ~tone:(Reading_whisper { italic = false })
                (reading_say lang ~ko:"원문을 불러오는 중…" ~en:"Loading transcript…")
            | Knowledge_state.Turn_absent -> push_wrapped ~tone:(Reading_whisper { italic = false })
                (reading_say lang ~ko:"이 턴의 발화 원문이 없습니다." ~en:"No transcript for this turn.")
            | Knowledge_state.Turn_failed reason -> push_wrapped ~tone:(Reading_status { tone = Theme.Status_attention; bold = false }) reason
            | Knowledge_state.Turn_read tr ->
                message (reading_say lang ~ko:"사용자" ~en:"User") tr.user;
                message keeper tr.assistant));
      push_blank ();
      push_wrapped ~tone:(Reading_whisper { italic = true }) ("ID: " ^ fact.memory_id);
      push_section
        (reading_say lang ~ko:"메타데이터 · 조회 이력" ~en:"Metadata & Retrieval");
      push_kv
        (reading_say lang ~ko:"최초 관측" ~en:"First seen")
        (Printf.sprintf "%s (%s)"
           (memory_date fact.first_seen_unix)
           (reading_format_age ~now_unix fact.first_seen_unix));
      push_kv
        (reading_say lang ~ko:"최근 관측" ~en:"Last seen")
        (Printf.sprintf "%s (%s)"
           (memory_date fact.last_seen_unix)
           (reading_format_age ~now_unix fact.last_seen_unix));
      let ret_str =
        match fact.events.retrieval with
        | Wire_keeper_memory.Never_retrieved ->
            reading_say lang ~ko:"미조회 (0회)" ~en:"Never retrieved (0x)"
        | Wire_keeper_memory.Retrieved { count; distinct_days; last_at_unix } ->
            Printf.sprintf "%dx · %dd · %s (%s)" count distinct_days
              (memory_date last_at_unix)
              (reading_format_age ~now_unix last_at_unix)
      in
      push_kv (reading_say lang ~ko:"조회 기록" ~en:"Retrieval") ret_str;
      if fact.events.retracted_count > 0 then
        push_kv
          (reading_say lang ~ko:"철회 횟수" ~en:"Retracted count")
          (string_of_int fact.events.retracted_count);
      push_blank ();
      push_section ~rail:Theme.Status_ai
        (reading_say lang ~ko:"근거 (Basis)" ~en:"Basis");
      List.iter
        (fun ln -> push_wrapped ~rail:Theme.Status_ai ~tone:Reading_primary ln)
        (reading_format_basis_lines ~lang fact.basis);
      if fact.events.revised_from <> [] then begin
        push_blank ();
        push_section ~rail:Theme.Status_active
          (reading_say lang ~ko:"개정 계보 (Supersedes / Revised From)"
             ~en:"Lineage (Revised From)");
        List.iter
          (fun prev_id ->
            push_wrapped ~rail:Theme.Status_active
              ~tone:(Reading_structure { bold = false })
              ("← " ^ prev_id))
          fact.events.revised_from
      end
  | Knowledge_state.Reading_source_fact { keeper; fact } ->
      push_wrapped ~rail:Theme.Status_ai ~tone:Reading_anchor
        (Printf.sprintf "@%s  ·  [source-bound]" keeper);
      push_kv (reading_say lang ~ko:"소스 경로" ~en:"Source path") fact.path;
      push_kv "SHA-256" fact.sha256;
      push_kv
        (reading_say lang ~ko:"최초 관측" ~en:"First seen")
        (memory_date fact.first_seen_unix);
      push_blank ();
      push_section ~rail:Theme.Status_ai
        (reading_say lang ~ko:"전체 기억 내용 (Claim)" ~en:"Full Claim");
      push_markdown ~rail:Theme.Status_ai fact.claim
  | Knowledge_state.Reading_source_invalidation { keeper; invalidation } ->
      push_wrapped ~rail:Theme.Status_attention
        ~tone:(Reading_status { tone = Theme.Status_attention; bold = true })
        (Printf.sprintf "! @%s  ·  %s" keeper
           (reading_say lang ~ko:"소스 기반 기억 무효화"
              ~en:"Source-bound Invalidation"));
      push_blank ();
      push_kv
        (reading_say lang ~ko:"소스 경로" ~en:"Source path")
        invalidation.source_path;
      push_kv
        (reading_say lang ~ko:"사유" ~en:"Reason")
        (Wire_keeper_memory.source_invalidation_reason_to_string invalidation.reason);
      push_kv
        (reading_say lang ~ko:"무효화 시각" ~en:"Invalidated at")
        (memory_date invalidation.invalidated_at_unix)
  | Knowledge_state.Reading_diff_item { keeper; item } -> (
      let scope_s =
        match keeper with
        | Some kp -> "@" ^ kp
        | None -> reading_say lang ~ko:"월드 메모리" ~en:"World Memory"
      in
      match item with
      | Knowledge_state.Keeper_added f ->
          let retrieval =
            match f.retrieval with
            | Some r -> Printf.sprintf "%s %dx" (reading_heat_label r.heat) r.retrieval_count
            | None -> reading_say lang ~ko:"조회 기록을 확인할 수 없음" ~en:"Retrieval history unavailable"
          in
          push_wrapped ~rail:Theme.Status_ok
            ~tone:(Reading_status { tone = Theme.Status_ok; bold = true })
            (Printf.sprintf "+ %s  ·  [%s] %s  ·  %s" scope_s f.category
               f.origin retrieval);
          push_wrapped ~tone:(Reading_whisper { italic = true })
            ("ID: " ^ f.memory_id);
          push_blank ();
          push_markdown ~rail:Theme.Status_ok f.text
      | Knowledge_state.Keeper_updated u ->
          push_wrapped ~rail:Theme.Status_active
            ~tone:(Reading_status { tone = Theme.Status_active; bold = true })
            (Printf.sprintf "~ %s  ·  [%s] %s %s" scope_s u.after.category
               (reading_relation_label ~lang u.relation)
               (memory_change_time ~rev:u.at_rev ~at:u.at_unix));
          push_blank ();
          push_section ~rail:Theme.Status_critical
            (reading_say lang ~ko:"이전 (Before)" ~en:"Before");
          push_markdown ~rail:Theme.Status_critical u.before.text;
          push_blank ();
          push_section ~rail:Theme.Status_ok
            (reading_say lang ~ko:"이후 (After)" ~en:"After");
          Option.iter (fun source -> push_wrapped ~rail:Theme.Status_ok ~tone:(Reading_whisper { italic = false }) source)
            (memory_successor_source ~lang u.after_source);
          push_markdown ~rail:Theme.Status_ok u.after.text
      | Knowledge_state.Keeper_retracted r ->
          push_wrapped ~rail:Theme.Status_critical
            ~tone:(Reading_status { tone = Theme.Status_critical; bold = true })
            (Printf.sprintf "- %s  ·  [%s] %s  ·  %s" scope_s r.category
               (memory_change_time ~rev:r.removed_at_rev ~at:r.at_unix) (Option.value ~default:"" r.removed_by));
          (match r.drop_reason with
          | Some rs -> push_kv (reading_say lang ~ko:"사유" ~en:"Reason") rs
          | None -> ());
          push_blank ();
          push_markdown ~rail:Theme.Status_critical r.text
      | Knowledge_state.Keeper_invalidated inv ->
          push_wrapped ~rail:Theme.Status_attention
            ~tone:(Reading_status { tone = Theme.Status_attention; bold = true })
            (Printf.sprintf "! %s  ·  %s" scope_s (memory_change_time ~rev:inv.at_rev ~at:inv.at_unix));
          push_kv
            (reading_say lang ~ko:"유실된 전제" ~en:"Missing premises")
            (String.concat ", " inv.missing_premise_ids);
          push_blank ();
          push_markdown ~rail:Theme.Status_attention inv.text
      | Knowledge_state.World_current c ->
          push_markdown ~rail:Theme.Status_active c.claim;
          push_kv (reading_say lang ~ko:"공유 단계" ~en:"Stage") c.stage;
          List.iter (push_wrapped ~tone:Reading_primary) c.supporting_keepers
      | Knowledge_state.World_added e ->
          let tone = Theme.Status_ok in
          push_wrapped ~rail:tone ~tone:(Reading_status { tone; bold = true })
            (Printf.sprintf "%s · %s  ·  #%d [%s]" (world_change_label ~lang item) scope_s e.seq e.fact_id);
          push_kv (reading_say lang ~ko:"시각" ~en:"Recorded at") e.recorded_at;
          push_blank ();
          Option.iter (push_kv (reading_say lang ~ko:"기록 작성자" ~en:"Recorded by")) e.author_keeper;
          push_markdown ~rail:tone e.summary;
          Option.iter push_markdown e.claim_text;
          let kvs = reading_json_kv_summary e.payload in
          if kvs <> [] then begin
            push_blank ();
            List.iter (fun (k, v) -> push_kv k v) kvs
          end
      | Knowledge_state.World_retracted e ->
          let tone = Theme.Status_critical in
          push_wrapped ~rail:tone ~tone:(Reading_status { tone; bold = true })
            (Printf.sprintf "- %s  ·  #%d [%s]" scope_s e.seq e.fact_id);
          push_kv (reading_say lang ~ko:"시각" ~en:"Recorded at") e.recorded_at;
          push_blank ();
          Option.iter (push_kv (reading_say lang ~ko:"기록 작성자" ~en:"Recorded by")) e.author_keeper;
          push_markdown ~rail:tone e.summary;
          Option.iter push_markdown e.claim_text;
          let kvs = reading_json_kv_summary e.payload in
          if kvs <> [] then begin
            push_blank ();
            List.iter (fun (k, v) -> push_kv k v) kvs
          end
      | Knowledge_state.World_updated u ->
          push_wrapped ~rail:Theme.Status_active
            ~tone:(Reading_status { tone = Theme.Status_active; bold = true })
            (Printf.sprintf "%s · %s  ·  #%d [%s]" (world_change_label ~lang item) scope_s u.seq u.fact_id);
          push_kv (reading_say lang ~ko:"시각" ~en:"Recorded at") u.recorded_at;
          push_blank ();
          Option.iter (push_kv (reading_say lang ~ko:"기록 작성자" ~en:"Recorded by")) u.author_keeper;
          push_markdown ~rail:Theme.Status_active u.summary;
          Option.iter (fun text ->
            push_section (reading_say lang ~ko:"이전 문장" ~en:"Previous claim"); push_markdown text) u.before_text;
          Option.iter (fun text ->
            push_section (reading_say lang ~ko:"이때의 문장" ~en:"Claim at this change"); push_markdown text) u.claim_text;
          let b_kvs = reading_json_kv_summary u.before in
          if b_kvs <> [] then begin
            push_blank ();
            push_section ~rail:Theme.Status_critical
              (reading_say lang ~ko:"이전 (Before)" ~en:"Before");
            List.iter (fun (k, v) -> push_kv k v) b_kvs
          end;
          let a_kvs = reading_json_kv_summary u.after in
          if a_kvs <> [] then begin
            push_blank ();
            push_section ~rail:Theme.Status_ok
              (reading_say lang ~ko:"이후 (After)" ~en:"After");
            List.iter (fun (k, v) -> push_kv k v) a_kvs
          end));
  List.rev !acc

let wiki_reading_for ~slug t =
  match t.Knowledge_state.wiki_reading with
  | Some reading when String.equal reading.Knowledge_state.reading_page slug -> Some reading
  | Some _ | None -> None

let verified_window window (range : Wire_memory_diff.memory_diff_range) =
  match window with
  | Knowledge_state.Window_revs {from_rev; to_rev} ->
    Option.is_none range.window && range.from_rev = Some from_rev && range.to_rev = Some to_rev
  | Knowledge_state.Window_24h | Knowledge_state.Window_7d | Knowledge_state.Window_30d ->
    range.window = Knowledge_state.memory_diff_window_query window &&
    (match range.from_unix, range.to_unix with
     | Some lo, Some hi -> Float.is_finite lo && Float.is_finite hi && lo < hi
     | None, _ | Some _, None -> false)

let json_has_kv_summary = function
  | `Assoc (_ :: _) -> true
  | `Assoc [] | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _
  | `Null ->
      false

let memory_diff_item_lines = function
  | Knowledge_state.Keeper_added _ | Knowledge_state.Keeper_retracted _ | Knowledge_state.Keeper_invalidated _ -> 2
  | Knowledge_state.Keeper_updated _ -> 3
  | Knowledge_state.World_current _ | Knowledge_state.World_added _ | Knowledge_state.World_retracted _ -> 1
  | Knowledge_state.World_updated u ->
      1
      + (if json_has_kv_summary u.before then 1 else 0)
      + (if json_has_kv_summary u.after then 1 else 0)
