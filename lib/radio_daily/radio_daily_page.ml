type output = Local of string list | Archive | Preview

type card = {
  channel : string;
  tag : string;
  heading : string;
  caption : string;
  content : string;
  opened : bool;
  audio : string option;
}

type tab = {
  name : string;
  title : string;
  help : string;
  cards : card list;
}

type t = {
  day : string;
  station : string;
  timezone : string;
  motto : string;
  timestamp : string;
  stats : (string * int) list;
  tabs : tab list;
}

module Channels = Set.Make (String)

let escape = String_util.escape_xml

let channels tabs =
  let from_card names card =
    List.fold_left (fun names slug -> Channels.add slug names)
      names (Addon_records.Json.words card.channel) in
  List.fold_left (fun names tab -> List.fold_left from_card names tab.cards) Channels.empty tabs

let actions html output day =
  match output with
  | Archive -> ()
  | Preview ->
    Buffer.add_string html
      {|<div class="actions"><a href="index.html">오늘의 방송 준비실</a><a href="tomorrow.html">내일 편성 새로고침</a></div>|}
  | Local days ->
    let day = escape day in
    Printf.bprintf html
      {|<div class="actions"><a href="tomorrow.html">내일의 방송 준비실 →</a><a href="%s.zip" download>이 날짜의 HTML과 CSV 받기 ↓</a><a href="index.html">최신판</a><a href="%s.html">이 날짜 고정 링크</a></div>|}
      day day;
    match days with
    | [] -> ()
    | _ :: _ ->
      Buffer.add_string html {|<details><summary>지난 준비실</summary><div class="card">|};
      List.iter (fun date ->
        let date = escape date in
        Printf.bprintf html {|<a href="%s.html">%s</a>|} date date) days;
      Buffer.add_string html "</div></details>"

let render_card html output name card =
  let heading = escape card.heading in
  Printf.bprintf html {|<details data-card="%s" data-ch="%s" %s>|}
    name (escape card.channel) (if card.opened then "open" else "");
  Printf.bprintf html {|<summary><span class="tag">%s<time>%s</time></span>|}
    (escape (String.uppercase_ascii card.channel)) (escape card.tag);
  Printf.bprintf html {|<span class="info"><b>%s</b><small>%s</small></span></summary><div class="card">|}
    heading (escape card.caption);
  (match output, card.audio with
   | Local _, Some digest ->
     Printf.bprintf html
       {|<audio controls preload="none" aria-label="%s" src="../station-breaks/%s.mp3"></audio>|}
       heading (escape digest)
   | Local _, None | (Archive | Preview), (Some _ | None) -> ());
  (* The book has already escaped the text inside this fragment. *)
  Buffer.add_string html card.content;
  Buffer.add_string html "</div></details>"

let render output edition =
  let body_class, heading, hint = match output with
    | Local _ | Archive -> "desk", "오늘의 방송 준비실", "시간대별 준비와 실제 방송 기록을 함께 살펴보세요."
    | Preview -> "preview", "내일의 방송 준비실", "방송 직전에 날짜와 출처를 다시 확인하세요." in
  let style = Radio_daily_style.text and script = Radio_daily_script.text in
  let html = Buffer.create (String.length style + String.length script) in
  let add = Buffer.add_string html in
  let day = escape edition.day and station = escape edition.station in
  add {|<!doctype html>
<html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; media-src 'self' file:">
|};
  Printf.bprintf html {|<title>%s · %s %s</title><style>%s</style></head>
<body class="%s"><header><div class="inner"><div class="flex"><div class="brand">◉ %s  /  제작진 전용</div>
<div class="mono">%s · %s</div></div><div class="dial"></div>
<h1>%s</h1><p>%s</p>
<p>기록 기준 %s · %s</p></div></header>
<main><section class="stats">|}
    day station heading style body_class station day (escape edition.timezone)
    heading (escape edition.motto) (escape edition.timestamp) hint;
  List.iter (fun (label, count) ->
    Printf.bprintf html "<div><strong>%d</strong>%s</div>" count (escape label)) edition.stats;
  add "</section>";
  actions html output edition.day;
  add {|
<nav aria-label="자료 선택">|};
  List.iter (fun tab ->
    Printf.bprintf html {|<button type="button" data-view="%s">%s</button>|}
      (escape tab.name) (escape tab.title)) edition.tabs;
  add {|<span class="meta" id="count" role="status"></span></nav>
<div class="filters"><select id="where" aria-label="채널"><option value="">모든 채널</option>|};
  Channels.iter (fun slug ->
    Printf.bprintf html {|<option value="%s">%s</option>|}
      (escape slug) (escape (String.uppercase_ascii slug))) (channels edition.tabs);
  add {|</select>
<button id="expand" type="button">모두 열기·접기</button>
<input id="query" type="search" autocomplete="off" aria-label="검색" placeholder="방송, 출연자, 곡, 매체 검색">
<button id="clear" type="button">필터 초기화</button></div>
|};
  List.iter (fun tab ->
    let name = escape tab.name in
    Printf.bprintf html {|<div class="box" data-pane="%s">%s</div>|} name (escape tab.help);
    List.iter (render_card html output name) tab.cards) edition.tabs;
  add {|<p id="empty" hidden>여기에 표시할 자료가 아직 없습니다.</p>
<footer>제작 메모와 편집 의견은 내부 자료입니다. 외부에 공유할 때는 공개 가능한 대목만 골라 주세요.</footer>
</main><script>|};
  add script;
  add "</script></body></html>";
  Buffer.contents html
