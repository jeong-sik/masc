module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Decides = Design_studio_decides
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Foundation = Design_studio_foundation
module In_common = Design_studio_in_common
module Judge = Design_studio_judge
module Kit = Design_studio_kit
module Links = Design_studio_links
module Pins = Design_studio_pins
module Projects = Design_studio_projects
module Protocol = Design_studio_protocol
module Question = Design_studio_question
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Report = Design_studio_report
module Rounds = Design_studio_rounds
module Store = Design_studio_store
module Words = Design_studio_words

open Result.Syntax

(* -- Pages. -- *)

let at_once = 20

let page items ~from = List.take at_once (List.drop from items), List.length items > from + at_once
let next ~from more = if more then [ "next_offset", `Int (from + at_once) ] else []

let texts list : Yojson.Safe.t = `List (List.map (fun text -> `String text) list)
let or_null to_json = Option.fold ~none:`Null ~some:to_json
let text_or_null text : Yojson.Safe.t = or_null (fun text -> `String text) text

(* A key that is there only with a text. *)
let may key = Option.fold ~none:[] ~some:(fun text -> [ key, `String text ])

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
let own_promises drawn = List.filter (fun (judged : Judge.judged) -> not judged.bound.house) (Judge.promises drawn)

let shots (drawn : Protocol.drawn) : Yojson.Safe.t list =
  List.map (fun (shown : Protocol.shown) ->
      `Assoc [ "frame", `String shown.frame; "width", `Int shown.width; "height", `Int shown.height;
               "picture", `String shown.picture; "glance", `String shown.glance;
               "render", `String (Design_studio_places.render shown) ]) drawn.shown

(* The drawing, and what is told of its pictures. One without a drawing gets its
   turn to be drawn. *)
let pictured (kit : Kit.t) asked =
  let state, why, drawn = match Drawings.state kit.drawings asked with
    | Drawings.Drawn drawn -> "drawn", None, Some drawn
    | Being_drawn -> "drawing", None, None
    | Not_drawn trouble -> "not_drawn", Some (why_not trouble), None
    | Never_drawn -> Drawings.give_a_turn kit.drawings asked; "drawing", None, None in
  drawn, [ "state", `String state; "shots", `List (Option.fold drawn ~none:[] ~some:shots) ]
         @ Option.to_list (Option.map (fun why -> "why", `String why) why)

let draft ?implementation (kit : Kit.t) (design : Designs.t) (draft : Drafts.t) : Yojson.Safe.t =
  let drawn, pictures = pictured kit { Drawings.draft; brief = design.brief } in
  let all_of read = Option.fold drawn ~none:[] ~some:read in
  `Assoc ([
      "n", `Int draft.n; "from", or_null (fun n -> `Int n) draft.parent; "took", Drafts.took_json draft.took;
      "wears", or_null (fun address -> `String address) draft.wears; "note", `String draft.note;
      "who", `String draft.who; "at", `Float draft.at; "faults", `Int (Option.fold drawn ~none:0 ~some:Judge.faults);
      "report", texts (all_of (Report.of_drawing Report.Short));
      "promises", `List (List.map promise (all_of own_promises)) ]
      @ pictures
      @ Option.to_list (Option.map (fun (drawn : Protocol.drawn) -> "page", `String drawn.page) drawn)
      @ Option.to_list (Option.map (fun link -> "implementation", `String (Links.text link)) implementation))

(* -- What people were asked. -- *)

let answer ({ said; because; words; who; at } : Rounds.answer) : Yojson.Safe.t =
  let draft = match said with
    | This n -> [ "draft", `Int n ]
    | Alike | None_of_them | In_words -> [] in
  `Assoc ([ "answer", `String (Rounds.said_text said); "because", texts (List.map Foundation.facet_text because);
            "words", `String words; "who", or_null (fun who -> `String who) who; "at", `Float at ] @ draft)

let round ({ design; round; ask; question; decides; because; lot; differ; shown; who; at; state } : Rounds.t)
  : Yojson.Safe.t =
  let answer, withdrawn = match state with
    | Rounds.Open -> `Null, `Null
    | Taken_back why | Ended (Withdrawn why) -> `Null, `String why
    | Ended (Reached_nobody _) -> `Null, `String "묻지 못했습니다."
    | Ended (Answered given) -> answer given, `Null in
  let above decides =
    `Assoc [ "what", `String (Decides.text decides); "say", `String (Question.above decides ~lot) ] in
  `Assoc [ "design", `String design; "round", `Int round; "ask", `String ask; "question", `String question;
           "decides", or_null above decides; "because", or_null (fun because -> `String because) because;
           "order", `List (List.map (fun n -> `Int n) lot);
           "differ", texts (List.map Foundation.facet_text differ); "shown", Rounds.shown_json shown;
           "who", `String who; "at", `Float at; "answer", answer; "withdrawn", withdrawn ]

(* -- What went out. -- *)

let version (release : Releases.t) = Address.version release.version

let release ({ draft; kind; chosen; tar; bytes; who; at; _ } as release : Releases.t) : Yojson.Safe.t =
  let choice ({ round; who; at } : Rounds.choice) =
    `Assoc [ "who", or_null (fun who -> `String who) who; "round", `Int round; "at", `Float at ] in
  `Assoc [ "version", `String (version release); "draft", `Int draft; "kind", `String (Releases.kind_text kind);
           "at", `Float at; "who", `String who; "chosen", or_null choice chosen; "tar", `String tar; "bytes", `Int bytes ]

(* What a person looks at now is drawn before what they looked at last. *)
let turns_begin_anew (kit : Kit.t) ~from = if from = 0 then Drawings.take_turns_back kit.drawings

(* -- All designs. -- *)

type card = {
  design : Designs.t;
  project : string option;
  wears : string option;  (* The design that its foundation came from. *)
  last : Drafts.t;
  drafts : int;
  release : Releases.t option;  (* The newest. *)
}

(* The whole brief stands at the design. *)
let card kit { design; project; wears; last; drafts; release } : Yojson.Safe.t =
  `Assoc ([ "design", `String design.name; "brief", `String (Reply.clipped design.brief);
            "owner", `String design.owner; "drafts", `Int drafts; "last", draft kit design last;
            "release", or_null (fun release -> `String (version release)) release; "at", `Float last.at ]
          @ may "project" project @ may "wears" wears)

let is_open (round : Rounds.t) = match round.state with
  | Rounds.Open -> true
  | Taken_back _ | Ended _ -> false

let cards db =
  let* newest = Drafts.newest_of_each db in
  let* placed = Projects.placed db in
  let* worn = Drafts.worn_by_each db in
  let* went_out = Releases.newest_of_each db in
  Masc_result_list.map (fun ((last : Drafts.t), drafts) ->
      let* found = Designs.find db last.design in
      let+ design = Option.to_result found ~none:(last.design ^ " has drafts and is not written down") in
      let release = List.find_opt (fun (release : Releases.t) -> String.equal release.design last.design) went_out in
      let said_in all = List.assoc_opt last.design all in
      { design; project = said_in placed; wears = said_in worn; last; drafts; release }) newest

let front (kit : Kit.t) ~from =
  let+ asked, all = Store.read kit.store (fun db ->
      let* asked = Rounds.waiting db in
      let+ all = cards db in
      List.filter is_open (List.map fst asked), all) in
  turns_begin_anew kit ~from;
  let waiting, more_waiting = page asked ~from and designs, more_designs = page all ~from in
  let waits { design; _ } = List.exists (fun (round : Rounds.t) -> String.equal round.design design.name) waiting in
  let with_its_name one = one.design.name, card kit one in
  `Assoc ([ "waiting", `List (List.map round waiting);
            "cards", `Assoc (List.map with_its_name (List.filter waits all));
            "designs", `List (List.map (card kit) designs) ] @ next ~from (more_waiting || more_designs))

(* -- One project. -- *)

(* The engine draws a specimen of a foundation that has no page: its letters, its
   colours and its sizes, each with its name. At the width of a phone that can
   be read on a card, too. *)
let specimen_frames = [ "390" ]

let specimen (kit : Kit.t) ({ draft; words; _ } : In_common.one) =
  let* sheet = Bytes.put kit.kept "" in
  let+ words = Words.put kit.kept { words with sheet; parts = []; pictures = [] } in
  { Drawings.draft = { draft with words; frames = specimen_frames }; brief = "" }

(* The one that stands for its design. Its parts can be seen on its pictures. *)
let standing kit ({ design; draft; _ } : In_common.one) : Yojson.Safe.t =
  let (_ : Protocol.drawn option), pictures = pictured kit { Drawings.draft; brief = design.brief } in
  `Assoc ([ "design", `String design.name; "draft", `Int draft.n ] @ pictures)

let designs_of shared = texts (List.map (fun (one : In_common.one) -> one.design.name) (In_common.all_of shared))

let foundation kit ({ what = { name; about; _ }; first; _ } as shared : Foundation.t In_common.shared)
  : (Yojson.Safe.t, string) result =
  let+ asked = specimen kit first in
  let (_ : Protocol.drawn option), pictures = pictured kit asked in
  `Assoc ([ "name", `String name; "about", text_or_null about; "designs", designs_of shared ] @ pictures)

let part (shared : string In_common.shared) : Yojson.Safe.t =
  `Assoc [ "name", `String shared.what; "designs", designs_of shared;
           "alike", `Bool (In_common.is_written_alike shared) ]

(* What a draft says that cannot be read is missing here. The log says why, and
   on the board its own card does. *)
let project (kit : Kit.t) name =
  let* all = Store.read kit.store (fun db ->
      let* placed = Projects.placed db in
      let its_own = List.filter (fun (_, project) -> String.equal project name) placed in
      Masc_result_list.map (fun (design, _) ->
          let* found = Designs.find db design in
          let* design = Option.to_result found ~none:(design ^ " belongs to a project and is not written down") in
          let+ stands = In_common.stands db design in
          design, stands) its_own) in
  turns_begin_anew kit ~from:0;
  let one ((design : Designs.t), stands) = Option.bind stands (fun ({ draft; _ } : In_common.stands) ->
      let address = Kit.address draft in
      Option.map (fun words -> { In_common.design; draft; address; words }) (Result.to_option (Kit.words kit draft))) in
  let ones = List.filter_map one all in
  let+ foundations = Masc_result_list.map (foundation kit) (In_common.foundations ones) in
  `Assoc [ "project", `String name; "designs", `List (List.map (standing kit) ones);
           "foundations", `List foundations; "parts", `List (List.map part (In_common.parts ones)) ]

(* -- One design. -- *)

let pin ({ id; by; place = { draft; frame; x; y }; picture; picked; say; at; there; design = _ } : Pins.t) : Yojson.Safe.t =
  let on = match there with
    | Some { mark = Some mark; words } -> [ "mark", `String mark; "on", `String words ]
    | Some { mark = None; words = _ } | None -> [] in
  `Assoc ([ "id", `Int id; "draft", `Int draft; "frame", `String frame; "x", `Int x; "y", `Int y; "say", `String say;
            "at", `Float at ]
          @ may "who" (match by with A_person -> None | A_keeper name -> Some name)
          @ may "picture" picture @ may "picked" picked @ on)

let design (kit : Kit.t) (design : Designs.t) ~from =
  let+ project, drafts, rounds, pins, releases, readers, links = Store.read kit.store (fun db ->
      let* project = Projects.of_design db design.name in
      let* drafts = Drafts.of_design db design.name in
      let* links = Links.of_design db design.name in
      let* rounds = Rounds.of_design db design.name in
      let* pins = Pins.of_design db design.name in
      let* releases = Releases.of_design db design.name in
      let+ readers = Designs.readers db design.name in
      project, drafts, rounds, pins, releases, readers, links) in
  turns_begin_anew kit ~from;
  let drafts, more_drafts = page drafts ~from and rounds, more_rounds = page rounds ~from in
  let pins, more_pins = page pins ~from and releases, more_releases = page releases ~from in
  let one (row : Drafts.t) = draft ?implementation:(List.assoc_opt row.n links) kit design row in
  `Assoc ([ "design", `String design.name; "brief", `String design.brief; "lang", `String design.lang;
            "frames", texts design.frames; "owner", `String design.owner; "readers", texts readers;
            "drafts", `List (List.map one drafts); "rounds", `List (List.map round rounds);
            "pins", `List (List.map pin pins); "releases", `List (List.map release releases) ]
          @ may "project" project @ next ~from (more_drafts || more_rounds || more_pins || more_releases))
