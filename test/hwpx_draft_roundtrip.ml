(** The manual suite supplies a disposable working directory and a PNG.
    Use the actual attachment, export and rendition paths in both directions. *)
module Image = Masc.Document_renderer_image
module Renderer = Masc.Document_renderer
module Drafts = Masc.Artifact_draft_store
module Publications = Masc.Published_artifact_store

let or_fail message = function
  | Ok value -> value
  | Error error -> failwith (message error)

let refusal refusal = failwith (Yojson.Safe.to_string (Renderer.refusal_to_json refusal))
let unavailable reason = failwith (Yojson.Safe.to_string (Renderer.unavailable_to_json reason))

let export ~base_path ~content =
  let actor = "example" in
  let request =
    Masc.Published_artifact.request_of_json
      (`Assoc
         [ "title", `String "한글 시험"
         ; "summary", `String "표와 그림"
         ; "format", `String "markdown"
         ; "content", `String content
         ])
    |> or_fail Fun.id
  in
  let art, rev =
    Publications.publish ~base_path ~author:actor request
    |> or_fail Publications.error_message
  in
  let view =
    Drafts.open_draft ~base_path ~actor ~artifact_id:art.id ~revision:rev.revision ()
    |> or_fail Drafts.open_error_message
  in
  match
    Drafts.export_draft ~base_path ~actor ~artifact_id:art.id
      ~expected_generation:view.draft.target.generation ~format:Export_format.Hwpx ()
  with
  | Drafts.Exported { attachment; _ } -> attachment
  | Drafts.Export_refused error -> refusal error
  | Drafts.Export_unavailable error -> unavailable error
  | Drafts.Unsupported_hwpx_export { reason } | Drafts.Export_invalid reason -> failwith reason
  | Drafts.Export_store_unavailable error -> failwith (Drafts.store_unavailable_to_string error)
  | Drafts.No_table -> failwith "unexpected spreadsheet export"
  | Drafts.Export_missing -> failwith "missing draft"
  | Drafts.Export_generation_changed _ -> failwith "unexpected generation change"

let reopened ~base_path ~format source_bytes =
  match
    Renderer.get_extracted_text ~base_path
      ~source_sha256:(Agent_core_sha256.digest_string source_bytes) ~format ~source_bytes ()
  with
  | Ok (text, _, _) -> text
  | Error (Renderer.Text_refused reason) -> refusal reason
  | Error (Renderer.Text_unavailable reason) -> unavailable reason
  | Error Renderer.Pdf_uses_builtin_reader -> failwith "expected a document the renderer reads"

let first_page ~base_path ~format source_bytes =
  match
    Renderer.get_page_png ~base_path
      ~source_sha256:(Agent_core_sha256.digest_string source_bytes) ~format ~source_bytes ~page:1 ()
  with
  | Ok (bytes, _, _) -> bytes
  | Error (Renderer.Page_out_of_range _) -> failwith "missing first page"
  | Error (Renderer.Page_refused reason) -> refusal reason
  | Error (Renderer.Page_unavailable reason) -> unavailable reason

(* Prints how long the export took: the log of a run is where its speed is read. *)
let export_page ~base_path ~name page format =
  let module Export = Server_published_artifact_export in
  let media_refs = Masc.Published_artifact.(extract_media_refs Html page) in
  let page () = Ok { Export.html = page; media_refs } in
  let started = Unix.gettimeofday () in
  match Export.export ~may_read:(fun _ _ -> Ok true) ~base_path ~format ~page () with
  | Ok bytes ->
    Printf.printf "%s as %s: %.1f s, %d bytes\n%!" name (Page_export_format.to_string format)
      (Unix.gettimeofday () -. started) (String.length bytes);
    bytes
  | Error Export.No_table -> failwith "the page has a table"
  | Error Export.Input_too_large -> failwith "the page is small"
  | Error Export.Input_unavailable -> failwith "the page's picture was not read"
  | Error (Export.Refused reason) -> refusal reason
  | Error (Export.Unavailable reason) -> unavailable reason

(* The size of a long report: a chart and a table in each of its sections. *)
let export_long_page ~base_path ~save =
  let section n =
    let rows =
      List.init 12 (fun month -> Printf.sprintf "<tr><td>%d월</td><td>%d</td></tr>" (month + 1) (n + month))
      |> String.concat ""
    in
    Printf.sprintf
      {|<h2>%d번 지점</h2><p>한 해 동안 달마다 센 건수입니다.</p><figure data-masc-chart="line">
<figcaption>%d번 지점 월별 건수</figcaption><table><tr><th>달</th><th>건수</th></tr>%s</table></figure>|}
      n n rows
  in
  let page =
    {|<!doctype html><html lang="ko" data-masc-foundation="on"><head><meta charset="utf-8">
<title>긴 보고</title></head><body><h1>긴 보고</h1>|}
    ^ String.concat "" (List.init 40 (fun n -> section (n + 1)))
    ^ "</body></html>"
    |> Artifact_foundation.inject
  in
  List.iter
    (fun format ->
       save ("long" ^ Page_export_format.extension format)
         (export_page ~base_path ~name:"long page" page format))
    Page_export_format.[ Markdown; Document Export_format.Pdf; Document Export_format.Hwp ]

(* A page with what only a browser can read: a drawing, a folded part, two
   lines that only CSS separates, a line that only CSS puts in one row,
   a column of two lines beside a short one, a table with merged cells, a chart that is
   written as a table, one in half a column of a tab that is not open, one whose
   author folded its table under a name of its own, a question with a field to
   answer in, a row of
   dots that hides its words, a picture with a name that reaches past it, and
   one that nobody stored and that has no alternative text. A word with the role
   of a picture is still a word. *)
let export_page_in_every_format ~base_path ~picture ~save =
  let page =
    Printf.sprintf
      {|<!doctype html><html lang="ko" data-masc-foundation="on"><head><meta charset="utf-8">
<title>12월 결산</title><style>.kpi span { display: block }</style></head><body style="--accent: light-dark(#0b6b57, #4fd1b0)">
<h1>운영 보고</h1><p class="kpi"><span>매출</span><span>12억</span></p>
<p style="display: flex; gap: 8px"><span>읽는 데 5분</span><span>·</span><span>대상 지점장</span></p>
<p style="display: flex; align-items: end; gap: 8px; width: 240px"><span style="width: 120px">점검이 두 줄로 길게 이어지는 설명</span><span>끝남</span></p>
<div style="display: flex; align-items: end; gap: 8px; font: 16px/24px monospace"><span><div style="width: 8ch">Nested column</div></span><span>Done</span></div>
<div style="position: relative; height: 24px; font: 16px/24px monospace"><span style="position: absolute; top: 0; left: 0">Corner</span><span style="position: absolute; top: 0; left: 4ch">Marker</span></div>
<svg viewBox="0 0 40 20" width="400" height="200" role="img" aria-label="추이">
<rect width="40" height="20" fill="#7a1fa2"/></svg>
<p><img src="/api/v1/attachments/%s?max_px=640" alt="사진" width="200"></p>
<p><img src="/api/v1/media/%s"></p>
<h2>지점별</h2><table><tr><th rowspan="2">지점</th><th colspan="2">건수</th></tr>
<tr><th>11월</th><th>12월</th></tr><tr><td>서울 <span role="img" aria-label="지원">✅</span></td><td>10</td><td>12</td></tr></table>
<h2>채널별</h2><style>.n { text-align: right }</style><table><thead><tr><th>채널</th><th class="n">문의</th><th>메모</th></tr></thead>
<tbody><tr><td>앱</td><td class="n">1,042</td><td>결제 문의가 가장 많았고 업데이트한 날에 몰렸습니다.</td></tr>
<tr><td>전화</td><td class="n">311</td><td>0215771234</td></tr></tbody>
<tfoot><tr><td>합계</td><td class="n">1,353</td><td></td></tr></tfoot></table>
<figure data-masc-chart="Bar" style="--brass-1: light-dark(#8a2be2, #d0a0ff)"><figcaption>월별 건수</figcaption><table>
<tr><th>달</th><th>건수</th></tr><tr><td>10월</td><td>7</td></tr><tr><td>11월</td><td>9</td></tr></table></figure>
<details><summary>근거</summary><p>접힌 설명</p></details>
<div class="masc-tabs"><input type="radio" name="t" id="t1" checked><label for="t1">요약</label>
<section class="masc-tab"><p>고른 탭</p></section><input type="radio" name="t" id="t2"><label for="t2">요일</label>
<section class="masc-tab"><div class="masc-grid"><figure data-masc-chart="column"><figcaption>요일별 건수</figcaption><table>
<tr><th>요일</th><th>건수</th></tr><tr><td>월</td><td>5</td></tr><tr><td>화</td><td>4</td></tr></table></figure><p>월요일이 많습니다.</p></div></section></div>
<div class="masc-quiz"><p>가운데 값은?</p><label>중앙값 <input type="text" pattern="240" required placeholder="숫자를 넣고 Enter"> 만 원</label>
<p data-answer="yes">세 번째라서 맞습니다.</p><p data-answer="no">다시 늘어놓아 봅시다.</p></div>
<p class="masc-run"><b>이김</b> <span>비김</span> <b>이김</b></p>
<div role="img" aria-label="방문 추이" style="position: relative; width: 400px; height: 60px; margin-top: 60px">
<svg viewBox="0 0 40 6" width="400" height="60"><rect width="40" height="6" fill="#7a1fa2"/></svg>
<b style="position: absolute; left: 0; top: -40px; padding: 0 40px; background: #0b6b57; color: #fff">그림 위 이름</b></div>
<figure data-masc-chart="column" style="--brass-1: #0000ff80"><figcaption>시간대별 건수</figcaption><details><summary>표 보기 (단위: 건)</summary><table>
<tr><th>시간</th><th>건수</th></tr><tr><td>16시</td><td>6</td></tr><tr><td>17시</td><td>3</td></tr></table></details></figure>
<script>document.body.textContent = '스크립트'</script></body></html>|}
      picture
      (String.make 64 '0')
    |> Artifact_foundation.inject
  in
  List.iter
    (fun format ->
       let bytes = export_page ~base_path ~name:"page" page format in
       save ("page" ^ Page_export_format.extension format) bytes;
       match format with
       | Page_export_format.Html | Page_export_format.Markdown -> ()
       | Page_export_format.Document Export_format.Pdf ->
         save "page.pdf.png" (first_page ~base_path ~format:Document_format.Pdf bytes)
       | Page_export_format.Document
           (( Export_format.Docx | Export_format.Pptx | Export_format.Xlsx | Export_format.Hwpx
            | Export_format.Hwp ) as format) ->
         save
           ("page." ^ Export_format.to_string format ^ ".md")
           (reopened ~base_path ~format:(Export_format.to_document_format format) bytes))
    Page_export_format.all

(* Pictures that a reader scrolls to: on the second slide, further down a list
   and in a link there, and two that are wider than the box they scroll in, one
   of them the box itself. The wide ones end in their own color, and the column
   beside the first has another. A picture in a cell, and a cell that is a
   picture, have words. One in a cell is hidden from a screen reader, because
   the box around it says its name. *)
let export_page_that_scrolls ~base_path ~save =
  let drawing ?(style = "") color =
    Printf.sprintf
      {|<svg viewBox="0 0 30 5" width="300" height="50" style="%s"><rect width="30" height="5" fill="%s"/></svg>|}
      style color
  in
  let wide color ending =
    Printf.sprintf
      {|<svg viewBox="0 0 64 6" style="display: block; min-width: 640px"><rect width="64" height="6" fill="%s"/><rect x="56" width="8" height="6" fill="%s"/></svg>|}
      color ending
  in
  let slide color = {|<section style="min-width: 100%">|} ^ drawing color ^ "</section>" in
  let page =
    {|<!doctype html><html lang="ko"><head><meta charset="utf-8"><title>넘기는 쪽</title></head><body><h1>넘기는 쪽</h1>
<table><tr><th>달</th><th>건수</th><th>메모</th></tr>
<tr><td>11월</td><td><span role="img" aria-label="막대">|}
    ^ drawing ~style:"width: 30px" "#7a1fa2"
    ^ {|칸 안 아홉</span></td><td>끝 칸</td></tr>
<tr><td>12월</td><td role="img" aria-label="막대">|}
    ^ drawing ~style:"width: 30px" "#7a1fa2"
    ^ {|칸째 열둘</td><td>끝 칸</td></tr>
<tr><td>1월</td><td><span role="img" aria-label="상승"><span aria-hidden="true">|}
    ^ drawing ~style:"width: 30px" "#7a1fa2"
    ^ {|</span></span></td><td>끝 칸</td></tr></table>
<main style="display: flex; overflow-x: auto; scroll-snap-type: x mandatory">|}
    ^ slide "#c62828" ^ slide "#2e7d32"
    ^ {|</main><div style="height: 60px; overflow-y: auto">|}
    ^ drawing ~style:"display: block" "#0b6b57"
    ^ {|<a href="https://example.org/list">|} ^ drawing "#1565c0" ^ {|</a>|}
    ^ {|</div><div style="display: grid; grid-template-columns: 1fr 1fr"><div style="overflow-x: auto">|}
    ^ wide "#455a64" "#d84315"
    ^ {|</div><p style="margin: 0; background: #ffee58">옆 칸</p></div>
<div role="img" aria-label="미는 그림" style="width: 300px; overflow-x: auto">|}
    ^ wide "#5d4037" "#00838f" ^ "</div></body></html>"
  in
  List.iter
    (fun format ->
       save ("scrolled" ^ Page_export_format.extension format)
         (export_page ~base_path ~name:"page that scrolls" page format))
    Page_export_format.[ Markdown; Document Export_format.Docx; Document Export_format.Xlsx ]

(* A Word file whose last block is a table has no paragraph after it. *)
let export_page_that_ends_with_a_table ~base_path ~save =
  let page =
    {|<!doctype html><html lang="ko"><body><h1>점검</h1>
<table><tr><th>지점</th><th>건수</th></tr><tr><td>서울</td><td>3</td></tr></table><p>표 다음 글</p>
<table><tr><th>달</th></tr><tr><td>12월</td></tr></table><ul><li>표 다음 목록</li><li>둘째</li></ul>
<table><tr><th>담당</th><th>날짜</th></tr><tr><td>부산</td><td>끝 칸</td></tr></table></body></html>|}
  in
  let bytes =
    export_page ~base_path ~name:"page that ends with a table" page
      (Page_export_format.Document Export_format.Docx)
  in
  save "ended.docx" bytes;
  save "ended.md" (reopened ~base_path ~format:Document_format.Docx bytes)

(* A budget whose amounts follow its counts, beside two formulas that do not hold.
   One attribute lacks its "data-", and the export reads it all the same. *)
let page_with_formulas =
  {|<!doctype html><html lang="ko"><body><h1>예산</h1>
<p>SORT(정렬)한 모두 <strong data-masc-formula="='워크숍'!B5">1,247,400원</strong></p>
<div data-masc-formula="='워크숍'!C3"><p>24명</p></div>
<p data-masc-formula="='워크숍'!C2">버스 2대, <b data-masc-formula="='워크숍'!C3">24</b>명</p>
<section data-masc-formula="='워크숍'!C3"><p>모두</p><p>24명</p></section>
<table><caption>워크숍</caption><tr><th>항목</th><th>금액</th><th>수량</th><th>단가</th></tr>
<tr><td>버스</td><td data-masc-formula="=C2*D2">900,000</td><td>2</td><td>450,000</td></tr>
<tr><td>점심</td><td data-masc-formula="=C3*D3">288,000</td><td>24</td><td>12,000</td></tr>
<tr><td>예비비</td><td masc-formula="=ROUND(SUM(B2:B3)*5%,0)">59,400</td><td></td><td></td></tr>
<tfoot><tr><td>합계</td><td>1,247,400</td><td></td><td></td></tr></tfoot></table>
<table data-masc-formula="=1"><caption>틀린 수식</caption><tr><th>무엇</th><th>값</th></tr>
<tr><td>다른 값 <b data-masc-formula="=1">1</b></td><td data-masc-formula="=2*3">7</td></tr>
<tr><td>링크</td><td data-masc-formula='=HYPERLINK("https://example.org","1")'>1</td></tr></table>
<p>칸 밖의 <span data-masc-formula="=1">1</span></p></body></html>|}

let export_page_with_formulas ~base_path ~save =
  save "budget.xlsx"
    (export_page ~base_path ~name:"page with formulas" page_with_formulas
       (Page_export_format.Document Export_format.Xlsx))

(* What a Keeper sees of a page it published. *)
let look ~base_path ~save ~name ~screens page =
  let request =
    Masc.Published_artifact.request_of_json
      (`Assoc
         [ "title", `String name; "summary", `String "화면마다 하나"; "format", `String "html"
         ; "content", `String page
         ])
    |> or_fail Fun.id
  in
  let artifact, _ =
    Publications.publish ~base_path ~author:"example" request |> or_fail Publications.error_message
  in
  List.iter
    (fun screen ->
       let started = Unix.gettimeofday () in
       (* One answer holds a few pictures, so ask on until the last screen. *)
       let rec ask first =
         let answer =
           Masc.Keeper_artifact_draft.handle ~base_path ~public_base:None ~keeper:"example"
             ~args:
               (`Assoc
                  [ "action", `String "look"
                  ; "artifact_id", `String artifact.Masc.Published_artifact.id
                  ; "screen", `String screen
                  ; "first_screen", `Int first
                  ])
             ()
         in
         let pictures =
           Option.value answer.content_blocks ~default:[]
           |> List.filter_map (function
             | Llm_provider.Types.Image { media_type = _; source = Llm_provider.Types.Base64 bytes } ->
               Some (Base64.decode_exn bytes)
             | _ -> None)
         in
         match answer.data, pictures with
         | Some data, _ :: _ ->
           if first = 1 then save (Printf.sprintf "%s-%s.json" name screen) (Yojson.Safe.to_string data);
           List.iteri
             (fun i bytes -> save (Printf.sprintf "%s-%s-%d.png" name screen (first + i)) bytes)
             pictures;
           let last = first + List.length pictures - 1 in
           if last < Yojson.Safe.Util.(member "screens" data |> to_int) then ask (last + 1) else last
         | _ -> failwith ("no pictures of the page: " ^ answer.raw_output)
       in
       let screens = ask 1 in
       Printf.printf "%s on a %s: %d pictures in %.1f s\n%!" name screen screens
         (Unix.gettimeofday () -. started))
    screens

(* A bar stays at the top of every screen, each scene fills one, a veil is gone
   only when its entrance is over, and a script would paint the page black. *)
let look_at_pages ~base_path ~picture ~save =
  Printf.sprintf
    {|<!doctype html><html lang="ko" data-masc-foundation="off"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>세 장면</title><style>
body { margin: 0 } section { height: 100vh } header { position: sticky; top: 0; height: 40px; background: #7a1fa2 }
@keyframes leave { to { opacity: 0 } }
.veil { position: fixed; inset: 0; background: #fff; animation: leave 60s both }
</style></head><body><header></header><section style="margin-top: -40px; background: #c62828"></section>
<section style="background: #2e7d32"><img src="/api/v1/attachments/%s" alt="" style="display: block; margin: 0 auto; padding-top: 200px"></section>
<section style="background: #1565c0"></section><div class="veil"></div>
<script>document.body.style.filter = 'brightness(0)'</script></body></html>|}
    picture
  |> look ~base_path ~save ~name:"scenes" ~screens:[ "phone"; "laptop"; "desktop" ];
  (* The slides scroll in a box of their own, and the second one holds another
     box that scrolls. *)
  look ~base_path ~save ~name:"slides" ~screens:[ "laptop" ]
    {|<!doctype html><html lang="ko" data-masc-foundation="off"><head><meta charset="utf-8"><style>
body { margin: 0 } main { height: 100vh; overflow-y: auto } section { height: 100vh; display: grid; place-items: center }
section div { width: 60%; height: 60%; overflow-y: auto; background: #fff } section p { height: 300vh; margin: 0 }
</style></head><body><main><section style="background: #c62828"></section>
<section style="background: #2e7d32"><div><p>긴 목록</p></div></section><section style="background: #1565c0"></section></main></body></html>|};
  (* A reader goes down, turns the slides where they stand, and goes on. The table
     in a slide scrolls sideways too, and is no slide. *)
  look ~base_path ~save ~name:"turned" ~screens:[ "phone"; "laptop" ]
    {|<!doctype html><html lang="ko" data-masc-foundation="off"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><style>
body { margin: 0 } section { height: 100vh; display: grid; place-items: center }
main { display: grid; grid-auto-flow: column; grid-auto-columns: 100%; overflow-x: auto; scroll-snap-type: x mandatory; scroll-behavior: smooth }
main section { scroll-snap-align: center; min-width: 0 } main div { width: 60%; overflow-x: auto; background: #fff } main p { width: 400vw; height: 60vh; margin: 0 }
</style></head><body><section style="background: #c62828"></section>
<main><section style="background: #2e7d32"><div><p>넓은 표</p></div></section><section style="background: #1565c0"></section></main>
<section style="background: #7a1fa2"></section></body></html>|};
  (* Nothing here meets the edge of a screen: low cards that are narrower than
     their box, and slides that begin in the middle of one. *)
  look ~base_path ~save ~name:"uneven" ~screens:[ "phone" ]
    {|<!doctype html><html lang="ko" data-masc-foundation="off"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><style>
body { margin: 0 } main { display: grid; grid-auto-flow: column; overflow-x: auto; scroll-snap-type: x mandatory }
main section { scroll-snap-align: start } .cards { margin-top: 500px; grid-auto-columns: 320px; gap: 12px; height: 200px }
.slides { margin-top: 700px; grid-auto-columns: 100%; height: 100vh }
</style></head><body><main class="cards"><section style="background: #110000"></section><section style="background: #220000"></section>
<section style="background: #330000"></section><section style="background: #440000"></section><section style="background: #550000"></section>
<section style="background: #660000"></section></main><main class="slides"><section style="background: #001100"></section>
<section style="background: #002200"></section><section style="background: #003300"></section></main></body></html>|};
  look ~base_path ~save ~name:"budget" ~screens:[ "laptop" ] page_with_formulas;
  (* The styles of these letters do not say how they look: one lies on a layer, and
     one wears the color of a dark page on a box that stays white. The thin ones have
     just enough contrast, and a folded line has its place where a faint one is drawn.
     Two lines are faint only while a bar covers them. One has the very color of its
     box in the dark, where the page also has one screen more, and two have it after
     their first letters. *)
  look ~base_path ~save ~name:"faint" ~screens:[ "phone"; "laptop" ]
    {|<!doctype html><html lang="ko" data-masc-foundation="off"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><style>
.dark-only { display: none } .same { color: #222222 } :root { --ink: #222222; --paper: #ffffff }
@media (prefers-color-scheme: dark) { .dark-only { display: block } .same { color: #ffffff } :root { --ink: #eeeeee; --paper: #111111 } }
body { margin: 0; background: var(--paper); color: var(--ink); font: 16px sans-serif }
header, footer { z-index: 1; height: 40px; background: var(--paper); opacity: .9 }
header { position: sticky; top: 0; margin-bottom: -40px } footer { position: fixed; bottom: 0; width: 100% }
section { position: relative; box-sizing: border-box; height: 100vh } section:first-of-type { padding-top: 40px } p { margin: 0; padding: 8px }
</style></head><body><header></header><section><p>읽기 쉬운 글</p>
<p style="background: #ffffff; color: #767676; font: 300 11px 'Noto Sans CJK KR'">작고 가는 글</p>
<details><summary>펼치기</summary><p style="background: #ffffff; color: #fefefe">접힌 글</p></details>
<p style="background: #ffffff; color: #949494">흐린 글 <b>굵은 글</b></p>
<p style="background: #ffffff; color: #949494; font-size: 24px">큰 글은 이만큼 흐려도 된다</p>
<p style="background: #ffffff">밝은 상자에 남은 글</p>
<p class="same" style="background: #ffffff">바탕과 색이 같은 글</p>
<p style="background: linear-gradient(90deg, #ffffff 60px, #222222 60px); color: #222222">앞만 보이고 뒤는 묻힌 글</p>
<p style="background: linear-gradient(90deg, #ffffff 60px, #222222 60px); color: #222222; opacity: .8">비치는 글도 뒤가 묻힌다</p>
<div style="height: 70px; overflow-y: auto"><p style="width: 60px; background: linear-gradient(#222222 30px, #ffffff 30px); color: #222222">첫 줄만 묻힌 긴 글이 안에서 따로 움직이는 상자에 있다. 가운데로 옮기면 첫 줄은 상자 밖으로 나간다.</p></div>
<p style="background: #ffffff; color: #ffffff; -webkit-text-stroke: 4px #000000; paint-order: stroke">테두리로 읽는 글</p>
<p style="background: #ffffff; color: transparent; -webkit-text-stroke: 2px #fafafa; font-size: 24px">테두리만 있는 글</p>
<div style="background: #ffffff"><p style="background: linear-gradient(#949494, #949494) text; color: transparent">바탕이 비치는 글</p></div>
<div style="position: relative"><p>덮인 글</p><i style="position: absolute; inset: 0; background: #ffffff"></i></div>
<p style="color: transparent">보이지 않게 둔 글</p>
<div style="position: relative"><i style="position: absolute; inset: 0; background: #222222"></i><p style="position: relative; color: #333333">층 위의 글</p></div>
<p style="position: absolute; bottom: 0">아래 막대에 가린 글</p>
<p aria-hidden="true" style="color: var(--paper); background: var(--paper)">장식</p></section>
<section><p>위 막대에 가린 글</p>
<svg viewBox="0 0 200 50" width="200" height="50"><rect width="200" height="50" fill="#333333"/><text x="10" y="30" font-size="16" fill="#777777">그림 속 글</text></svg>
<svg viewBox="0 0 200 50" width="200" height="50"><linearGradient id="same"><stop stop-color="#333333"/></linearGradient>
<rect width="200" height="50" fill="#333333"/><g fill="url(#same)"><text x="10" y="30" font-size="16">무늬로 칠한 글</text></g></svg>
<svg viewBox="0 0 200 50" width="200" height="50"><rect width="200" height="50" fill="#333333"/>
<text x="10" y="30" font-size="16" fill="none" stroke="#333333" stroke-width="2">테두리만 그린 글</text></svg>
<svg viewBox="0 0 200 50" width="200" height="50"><rect width="200" height="50" fill="#333333"/>
<text x="10" y="30" font-size="16" fill="#ffffff">앞 <tspan fill="url(#same)">무늬 조각</tspan> 뒤</text></svg>
<svg viewBox="0 0 300 50" width="300" height="50"><linearGradient id="clear"><stop stop-color="#333333" stop-opacity="0"/></linearGradient>
<text x="10" y="30" font-size="16" fill="url(#clear)">투명한 무늬</text><text x="150" y="30" font-size="16" fill="url(#missing) none">없는 무늬</text></svg>
<svg viewBox="0 0 200 50" width="200" height="50" fill="none" stroke="#767676"><rect width="200" height="50" fill="#ffffff" stroke="none"/>
<text x="10" y="30" font-size="13" fill="#767676">테두리와 색이 같은 글</text></svg></section>
<section class="dark-only"><p style="background: #777777; color: #888888">어두운 화면에만 있는 글</p></section><footer></footer></body></html>|};
  (* No browser reads the first pattern, and a field of numbers and a textarea have
     none. The last two take many answers, and not every one. *)
  look ~base_path ~save ~name:"wide" ~screens:[ "phone" ]
    {|<!doctype html><html lang="ko" data-masc-foundation="off"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"></head>
<body style="margin: 0"><div style="width: 700px">표가 화면보다 넓다</div><div class="masc-quiz">
<label>명령 <input type="text" pattern="git reset \-\-soft" required></label>
<label>합계 <input type="number" pattern="12" required> 원</label>
<label>중앙값 <input type="text" pattern="\s*2,?40\s*" required> 만 원</label>
<label>수식 <input type="text" pattern="=B2\*\$B\$1" required></label>
<label>까닭 <textarea pattern="12" required></textarea></label>
<label>부호 <input type="text" pattern="[+\-]?5" required></label>
<label>낱말 <input type="text" pattern="\D+" required></label>
<label>아무 수 <input type="text" pattern="[0-9]+" required></label></div></body></html>|}

let run base_path =
  let path = Filename.concat base_path in
  let save name bytes =
    Out_channel.with_open_bin (path name) (fun oc -> output_string oc bytes)
  in
  let store = Attachment_store.create ~base_path in
  let picture_id filename =
    let png =
      Attachment_store.put store ~declared_mime:"image/png" ~filename
        ~origin:Attachment_store.User_upload ~created_by:"example"
        ~retention:Attachment_store.Durable
        ~bytes:(In_channel.with_open_bin (path filename) In_channel.input_all)
      |> or_fail Attachment_store.put_error_to_string
    in
    png.id
  in
  let content =
    Printf.sprintf
      "# 차례 *요약*\n\n![표 앞](/api/v1/attachments/%s)\n\n\
       | 항목 | 값 |\n| --- | --- |\n| **서울** | *하나* |\n\n\
       같은 설명\n\n![**같은 설명**](/api/v1/attachments/%s)\n\n\
       | 이름 | 수량 |\n| --- | --- |\n| 부산 | [둘](https://example.org/table) |\n\n\
       끝 설명\n\n![끝 설명](/api/v1/attachments/%s)\n\n\
       오늘 **매출 *증가*** [공식 **자료**](https://example.org:8443/a;b?x=1&y=2#part)\n\n\
       `**그대로**` [로컬](/relative)\n\n\
       ```txt\n**코드**\n```\n"
      (picture_id "first.png") (picture_id "second.png") (picture_id "third.png")
  in
  let doc = export ~base_path ~content in
  let source_bytes =
    match
      Attachment_store.get_bytes_by_sha256 store ~sha256:doc.sha256
      |> or_fail Attachment_store.get_error_to_string
    with
    | Some bytes -> bytes
    | None -> failwith "missing exported attachment"
  in
  save "result.hwpx" source_bytes;
  save "page.png" (first_page ~base_path ~format:Document_format.Hwpx source_bytes);
  save "reopened.md" (reopened ~base_path ~format:Document_format.Hwpx source_bytes);
  export_page_in_every_format ~base_path ~picture:(picture_id "first.png") ~save;
  export_page_that_ends_with_a_table ~base_path ~save;
  export_page_with_formulas ~base_path ~save;
  export_page_that_scrolls ~base_path ~save;
  look_at_pages ~base_path ~picture:(picture_id "first.png") ~save;
  export_long_page ~base_path ~save

(* The converter runs as another user than the one who builds its image, whose
   umask may keep every new file to themselves. *)
let set_up_under_a_private_umask runtime =
  let before = Unix.umask 0o077 in
  Fun.protect
    ~finally:(fun () ->
      let _private_umask = Unix.umask before in
      ())
    (fun () -> Image.setup ~runtime ())
;;

let () =
  match Sys.argv, Sys.getenv_opt "RUNNER_ENVIRONMENT" with
  | [| _; base_path |], Some "github-hosted" ->
    let runtime = Image.configured_runtime () |> or_fail Fun.id in
    set_up_under_a_private_umask runtime
    |> or_fail Image.setup_error_to_string |> Image.setup_outcome_to_string
    |> Printf.printf "Document renderer %s\n%!";
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Process_eio.init ~cwd_default:env#cwd ~proc_mgr:env#process_mgr ~clock:env#clock;
    run base_path
  | _ -> failwith "This suite builds the renderer on a disposable GitHub-hosted runner."
