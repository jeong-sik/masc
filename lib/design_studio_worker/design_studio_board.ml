module Address = Design_studio_address
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Foundation = Design_studio_foundation
module Judge = Design_studio_judge
module Kit = Design_studio_kit
module Pins = Design_studio_pins
module Protocol = Design_studio_protocol
module Question = Design_studio_question
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Report = Design_studio_report
module Rounds = Design_studio_rounds
module Since = Design_studio_since
module Store = Design_studio_store

open Result.Syntax

(* -- Pages. -- *)

let at_once = 20

let page items ~from = List.take at_once (List.drop from items), List.length items > from + at_once
let next ~from more = if more then [ "next_offset", `Int (from + at_once) ] else []

let texts list : Yojson.Safe.t = `List (List.map (fun text -> `String text) list)
let or_null to_json = Option.fold ~none:`Null ~some:to_json

(* -- Why a draft has no picture, for a person who has read that it has none. -- *)

(* What the engine or the disk said of it is English, and stands in the log. *)

let of_a_flaw = function
  | Foundation.Cannot_be_read _ -> "토대에 읽을 수 없는 줄이 있습니다."
  | Decided_twice name -> Printf.sprintf "토대에 %s 줄이 두 번 있습니다." name
  | Lacks { who; what } -> Printf.sprintf "토대의 %s 줄에 필요한 %s 줄이 없습니다." who what
  | Runs_in_a_circle names -> "토대의 줄들이 서로를 필요로 합니다: " ^ String.concat ", " names
  | One_in_css { first; later } -> Printf.sprintf "토대의 두 이름이 페이지에서는 같은 이름입니다: %s, %s" first later

let of_a_refusal = function
  | Protocol.Too_heavy -> "페이지가 너무 무겁습니다."
  | No_browser -> "이 컴퓨터에 켤 수 있는 Chrome이나 Chromium이 없습니다. 설치하면 Keeper가 다시 볼 때 그립니다."
  | Browser_ended -> "브라우저가 제때 켜지지 않았거나 그리는 동안 꺼졌습니다."
  | Unsettled -> "토대의 값을 정하지 못했습니다."
  | Fault -> "그리는 프로그램에 결함이 있습니다."
  | Bad_question | Unreadable | Not_applied | No_place | Bytes_differ -> "그리는 프로그램이 거절했습니다."

let of_the_engine = function
  | Engine.Refused no -> of_a_refusal no.why
  | Not_here _ -> "그리는 프로그램을 켜지 못했습니다."
  | Starting -> "그리는 프로그램이 아직 켜지는 중입니다."
  | Not_yet -> "그리는 프로그램이 아직 답하지 않았습니다."
  | Took_too_long _ -> "너무 오래 걸려서 멈췄습니다."
  | Broke_off _ -> "그리는 프로그램이 두 번 꺼졌습니다."
  | Maker_changed -> "시안을 비교하는 동안 엔진이나 브라우저가 바뀌었습니다. 보고서를 다시 여세요."
  | Another_build _ -> "masc가 새 판으로 바뀌었습니다. 서버를 다시 켜야 합니다."

let why_not = function
  | Drawings.Records _ -> "저장된 글을 읽지 못했습니다."
  | Flawed { flaw; mending = _ } -> of_a_flaw flaw
  | Unanswered trouble -> of_the_engine trouble
  | Goes_on -> "아직 그리고 있습니다."

let never_drawn = "Keeper가 이 시안을 다시 보면 그립니다."

(* -- A draft. -- *)

let promise ({ bound; verdict; meant = _ } : Judge.judged) : Yojson.Safe.t =
  let verdict, readings = match verdict with
    | Judge.Kept -> "kept", bound.readings
    | Broken readings -> "broken", readings
    | Not_measured -> "not_measured", bound.readings
    | Not_comparable -> "not_comparable", bound.readings in
  let say = match readings with
    | [] -> ""
    | worst :: _ -> worst.say in
  `Assoc [ "text", `String bound.promise; "verdict", `String verdict; "say", `String say ]

(* Those that every design keeps are counted among the faults. *)
let own_promises drawn =
  List.filter (fun (judged : Judge.judged) -> Option.is_none judged.bound.house) (Judge.promises drawn)

(* In one frame. Nobody counts further, and the answer has to fit. *)
let most_places = 200

(* In whole px that hold all of it, from the top of the page down. Several
   readings can be of one element. *)
let places spots ~on =
  let from start = Float.to_int (Float.floor start) in
  let size start length = Int.max 1 (Float.to_int (Float.ceil (start +. length)) - from start) in
  List.filter_map (fun ({ frame; x; y; width; height } : Protocol.spot) ->
      if String.equal frame on then Some (from y, from x, size x width, size y height) else None) spots
  |> List.sort_uniq compare
  |> List.take most_places
  |> List.map (fun (y, x, width, height) : Yojson.Safe.t ->
      `Assoc [ "x", `Int x; "y", `Int y; "width", `Int width; "height", `Int height ])

(* What every design promises and this one breaks, with its places in the
   pictures that are there. The page as a whole has none. *)
let flaws (drawn : Protocol.drawn) =
  let flaw check readings : Yojson.Safe.t =
    let spots = List.concat_map (fun (reading : Protocol.reading) -> reading.spots) readings in
    let at ({ frame; _ } : Protocol.shown) = match places spots ~on:frame with
      | [] -> None
      | _ :: _ as here -> Some (frame, `List here) in
    `Assoc [ "check", `String check; "at", `Assoc (List.filter_map at drawn.shown) ] in
  List.filter_map (fun ({ bound; verdict; _ } : Judge.judged) -> match bound.house, verdict with
      | Some check, Judge.Broken readings -> Some (flaw check readings)
      | None, Broken _ | (Some _ | None), (Kept | Not_measured | Not_comparable) -> None) (Judge.promises drawn)

let draft (kit : Kit.t) (design : Designs.t) (draft : Drafts.t) : Yojson.Safe.t =
  let state, why, drawn = match Drawings.state kit.drawings { draft; brief = design.brief } with
    | Drawings.Drawn drawn -> "drawn", None, Some drawn
    | Being_drawn -> "drawing", None, None
    | Not_drawn trouble -> "not_drawn", Some (why_not trouble), None
    | Never_drawn -> "never_drawn", Some never_drawn, None in
  let all_of read = Option.fold drawn ~none:[] ~some:read in
  let shots (drawn : Protocol.drawn) = List.map (fun shown -> Rounds.shot_json (Rounds.shot shown)) drawn.shown in
  `Assoc ([
      "n", `Int draft.n; "from", or_null (fun n -> `Int n) draft.parent; "took", Drafts.took_json draft.took;
      "wears", or_null (fun address -> `String address) draft.wears; "note", `String draft.note;
      "who", `String draft.who; "at", `Float draft.at; "state", `String state; "shots", `List (all_of shots);
      "faults", `Int (Option.fold drawn ~none:0 ~some:Judge.faults); "flaws", `List (all_of flaws);
      "report", texts (all_of (Report.of_drawing Report.Short));
      "promises", `List (List.map promise (all_of own_promises)) ]
      @ Option.to_list (Option.map (fun why -> "why", `String why) why))

(* -- What an edit did. -- *)

(* What another engine drew is there to see, and is drawn again to be compared. *)
let not_both (draft : Drafts.t) ((asked : Drawings.asked), trouble) = match trouble with
  | Drawings.Goes_on -> "견줄 그림을 준비하고 있습니다. 잠시 뒤에 다시 열어 주세요."
  | Records _ | Flawed _ | Unanswered _ ->
    Printf.sprintf "%s 시안을 그리지 못했습니다. %s" (if asked.draft.n = draft.n then "이" else "앞") (why_not trouble)

let nobody_can_tell = function
  | Since.Unread -> "저장된 기록을 읽지 못했습니다."
  | Gone -> "앞 시안의 기록이 없습니다."
  | Other_frames -> "두 시안을 같은 폭으로 그린 그림이 없습니다."
  | Unanswered trouble -> of_the_engine trouble

(* Where these are seen in both drawings, frame by frame. *)
let seen_in (after : Protocol.drawn) (changes : Protocol.changed list) : Yojson.Safe.t =
  let was = List.concat_map (fun (changed : Protocol.changed) -> changed.was) changes in
  let is = List.concat_map (fun (changed : Protocol.changed) -> changed.is) changes in
  let at ({ frame; _ } : Protocol.shown) = match places was ~on:frame, places is ~on:frame with
    | [], [] -> None
    | was, is -> Some (frame, `Assoc [ "was", `List was; "is", `List is ]) in
  `Assoc (List.filter_map at after.shown)

let since (kit : Kit.t) (design : Designs.t) (draft : Drafts.t) =
  let* parent = Option.to_result draft.parent ~none:"이 시안은 앞 시안이 없습니다." in
  let* before, change = Result.map_error nobody_can_tell (Since.edit kit draft ~parent) in
  let to_ask draft = { Drawings.draft; brief = design.brief } in
  let* before, after = Result.map_error (not_both draft)
      (Drawings.both kit.drawings ~before:(to_ask before) ~after:(to_ask draft) ~until:(Kit.soon kit)) in
  let+ ({ asked; followed; unasked; _ } : Judge.since) =
    Result.map_error nobody_can_tell (Since.told kit change ~before ~after) in
  `Assoc [ "changed", seen_in after.drawn (asked @ followed); "unasked", seen_in after.drawn unasked ]

(* -- What people were asked. -- *)

let answer ({ said; because; words; who; at } : Rounds.answer) : Yojson.Safe.t =
  let draft = match said with
    | This n -> [ "draft", `Int n ]
    | Alike | None_of_them | In_words -> [] in
  `Assoc ([ "answer", `String (Rounds.said_text said); "because", texts (List.map Foundation.facet_text because);
            "words", `String words; "who", `String (Question.called who); "at", `Float at ] @ draft)

let round ({ design; round; ask; question; lot; differ; shown; who; at; state } : Rounds.t) : Yojson.Safe.t =
  let answer, withdrawn = match state with
    | Rounds.Open -> `Null, `Null
    | Taken_back why | Ended (Withdrawn why) -> `Null, `String why
    | Ended (Reached_nobody _) -> `Null, `String "묻지 못했습니다."
    | Ended (Answered given) -> answer given, `Null in
  `Assoc [ "design", `String design; "round", `Int round; "ask", `String ask; "question", `String question;
           "order", `List (List.map (fun n -> `Int n) lot); "differ", texts (List.map Foundation.facet_text differ);
           "shown", Rounds.shown_json shown; "who", `String who; "at", `Float at; "answer", answer;
           "withdrawn", withdrawn ]

(* -- What went out. -- *)

let version (release : Releases.t) = Address.version release.version

let release ({ draft; kind; chosen; tar; bytes; who; at; _ } as release : Releases.t) : Yojson.Safe.t =
  let choice ({ round; who; at } : Rounds.choice) =
    `Assoc [ "who", `String (Question.called who); "round", `Int round; "at", `Float at ] in
  `Assoc [ "version", `String (version release); "draft", `Int draft; "kind", `String (Releases.kind_text kind);
           "at", `Float at; "who", `String who; "chosen", or_null choice chosen; "tar", `String tar; "bytes", `Int bytes ]

(* -- All designs. -- *)

type card = { design : Designs.t; last : Drafts.t; drafts : int; release : Releases.t option }  (* The newest. *)

(* The whole brief stands at the design. *)
let card kit { design; last; drafts; release } : Yojson.Safe.t =
  `Assoc [ "design", `String design.name; "brief", `String (Reply.clipped design.brief); "owner", `String design.owner;
           "drafts", `Int drafts; "last", draft kit design last;
           "release", or_null (fun release -> `String (version release)) release; "at", `Float last.at ]

let is_open (round : Rounds.t) = match round.state with
  | Rounds.Open -> true
  | Taken_back _ | Ended _ -> false

let cards db =
  let* newest = Drafts.newest_of_each db in
  let* went_out = Releases.newest_of_each db in
  Masc_result_list.map (fun ((last : Drafts.t), drafts) ->
      let* found = Designs.find db last.design in
      let+ design = Option.to_result found ~none:(last.design ^ " has drafts and is not written down") in
      let release = List.find_opt (fun (release : Releases.t) -> String.equal release.design last.design) went_out in
      { design; last; drafts; release }) newest

let front (kit : Kit.t) ~from =
  let+ asked, all = Store.read kit.store (fun db ->
      let* asked = Rounds.waiting db in
      let+ all = cards db in
      List.filter is_open (List.map fst asked), all) in
  let waiting, more_waiting = page asked ~from and designs, more_designs = page all ~from in
  let waits { design; _ } = List.exists (fun (round : Rounds.t) -> String.equal round.design design.name) waiting in
  let with_its_name one = one.design.name, card kit one in
  `Assoc ([ "waiting", `List (List.map round waiting);
            "cards", `Assoc (List.map with_its_name (List.filter waits all));
            "designs", `List (List.map (card kit) designs) ] @ next ~from (more_waiting || more_designs))

(* -- One design. -- *)

let pin ({ id; place = { draft; frame; x; y }; say; at; there; design = _ } : Pins.t) : Yojson.Safe.t =
  let on = match there with
    | Some { mark = Some mark; words } -> [ "mark", `String mark; "on", `String words ]
    | Some { mark = None; words = _ } | None -> [] in
  `Assoc ([ "id", `Int id; "draft", `Int draft; "frame", `String frame; "x", `Int x; "y", `Int y; "say", `String say;
            "at", `Float at ] @ on)

let design (kit : Kit.t) (design : Designs.t) ~from =
  let+ drafts, rounds, pins, releases, readers = Store.read kit.store (fun db ->
      let* drafts = Drafts.of_design db design.name in
      let* rounds = Rounds.of_design db design.name in
      let* pins = Pins.of_design db design.name in
      let* releases = Releases.of_design db design.name in
      let+ readers = Designs.readers db design.name in
      drafts, rounds, pins, releases, readers) in
  let drafts, more_drafts = page drafts ~from and rounds, more_rounds = page rounds ~from in
  let pins, more_pins = page pins ~from and releases, more_releases = page releases ~from in
  `Assoc ([ "design", `String design.name; "brief", `String design.brief; "lang", `String design.lang;
            "frames", texts design.frames; "owner", `String design.owner; "readers", texts readers;
            "drafts", `List (List.map (draft kit design) drafts); "rounds", `List (List.map round rounds);
            "pins", `List (List.map pin pins); "releases", `List (List.map release releases) ]
          @ next ~from (more_drafts || more_rounds || more_pins || more_releases))
