open Radio_clock_laws
open Radio_clock_report
module L = Radio_clock_log

let action = Radio_clock_wire.action_name

let material = function
  | M_booking -> "booking"
  | M_id -> "id"
  | M_interlude -> "interlude"
  | M_news -> "news"
  | M_other -> "other"

let reason_name = function
  | Notice_fills -> "notice-fills"
  | Interlude_at_notice -> "interlude-at-notice"
  | Free_timed_minute -> "free-timed-minute"
  | Reserve_deferred -> "reserve-deferred"
  | Music_cut_for_line -> "music-cut-for-line"
  | Fill_while_panel_waits -> "fill-while-panel-waits"
  | Song_after_decline -> "song-after-decline"
  | Notices_after_answer -> "notices-after-answer"
  | Timed_waits_for_turn -> "timed-waits-for-turn"
  | Station_audio_for_listener -> "station-audio-for-listener"
  | Timed_waits_for_news -> "timed-waits-for-news"
  | Turn_kept_for_request -> "turn-kept-for-request"
  | Opening_blocked -> "opening-blocked"
  | Report_waits -> "report-waits"
  | Notice_for_part -> "notice-for-part"
  | Book_first -> "book-first"
  | Head_before_timed -> "head-before-timed"
  | Edited_news_unused -> "edited-news-unused"

let code = function
  | Matched -> "matched"
  | Explained -> "explained"
  | Unexplained -> "unexplained"
  | Drift -> "drift"
  | Refused -> "refused"
  | Unanswered why -> L.unavailable_name why
  | Unexplained_unanswered -> "unexplained_unanswered"
  | Fault -> "state_error"
  | Between -> "between_ticks"
  | Unreadable -> "unreadable"

let categories =
  [ Matched; Explained; Unexplained; Unexplained_unanswered; Drift; Refused; Fault; Between; Unreadable ]

let counts_json counts =
  let named = List.map (fun key -> code key, `Int (count counts key)) categories in
  let unavailable = List.map (fun (why, n) -> L.unavailable_name why, `Int n) (missing counts) in
  `Assoc (("events", `Int (total counts)) :: ("reproduced", `Int (reproduced counts))
          :: ("unanswered", `Assoc unavailable) :: named)

let channel_json (c : channel) =
  let span =
    match c.span with
    | None -> `Null
    | Some s -> `Assoc [ "first", `Float s.first; "last", `Float s.last; "hours", `Float (hours s) ]
  in
  `Assoc [ "channel", `String c.name; "counts", counts_json c.counts; "span", span ]

let rule_json (reason, occurrence) =
  let n, first = match occurrence with
    | None -> 0, `Null
    | Some o -> o.hits, `Int o.first_line
  in
  `Assoc [ "rule", `String (reason_name reason); "hits", `Int n; "first_line", first ]

let issue_json (line, issue) =
  let fields key details = `Assoc (("line", `Int line) :: ("status", `String (code key)) :: details) in
  let at channel time = [ "channel", `String channel; "at", `Float time ] in
  match issue with
  | Invalid why -> fields Unreadable [ "reason", `String why ]
  | State_error (name, time, why) -> fields Fault (("reason", `String why) :: at name time)
  | Unavailable (name, time, why) -> fields (Unanswered why) (at name time)
  | Refusal (name, time, why) -> fields Refused (("reason", `String why) :: at name time)
  | Disagreement (name, time, d) ->
      let details =
        match d.material with
        | None -> at name time
        | Some m ->
            ("expected_material", `String (material m.expected_material))
            :: ("observed_material", `String (material m.observed_material))
            :: at name time
      in
      fields d.status
        (("observed", `String (action d.observed))
         :: ("recorded", Option.fold ~none:`Null ~some:(fun a -> `String (action a)) d.recorded)
         :: ("current", `String (action d.current)) :: details)

let failure_json = function
  | No_answers -> `Assoc [ "code", `String "no_answers" ]
  | Missing_channel name -> `Assoc [ "code", `String "no_answers"; "channel", `String name ]
  | Short_span (name, span) ->
      `Assoc [ "code", `String "short_span"; "channel", `String name; "hours", `Float (hours span) ]
  | Rejected (key, n) -> `Assoc [ "code", `String (code key); "count", `Int n ]

let json report =
  Yojson.Safe.to_string
    (`Assoc
      [ "met", `Bool (report.failures = []);
        "required_hours", `Int required_hours;
        "counts", counts_json report.counts;
        "channels", `List (List.map channel_json report.channels);
        "rules", `List (List.map rule_json report.reasons);
        "issues", `List (List.map issue_json report.issues);
        "failures", `List (List.map failure_json report.failures) ])

let timestamp at =
  match Ptime.of_float_s at with
  | Some time -> Ptime.to_rfc3339 ~frac_s:3 ~tz_offset_s:0 time
  | None -> string_of_float at

let duration s =
  let seconds = int_of_float (s.last -. s.first) in
  Printf.sprintf "%dh %02dm %02ds" (seconds / 3600) (seconds / 60 mod 60) (seconds mod 60)

let text report =
  let out = Buffer.create 1024 in
  let line fmt = Printf.kbprintf (fun b -> Buffer.add_char b '\n') out fmt in
  let n = count report.counts in
  line "Radio clock  /  stage 1  /  %s" (if report.failures = [] then "met" else "not met");
  line "%d events  ·  %d reproduced  ·  %d matched  ·  %d explained  ·  %d unexplained  ·  %d drift"
    (total report.counts) (reproduced report.counts) (n Matched) (n Explained) (n Unexplained) (n Drift);
  line "%d unexplained without an answer  ·  %d refused  ·  %d state errors  ·  %d unreadable  ·  %d between ticks"
    (n Unexplained_unanswered) (n Refused) (n Fault) (n Unreadable) (n Between);
  List.iter (function
    | No_answers -> line "  • No reproducible model answers."
    | Missing_channel name -> line "  • %s has no reproducible answer." name
    | Short_span (name, s) -> line "  • %s spans %s of %d hours." name (duration s) required_hours
    | Rejected (key, count) -> line "  • %s  %d" (code key) count) report.failures;
  line "\nObserved channels  /  First to last reproduced answer. Changes cannot prove uptime.";
  List.iter (fun (c : channel) ->
    line "  %s  ·  %d answers  ·  %d unexplained  ·  %d unexplained without an answer  ·  %d drift"
      c.name (reproduced c.counts) (count c.counts Unexplained) (count c.counts Unexplained_unanswered)
      (count c.counts Drift);
    Option.iter (fun s -> line "    %s  →  %s  (%s)" (timestamp s.first) (timestamp s.last) (duration s)) c.span;
    List.iter (fun (reason, count) ->
      line "    unanswered  %-16s  %d" (L.unavailable_name reason) count) (missing c.counts))
    report.channels;
  line "\nRFC #60381 §6.1  /  A single difference may have multiple explanations.";
  List.iteri (fun index (reason, occurrence) ->
    match occurrence with
    | None -> ()
    | Some o -> line "  %2d  %-28s  %6d  first line %d" (index + 1) (reason_name reason) o.hits o.first_line)
    report.reasons;
  if report.issues <> [] then line "\nFindings  /  Physical line numbers in the input log";
  List.iter (fun (number, issue) ->
    match issue with
    | Invalid why -> line "  %d  unreadable  %S" number why
    | State_error (name, time, why) -> line "  %d  %s  %s  state error  %S" number (timestamp time) name why
    | Unavailable (name, time, why) ->
        line "  %d  %s  %s  %s" number (timestamp time) name (L.unavailable_name why)
    | Refusal (name, time, why) -> line "  %d  %s  %s  refusal  %S" number (timestamp time) name why
    | Disagreement (name, time, d) ->
        let detail =
          match d.material with
          | None -> ""
          | Some m -> Printf.sprintf "  expected_material=%s  observed_material=%s"
                        (material m.expected_material) (material m.observed_material)
        in
        line "  %d  %s  %s  %s  observed=%s  recorded=%s  current=%s%s" number (timestamp time) name
          (code d.status) (action d.observed) (Option.fold ~none:"none" ~some:action d.recorded)
          (action d.current) detail)
    report.issues;
  Buffer.contents out
