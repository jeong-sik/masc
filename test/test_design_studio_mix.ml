(* masc.design_studio_worker, deterministic mixing desk (DS-5):
   verifies every clause of the confirmed mixing-desk contract
   (c-1edfc5cbfb3519c32cc947428dc14403) across both Design_studio_mix and the
   Operator wire actions ("foundation", "mix_preview", "mix_apply"). *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called
module Call = Lane_addon_call_context

let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))
let numbers = Alcotest.(check (list int))
let is what expected found = Alcotest.(check bool) what expected found

(* -- Foundation-aware played engine for multi-facet tests. -- *)

let is_space = function ' ' | '\t' -> true | _ -> false
let is_lower = function 'a' .. 'z' -> true | _ -> false
let is_digit = function '0' .. '9' -> true | _ -> false
let is_alpha = function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false
let is_ident_body = function 'a' .. 'z' | '0' .. '9' | '-' -> true | _ -> false

let strip_reason text =
  let len = String.length text in
  let rec find i in_quote =
    if i >= len then String.trim text
    else if text.[i] = '"' then find (i + 1) (not in_quote)
    else if (not in_quote) && is_space text.[i] && i + 8 < len
            && String.equal (String.sub text (i + 1) 7) "because"
            && is_space text.[i + 8]
    then String.trim (String.sub text 0 i)
    else find (i + 1) in_quote
  in
  find 0 false

let needs_in_expr expr =
  let trimmed = String.trim expr in
  let len = String.length trimmed in
  if len = 0 || trimmed.[0] = '"' then []
  else
    let rec skip_spaces i = if i < len && is_space trimmed.[i] then skip_spaces (i + 1) else i in
    let rec skip_quote i =
      if i >= len then len else if trimmed.[i] = '"' then i + 1 else skip_quote (i + 1)
    in
    let rec skip_hex i =
      if i < len && (is_digit trimmed.[i] || is_alpha trimmed.[i]) then skip_hex (i + 1) else i
    in
    let rec skip_num i =
      if i < len && (is_digit trimmed.[i] || (trimmed.[i] = '.' && i + 1 < len && is_digit trimmed.[i + 1])) then
        skip_num (i + 1)
      else
        let rec skip_unit j =
          if j < len && (is_alpha trimmed.[j] || trimmed.[j] = '%') then skip_unit (j + 1) else j
        in
        skip_unit i
    in
    let rec read_id i =
      if i < len && is_ident_body trimmed.[i] then read_id (i + 1)
      else if i + 1 < len && trimmed.[i] = '.' && (is_lower trimmed.[i + 1] || is_digit trimmed.[i + 1]) then
        read_id (i + 2)
      else i
    in
    let rec scan i acc =
      if i >= len then List.rev acc
      else
        let c = trimmed.[i] in
        if is_space c then scan (i + 1) acc
        else if c = '"' then scan (skip_quote (i + 1)) acc
        else if c = '#' then scan (skip_hex (i + 1)) acc
        else if is_digit c || (c = '.' && i + 1 < len && is_digit trimmed.[i + 1]) then scan (skip_num i) acc
        else if is_lower c then
          let j = read_id (i + 1) in
          let id = String.sub trimmed i (j - i) in
          let next = skip_spaces j in
          if next < len && trimmed.[next] = '(' then scan j acc
          else if String.equal id "dark" && next < len && trimmed.[next] = ':' then scan (next + 1) acc
          else scan j (if List.mem id acc then acc else id :: acc)
        else scan (i + 1) acc
    in
    scan 0 []

let facet_names = [ "colour"; "type"; "scale"; "space"; "shape"; "motion" ]

let parse_foundation_for_test raw =
  let raw_lines =
    String.split_on_char '\n' raw
    |> List.map String.trim
    |> List.filter (fun s -> not (String.equal s ""))
  in
  let name, rest =
    match raw_lines with
    | first :: more when String.starts_with ~prefix:"foundation " first ->
      String.trim (String.sub first 11 (String.length first - 11)), more
    | lines -> "slow-bread", lines
  in
  let rec go facet acc = function
    | [] -> List.rev acc
    | line :: more when List.mem line facet_names -> go (Some line) acc more
    | line :: more when String.starts_with ~prefix:"keep " line ->
      let body = strip_reason line in
      let key =
        match String.split_on_char ' ' body with
        | "keep" :: head :: _ -> "keep " ^ head
        | _ -> body
      in
      let sort = if String.starts_with ~prefix:"keep sizes" body then "keep scale" else "keep" in
      let entry =
        `Assoc [ "key", string key; "sort", string sort; "needs", `List []; "text", string line ]
      in
      go facet (entry :: acc) more
    | line :: more ->
      (match String.index_opt line '=' with
       | None -> go facet acc more
       | Some eq ->
         let key = String.trim (String.sub line 0 eq) in
         let rhs = strip_reason (String.sub line (eq + 1) (String.length line - eq - 1)) in
         let needs = needs_in_expr rhs in
         let sort =
           if String.equal key "screen" then "top"
           else Option.value facet ~default:"colour"
         in
         let entry =
           `Assoc
             [
               "key", string key;
               "sort", string sort;
               "needs", `List (List.map string needs);
               "text", string line;
             ]
         in
         go facet (entry :: acc) more)
  in
  `Assoc [ "name", string name; "lines", `List (go None [] rest) ]

let start_mix_studio ~sw folder =
  let run = start ~sw folder in
  let drawn_dir = Bytes.create (Filename.concat folder "drawn") in
  let base_reply = run.played.reply in
  run.played.reply <-
    (fun asked ->
       match asked.ask with
       | "read" -> Answers (parse_foundation_for_test (text_of (get "text" asked.question)))
       | "draw" ->
         let draft_tag = Bytes.name (Yojson.Safe.to_string (Yojson.Safe.sort (get "draft" asked.question))) in
         let frames = List.map text_of (list_of (get "frames" asked.question)) in
         Answers (drawing drawn_dir draft_tag frames)
       | _ -> base_reply asked);
  run

(* -- Operator call helpers. -- *)

let action kind more : Yojson.Safe.t = `Assoc [ "action", `Assoc (("kind", string kind) :: more) ]

let operates run arguments =
  match structured (State.answer run.worker Operator.tool.name (Some arguments)) with
  | None -> Alcotest.fail "the host ends this worker"
  | Some answer ->
    let does_, answer = Call.inspect_operator_reply answer in
    text_of (get "status" answer), get "result" answer, does_

let draw_draft run ~design ~foundation ~page_text =
  let args =
    [
      "design", string design;
      "brief", string "동네 빵집 첫 화면";
      "page", string page_text;
      "foundation", string foundation;
      "frames", `List [ string "390" ];
    ]
  in
  ignore (does run "design_draw" args : told)

let render_of run ~design n =
  let design_rec = Option.get (ok (Store.read run.kit.store (fun db -> Designs.find db design))) in
  let draft_rec = Option.get (ok (Store.read run.kit.store (fun db -> Drafts.find db ~design n))) in
  match Mix.current_render run.kit design_rec draft_rec with
  | Some r -> r
  | None -> Alcotest.failf "expected %s/%d to be drawn" design n

let pin_of run ~design n = { Mix.design; draft = n; render = render_of run ~design n }

let foundation_a =
  String.concat "\n"
    [
      "foundation slow-bread";
      "colour";
      "  paper = #faf6ee because 따뜻한 종이";
      "  ink = clear(#222222, paper, 7) because 본문 대비";
      "type";
      "  title.face = \"Pretendard\", sans-serif because 기본 제목";
      "  body.face = \"Pretendard\", sans-serif";
      "scale";
      "  text.size = 16px";
      "  title.size = text.size * 2";
      "keep sizes <= 4";
    ]

let foundation_b_with_title title_face =
  String.concat "\n"
    [
      "foundation slow-bread";
      "colour";
      "  paper = #12151a because 어두운 배경";
      "  ink = clear(#f0f4f8, paper, 7)";
      "type";
      Printf.sprintf "  title.face = %s because 명조 제목" title_face;
      "  body.face = \"Noto Sans KR\", sans-serif";
      "scale";
      "  text.size = 18px";
      "  title.size = text.size * 2.5";
      "keep sizes <= 4";
    ]

let foundation_b = foundation_b_with_title "\"Gowun Batang\", serif"

let setup_ab ~sw folder =
  let run = start_mix_studio ~sw folder in
  draw_draft run ~design:"slow-bread" ~foundation:foundation_a ~page_text:"<h1>느린빵 A</h1>";
  draw_draft run ~design:"slow-bread" ~foundation:foundation_b ~page_text:"<h1>느린빵 B</h1>";
  run

let token_by_name (lines : Mix.token_line list) name =
  match List.find_opt (fun (l : Mix.token_line) -> String.equal l.name name) lines with
  | Some line -> line
  | None -> Alcotest.failf "missing token %s" name

(* -- Contract Clause 1: deterministic take + ordered amend across fresh instances. -- *)

let clause_1_deterministic_across_fresh_instances () =
  let run_once ~clock_offset folder =
    Eio_mock.Backend.run (fun () ->
        Eio.Switch.run (fun sw ->
            let run = setup_ab ~sw folder in
            pass run.clock clock_offset;
            let base = pin_of run ~design:"slow-bread" 1 in
            let donor = pin_of run ~design:"slow-bread" 2 in
            let req =
              {
                Mix.base;
                donor = Some donor;
                facets = [ Foundation.Type ];
                amend = [ "paper", "#f5efe2"; "text.size", "17px" ];
                note = "B 글자 + A 색 + 미세 조정";
              }
            in
            let preview =
              match Mix.preview_mix run.kit req with
              | Ok p -> p
              | Error e -> Alcotest.fail (Mix.error_message e)
            in
            (* preview_mix is strictly read-only: zero DB mutation. *)
            numbers "preview mutates nothing" [ 2; 1 ] (kept run);
            let applied =
              match Mix.apply_mix run.kit req with
              | Ok a -> a
              | Error e -> Alcotest.fail (Mix.error_message e)
            in
            Alcotest.(check int) "new draft number" 3 applied.draft;
            Alcotest.(check int) "from base" 1 applied.from;
            is "drawn state" true (applied.state = Mix.Drawn);
            let saved =
              Option.get (ok (Store.read run.kit.store (fun db -> Drafts.find db ~design:"slow-bread" applied.draft)))
            in
            let saved_words = ok (Words.get run.kit.kept saved.words) in
            let saved_foundation = Option.get saved_words.foundation in
            preview, applied, saved_foundation))
  in
  let p1, a1, f1 = in_a_folder (run_once ~clock_offset:10.) in
  let p2, a2, f2 = in_a_folder (run_once ~clock_offset:999.) in
  (* Verify B font, A color, amended values, preserved rationale. *)
  let title_face = token_by_name p1.lines "title.face" in
  let body_face = token_by_name p1.lines "body.face" in
  let paper = token_by_name p1.lines "paper" in
  let ink = token_by_name p1.lines "ink" in
  let text_size = token_by_name p1.lines "text.size" in
  check "B title font" "\"Gowun Batang\", serif" title_face.value;
  check "B title font origin" "taken" (Mix.origin_text title_face.origin);
  check "B body font" "\"Noto Sans KR\", sans-serif" body_face.value;
  check "B body font origin" "taken" (Mix.origin_text body_face.origin);
  check "amended paper value" "#f5efe2" paper.value;
  check "paper post_take_value kept" "#faf6ee" paper.post_take_value;
  check "paper origin amended" "amended" (Mix.origin_text paper.origin);
  Alcotest.(check (option string)) "paper rationale preserved" (Some "따뜻한 종이") paper.because;
  check "A ink untouched" "clear(#222222, paper, 7)" ink.value;
  check "A ink origin base" "base" (Mix.origin_text ink.origin);
  texts "A ink deps" [ "paper" ] ink.deps;
  check "amended text.size" "17px" text_size.value;
  check "text.size origin amended" "amended" (Mix.origin_text text_size.origin);
  (* Byte-identical across two completely fresh instances (ignoring draft number & timestamp). *)
  check "foundation text byte-identical" (Foundation.text f1) (Foundation.text f2);
  is "saved foundation structs identical" true (f1 = f2);
  is "preview lines identical" true (p1.lines = p2.lines);
  is "preview promises identical" true (p1.promises = p2.promises);
  texts "dependency order identical" p1.order p2.order;
  texts "applied order identical" a1.order a2.order;
  texts "changed names identical" p1.changed_names p2.changed_names;
  texts "applied changed names identical" a1.changed_names a2.changed_names;
  is "took provenance identical" true (a1.took = a2.took && a1.took = [ Foundation.Type, "slow-bread/2" ])

(* -- Contract Clause 2: reverting amend restores exact post-take values. -- *)

let clause_2_reverting_amend_restores_post_take ~sw folder =
  let run = setup_ab ~sw folder in
  let base = pin_of run ~design:"slow-bread" 1 in
  let donor = pin_of run ~design:"slow-bread" 2 in
  let preview_with amend =
    match Mix.preview_mix run.kit { Mix.base; donor = Some donor; facets = [ Foundation.Type ]; amend; note = "" } with
    | Ok p -> p
    | Error e -> Alcotest.fail (Mix.error_message e)
  in
  let post_take = preview_with [] in
  let edited = preview_with [ "paper", "#f5efe2"; "title.face", "\"MaruBuri\", serif" ] in
  is "edited differs from post_take" false (String.equal (Foundation.text post_take.foundation) (Foundation.text edited.foundation));
  check "edited paper is amended" "amended" (Mix.origin_text (token_by_name edited.lines "paper").origin);
  check "edited title.face is amended" "amended" (Mix.origin_text (token_by_name edited.lines "title.face").origin);
  (* Way 1: drop overrides (reset button). *)
  let reset_empty = preview_with [] in
  check "reset via empty amend restores text" (Foundation.text post_take.foundation) (Foundation.text reset_empty.foundation);
  is "reset via empty amend restores lines" true (post_take.lines = reset_empty.lines);
  (* Way 2: sequential ordered amend restoring original post-take values, including reverting added | dark:. *)
  let reverted =
    preview_with
      [
        "paper", "#f5efe2 | dark: #181a1f";
        "title.face", "\"MaruBuri\", serif";
        "paper", "#faf6ee";
        "title.face", "\"Gowun Batang\", serif";
      ]
  in
  check "reverted text byte-identical to post_take" (Foundation.text post_take.foundation) (Foundation.text reverted.foundation);
  is "reverted lines byte-identical to post_take" true (post_take.lines = reverted.lines);
  Alcotest.(check (option string)) "reverted dark cleared back to post_take None" None (token_by_name reverted.lines "paper").dark;
  texts "reverted order identical" post_take.order reverted.order;
  texts "reverted changed_names identical" post_take.changed_names reverted.changed_names;
  check "reverted paper back to base origin" "base" (Mix.origin_text (token_by_name reverted.lines "paper").origin);
  check "reverted title.face back to taken origin" "taken" (Mix.origin_text (token_by_name reverted.lines "title.face").origin)

(* -- Contract Clause 3: saved mixed draft traces both parents; both parents stay byte-identical. -- *)

let clause_3_provenance_and_immutable_parents ~sw folder =
  let run = setup_ab ~sw folder in
  let snapshot studio n =
    let draft = Option.get (ok (Store.read studio.kit.store (fun db -> Drafts.find db ~design:"slow-bread" n))) in
    let raw_words = ok (Bytes.get studio.kit.kept draft.words) in
    draft, raw_words
  in
  let a_before, a_bytes_before = snapshot run 1 in
  let b_before, b_bytes_before = snapshot run 2 in
  let base_render = render_of run ~design:"slow-bread" 1 in
  let donor_render = render_of run ~design:"slow-bread" 2 in
  let note = String.concat " " (List.init 70 (fun _ -> "천천히 구운")) in
  let mix_args =
    [
      "design", string "slow-bread";
      "base_draft", `Int 1;
      "base_render", string base_render;
      "donor_draft", `Int 2;
      "donor_render", string donor_render;
      "facets", `List [ string "type" ];
      "amend", `List [ `Assoc [ "name", string "paper"; "value", string "#f3ece0" ] ];
      "note", string note;
    ]
  in
  let p_status, p_result, p_effect = operates run (action "mix_preview" mix_args) in
  check "mix_preview confirmed" "confirmed" p_status;
  is "mix_preview declares Reads_only" true (p_effect = Some Call.Reads_only);
  check "mix_preview took type -> slow-bread/2" "slow-bread/2" (text_of (get "type" (get "took" p_result)));
  numbers "mix_preview creates no draft" [ 2; 1 ] (kept run);
  let status, result, effect_ = operates run (action "mix_apply" mix_args) in
  check "mix_apply confirmed" "confirmed" status;
  is "mix_apply declares May_change" true (effect_ = Some Call.May_change);
  is "mix_apply returns draft 3" true (get "draft" result = `Int 3);
  is "mix_apply returns from 1" true (get "from" result = `Int 1);
  check "mix_apply returns took type -> slow-bread/2" "slow-bread/2" (text_of (get "type" (get "took" result)));
  check "mix_apply returns drawn state" "drawn" (text_of (get "state" result));
  (* Reopen from a fresh worker instance against the same SQLite state directory. *)
  let reopened = start_mix_studio ~sw folder in
  let saved = Option.get (ok (Store.read reopened.kit.store (fun db -> Drafts.find db ~design:"slow-bread" 3))) in
  Alcotest.(check (option int)) "reopened parent traces to A" (Some 1) saved.parent;
  is "reopened took traces to B" true (saved.took = [ Foundation.Type, "slow-bread/2" ]);
  check "reopened note, as long as that of any other draft" note saved.note;
  let mixed_render = render_of reopened ~design:"slow-bread" 3 in
  let f_status, f_result, f_effect =
    operates reopened
      (action "foundation" [ "design", string "slow-bread"; "draft", `Int 3; "render", string mixed_render ])
  in
  check "reopened foundation confirmed" "confirmed" f_status;
  is "foundation declares Reads_only" true (f_effect = Some Call.Reads_only);
  check "reopened foundation render verified" mixed_render (text_of (get "render" f_result));
  (* Both original parents remain 100% byte-identical across reopen. *)
  let a_after, a_bytes_after = snapshot reopened 1 in
  let b_after, b_bytes_after = snapshot reopened 2 in
  is "parent A row unchanged" true (a_before = a_after);
  check "parent A bytes byte-identical" a_bytes_before a_bytes_after;
  is "parent B row unchanged" true (b_before = b_after);
  check "parent B bytes byte-identical" b_bytes_before b_bytes_after

(* -- Contract Clause 4: changing only B's font changes only that font in mix output. -- *)

let clause_4_changing_only_b_font_changes_only_that_font ~sw folder =
  let run = setup_ab ~sw folder in
  let foundation_b_prime = foundation_b_with_title "\"Nanum Myeongjo\", serif" in
  draw_draft run ~design:"slow-bread" ~foundation:foundation_b_prime ~page_text:"<h1>느린빵 B</h1>";
  let base = pin_of run ~design:"slow-bread" 1 in
  let donor_b = pin_of run ~design:"slow-bread" 2 in
  let donor_b_prime = pin_of run ~design:"slow-bread" 3 in
  let amend = [ "paper", "#f5efe2" ] in
  let run_preview donor =
    match Mix.preview_mix run.kit { Mix.base; donor = Some donor; facets = [ Foundation.Type ]; amend; note = "" } with
    | Ok p -> p
    | Error e -> Alcotest.fail (Mix.error_message e)
  in
  let out_b = run_preview donor_b in
  let out_b_prime = run_preview donor_b_prime in
  let differing_names =
    List.filter_map
      (fun (l1 : Mix.token_line) ->
         let l2 = token_by_name out_b_prime.lines l1.name in
         if l1 = l2 then None else Some l1.name)
      out_b.lines
  in
  texts "ONLY title.face differs in mix output" [ "title.face" ] differing_names;
  check "B title.face" "\"Gowun Batang\", serif" (token_by_name out_b.lines "title.face").value;
  check "B' title.face" "\"Nanum Myeongjo\", serif" (token_by_name out_b_prime.lines "title.face").value;
  texts "dependency order unchanged" out_b.order out_b_prime.order;
  is "promises unchanged" true (out_b.promises = out_b_prime.promises)

(* -- Contract Clause 5: re-rendering B fails closed for old donor_render. -- *)

let clause_5_rerendering_b_fails_closed ~sw folder =
  let run = setup_ab ~sw folder in
  let render_a = render_of run ~design:"slow-bread" 1 in
  let render_b_old = render_of run ~design:"slow-bread" 2 in
  let old_b_pic =
    match String.split_on_char ':' render_b_old with
    | [ _; sha ] -> sha
    | _ -> Alcotest.fail "unexpected render_id format"
  in
  let req_old_b =
    {
      Mix.base = { design = "slow-bread"; draft = 1; render = render_a };
      donor = Some { design = "slow-bread"; draft = 2; render = render_b_old };
      facets = [ Foundation.Type ];
      amend = [];
      note = "";
    }
  in
  (* Before re-render, preview succeeds. *)
  is "preview succeeds before re-render" true (Result.is_ok (Mix.preview_mix run.kit req_old_b));
  (* Re-render ONLY B with a brand-new drawing row. *)
  let drawn_dir = Bytes.create (Filename.concat folder "drawn") in
  let newer_b = drawing drawn_dir "redrawn-B-v2" [ "390" ] in
  ok
    (Store.write run.kit.store (fun db ->
         Store.add db "UPDATE drawings SET drawn = ? WHERE drawn LIKE ?"
           [ Store.json newer_b; Store.text ("%" ^ old_b_pic ^ "%") ]));
  let render_a_now = render_of run ~design:"slow-bread" 1 in
  let render_b_new = render_of run ~design:"slow-bread" 2 in
  check "A render unchanged" render_a render_a_now;
  is "B render changed" false (String.equal render_b_old render_b_new);
  (* Direct API fails closed for BOTH preview_mix and apply_mix with old donor_render. *)
  (match Mix.preview_mix run.kit req_old_b with
   | Error (Mix.Render_mismatch { role = Donor; design = "slow-bread"; draft = 2; expected; actual }) ->
     check "expected old render" render_b_old expected;
     check "actual new render" render_b_new actual
   | Ok _ -> Alcotest.fail "preview_mix must fail closed on stale donor_render"
   | Error other -> Alcotest.fail ("unexpected error: " ^ Mix.error_message other));
  (match Mix.apply_mix run.kit req_old_b with
   | Error (Mix.Render_mismatch { role = Donor; design = "slow-bread"; draft = 2; expected; actual }) ->
     check "apply expected old render" render_b_old expected;
     check "apply actual new render" render_b_new actual
   | Ok _ -> Alcotest.fail "apply_mix must fail closed on stale donor_render"
   | Error other -> Alcotest.fail ("unexpected error: " ^ Mix.error_message other));
  (* Operator API fails closed with failed_before_effect & Reads_only, zero drafts created. *)
  let stale_args =
    [
      "design", string "slow-bread";
      "base_draft", `Int 1;
      "base_render", string render_a;
      "donor_draft", `Int 2;
      "donor_render", string render_b_old;
      "facets", `List [ string "type" ];
    ]
  in
  List.iter
    (fun kind ->
       let status, result, effect_ = operates run (action kind stale_args) in
       check (kind ^ " rejected") "failed_before_effect" status;
       is (kind ^ " no side effect") true (effect_ = Some Call.Reads_only);
       is (kind ^ " has reason message") true (text_of (get "message" result) <> ""))
    [ "mix_preview"; "mix_apply" ];
  (* Stale render on foundation read also fails closed. *)
  let f_status, _, f_effect =
    operates run
      (action "foundation" [ "design", string "slow-bread"; "draft", `Int 2; "render", string render_b_old ])
  in
  check "stale foundation rejected" "failed_before_effect" f_status;
  is "stale foundation Reads_only" true (f_effect = Some Call.Reads_only);
  numbers "zero new drafts persisted on stale rejections" [ 2; 1 ] (kept run);
  (* Re-pinning to the new donor render succeeds cleanly. *)
  let req_new_b = { req_old_b with donor = Some { design = "slow-bread"; draft = 2; render = render_b_new } } in
  is "preview succeeds after re-pinning to new render" true (Result.is_ok (Mix.preview_mix run.kit req_new_b))

(* -- Dependency closure pulled from donor & flaw/invalid-amend rejection. -- *)

let dependency_closure_and_flaw_rejection ~sw folder =
  let run = start_mix_studio ~sw folder in
  let f_a =
    String.concat "\n"
      [
        "foundation slow-bread";
        "colour";
        "  paper = #ffffff";
        "type";
        "  title.face = \"Pretendard\", sans-serif";
      ]
  in
  let f_b =
    String.concat "\n"
      [
        "foundation slow-bread";
        "colour";
        "  paper = #101010";
        "space";
        "  font.base = \"Gowun Batang\", serif";
        "type";
        "  title.face = font.base";
      ]
  in
  draw_draft run ~design:"slow-bread" ~foundation:f_a ~page_text:"<h1>A</h1>";
  draw_draft run ~design:"slow-bread" ~foundation:f_b ~page_text:"<h1>B</h1>";
  let base = pin_of run ~design:"slow-bread" 1 in
  let donor = pin_of run ~design:"slow-bread" 2 in
  (* Taking Type from B pulls font.base (transitive dependency under Space) automatically. *)
  let preview =
    match Mix.preview_mix run.kit { Mix.base; donor = Some donor; facets = [ Foundation.Type ]; amend = []; note = "" } with
    | Ok p -> p
    | Error e -> Alcotest.fail (Mix.error_message e)
  in
  texts "transitive dep pulled from donor" [ "font.base" ] preview.pulled_deps;
  let pos name =
    let rec idx i = function
      | [] -> Alcotest.failf "%s not in order" name
      | h :: _ when String.equal h name -> i
      | _ :: t -> idx (i + 1) t
    in
    idx 0 preview.order
  in
  is "dependency ordered before dependent" true (pos "font.base" < pos "title.face");
  (* Amending to reference a missing token fails closed via Design_lines_laws.order. *)
  (match Mix.preview_mix run.kit { Mix.base; donor = None; facets = []; amend = [ "paper", "ghost.color" ]; note = "" } with
   | Error (Mix.Flawed_foundation (Foundation.Lacks { who = "paper"; what = "ghost.color" })) -> ()
   | Ok _ -> Alcotest.fail "missing dependency must be rejected"
   | Error other -> Alcotest.fail ("unexpected error: " ^ Mix.error_message other));
  (* Self-cycle fails closed via Design_lines_laws.order. *)
  (match Mix.preview_mix run.kit { Mix.base; donor = None; facets = []; amend = [ "paper", "paper" ]; note = "" } with
   | Error (Mix.Flawed_foundation (Foundation.Runs_in_a_circle _)) -> ()
   | Ok _ -> Alcotest.fail "cycle must be rejected"
   | Error other -> Alcotest.fail ("unexpected error: " ^ Mix.error_message other));
  (* Unknown token and newline injection fail closed. *)
  (match Mix.preview_mix run.kit { Mix.base; donor = None; facets = []; amend = [ "no.such", "#000" ]; note = "" } with
   | Error (Mix.Unknown_token "no.such") -> ()
   | Ok _ -> Alcotest.fail "unknown token must be rejected"
   | Error other -> Alcotest.fail ("unexpected error: " ^ Mix.error_message other));
  (* Expression grammar validation: invalid hex, unit, function, arity, trailing token, newline injection. *)
  List.iter
    (fun (label, bad_value) ->
       match Mix.preview_mix run.kit { Mix.base; donor = None; facets = []; amend = [ "paper", bad_value ]; note = "" } with
       | Error (Mix.Invalid_amend { name = "paper"; why = _ }) -> ()
       | Ok _ -> Alcotest.failf "%s (%s) must be rejected" label bad_value
       | Error other -> Alcotest.failf "%s unexpected error: %s" label (Mix.error_message other))
    [
      "invalid hex", "#zzzzzz";
      "invalid hex length", "#12345";
      "unsupported unit", "16rem";
      "unsupported function", "rgb(0, 0, 0)";
      "wrong arity", "mix(paper, #000)";
      "trailing tokens", "12px 12px";
      "oklch out of range", "oklch(1.5 0.1 200)";
      "newline injection", "#000\nkeep sizes <= 99";
      "font under colour without quotes", "White";
      "font list under colour without quotes", "Gowun Batang, serif";
      "token name in a font list", "\"Gowun Batang\", title.face";
      "token name in own", "own(title.face)";
    ];
  (* Font stacks are read as in CSS and have zero token deps. *)
  List.iter
    (fun stack ->
       match Mix.preview_mix run.kit { Mix.base; donor = None; facets = []; amend = [ "title.face", stack ]; note = "" } with
       | Ok p -> texts (stack ^ " has no deps") [] (token_by_name p.lines "title.face").deps
       | Error e -> Alcotest.failf "%s: %s" stack (Mix.error_message e))
    [
      "(\"Gowun Batang\", serif)";
      "Gowun Batang, 'Noto Serif KR', Source Serif 4, serif";
      "iA Writer Quattro";
      "-apple-system, 돋움, sans-serif";
      "own(\"Gowun Batang\", serif)";
      "own(Pretendard, sans-serif)";
    ];
  (* No-op apply_mix fails closed without creating a duplicate draft (both with and without a foundation). *)
  (match Mix.apply_mix run.kit { Mix.base; donor = None; facets = []; amend = []; note = "" } with
   | Error Mix.No_changes -> ()
   | Ok _ -> Alcotest.fail "no-op mix_apply must be rejected"
   | Error other -> Alcotest.fail ("unexpected error: " ^ Mix.error_message other));
  ignore
    (does run "design_draw"
       [
         "design", string "plain-page";
         "brief", string "토대 없는 페이지";
         "page", string "<p>토대 없음</p>";
         "frames", `List [ string "390" ];
       ]
     : told);
  let plain_pin = pin_of run ~design:"plain-page" 1 in
  (match Mix.apply_mix run.kit { Mix.base = plain_pin; donor = None; facets = []; amend = []; note = "" } with
   | Error Mix.No_changes -> ()
   | Ok _ -> Alcotest.fail "empty-foundation no-op mix_apply must be rejected"
   | Error other -> Alcotest.fail ("unexpected error: " ^ Mix.error_message other));
  numbers "zero drafts created by rejected calls" [ 2; 1 ] (kept run)

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_mix"
    [
      "contract c-1edfc5cbfb3519c32cc947428dc14403",
      [
        Alcotest.test_case "clause 1: deterministic take + amend across fresh instances" `Quick
          clause_1_deterministic_across_fresh_instances;
        test "clause 2: reverting amend restores exact post-take values" clause_2_reverting_amend_restores_post_take;
        test "clause 3: saved draft traces both parents and originals remain byte-identical"
          clause_3_provenance_and_immutable_parents;
        test "clause 4: changing only B font changes only that font in output"
          clause_4_changing_only_b_font_changes_only_that_font;
        test "clause 5: re-rendering B fails closed for stale donor_render" clause_5_rerendering_b_fails_closed;
      ];
      "laws and guards",
      [ test "transitive dependency closure and fail-closed guards" dependency_closure_and_flaw_rejection ];
    ]
