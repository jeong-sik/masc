module State = Trpg_state
module Event = Trpg_event
module Turns = Trpg_turn_laws
module Design = Trpg_design
module Tally = Trpg_tally
module Words = Trpg_words
module Ruleset = Trpg_ruleset
module Flow = Trpg_flow
module View = Trpg_view

(* The page leaves a margin of its own beside the lines. *)
let columns = 78

(* The letters of a rule and of a bar. The page draws them its own way. *)
let rule_letter = "─"
let full = "█"
let empty = "░"

(* How many scenes that are over are listed, one line each. *)
let history = 6

(* How far what a seat says and rolls stands in under its name. *)
let detail = String.make 8 ' '

let guide = "docs/guides/trpg-table.md"

type ink = Plain | Grey | Cyan | Yellow | Green | Red

let line ink text : Yojson.Safe.t =
  let ink = match ink with
    | Plain -> `Null | Grey -> `String "grey" | Cyan -> `String "cyan" | Yellow -> `String "yellow"
    | Green -> `String "green" | Red -> `String "red" in
  `Assoc [ "text", `String text; "ink", ink ]

let lines_in ink texts = List.map (line ink) texts
let blank = line Plain ""

(* -- Letters and columns. -- *)

let is_wide letter = match Uucp.Break.east_asian_width letter with
  | `W | `F -> true
  | `A | `H | `N | `Na -> false

(* The letters of a text, each with its columns. *)
let letters text =
  let rec go at found =
    if at >= String.length text then List.rev found
    else
      let decoded = String.get_utf_8_uchar text at in
      let bytes = Uchar.utf_decode_length decoded in
      let wide = is_wide (Uchar.utf_decode_uchar decoded) in
      go (at + bytes) ((String.sub text at bytes, if wide then 2 else 1) :: found) in
  go 0 []

let width text = List.fold_left (fun sum (_, columns) -> sum + columns) 0 (letters text)

let without_trailing_space text =
  let rec last at = if at > 0 && (match text.[at - 1] with ' ' | '\t' | '\r' -> true | _ -> false) then last (at - 1) else at in
  String.sub text 0 (last (String.length text))

(* A line breaks at a space when it holds one, and anywhere when it does not:
   Korean has few spaces to keep. *)
let wrap_paragraph limit text =
  let rec settle done_ line used columns =
    if String.equal line "" || used + columns <= limit then done_, line, used
    else
      match String.rindex_opt line ' ' with
      | None -> line :: done_, "", 0
      | Some at ->
        let rest = String.sub line (at + 1) (String.length line - at - 1) in
        settle (String.sub line 0 at :: done_) rest (width rest) columns in
  let done_, line, _ = List.fold_left (fun (done_, line, used) (letter, columns) ->
      let done_, line, used = settle done_ line used columns in
      done_, line ^ letter, used + columns) ([], "", 0) (letters text) in
  List.rev (without_trailing_space line :: done_)

let wrap limit text = List.concat_map (wrap_paragraph limit) (String.split_on_char '\n' text)

(* A text behind a prefix on each line. A prefix that fills a line stands on
   lines of its own. *)
let fitting prefix text =
  let room = columns - width prefix in
  if room >= 1 then List.map (fun line -> prefix ^ line) (wrap room text)
  else wrap columns (String.trim prefix) @ wrap columns text

(* A text behind a prefix on the first line and under it on the rest. *)
let hanging prefix text =
  let columns_of_it = width prefix in
  List.mapi (fun at line -> (if at = 0 then prefix else String.make columns_of_it ' ') ^ line)
    (wrap (columns - columns_of_it) text)

let repeated count letter = String.concat "" (List.init (max 0 count) (fun _ -> letter))

let rule label =
  let head = Printf.sprintf "%s%s %s " rule_letter rule_letter label in
  line Grey (head ^ repeated (columns - width head) rule_letter)

(* Ten cells, the nearest number of them full, a half rounded to the even one.
   A round may carry a track past its length. *)
let bar value most =
  let cells = 10 in
  let filled =
    if most <= 0 then 0
    else
      let scaled = cells * min value most in
      let whole = scaled / most and rest = 2 * (scaled mod most) in
      if rest > most || (rest = most && whole land 1 = 1) then whole + 1 else whole in
  repeated filled full ^ repeated (cells - filled) empty

(* -- What the lines say. -- *)

let words_of (table : State.t) = Words.of_language table.opened.language
let said_in (table : State.t) said = Ruleset.in_language table.opened.language said

let came (words : Words.t) (outcome : Ruleset.outcome) =
  if outcome.success then words.success, Green else words.failure, Red

(* The round that is played and the one before it, whose dice explain the
   scene. A round nobody declared in still came to something. *)
let shown_rounds (table : State.t) =
  let played = List.map (fun (one : State.declaration) -> one.in_round) table.declarations
               @ List.map (fun (one : State.result) -> one.of_round) table.results in
  List.sort_uniq Int.compare (List.filter (fun round -> round >= table.turns.round - 1) played)

(* The scene of an earlier round is gone from the screen, so its number alone
   would name nothing. *)
let chosen table round choice =
  let offered = Option.bind (State.scene_of table round) (fun (scene : Event.scene) ->
      if choice >= 1 then List.nth_opt scene.choices (choice - 1) else None) in
  match offered with
  | Some (offered : Event.choice) -> Printf.sprintf "#%d %s" choice offered.text
  | None -> Printf.sprintf "#%d" choice

(* The dice as they are written, d20 or 2d6, and the face of each. *)
let rolled (table : State.t) (roll : Event.roll) =
  let numbers = table.opened.ruleset.numbers in
  (if numbers.dice_count = 1 then Printf.sprintf "d%d" numbers.dice_sides
   else Printf.sprintf "%dd%d" numbers.dice_count numbers.dice_sides),
  String.concat "+" (List.map string_of_int roll.dice)

let tracks (table : State.t) (words : Words.t) =
  let numbers = table.opened.ruleset.numbers in
  Printf.sprintf "  %s %s %d/%d   %s %s %d/%d" words.goal (bar table.goal_track numbers.goal_track) table.goal_track
    numbers.goal_track words.danger (bar table.danger_track numbers.danger_track) table.danger_track numbers.danger_track

let title (table : State.t) (words : Words.t) =
  let parts = [ Some words.title; Some (said_in table table.opened.ruleset.title);
                Option.map (fun design -> words.design ^ " " ^ Event.proposal_text design) table.design;
                Option.map (fun _ -> Printf.sprintf "%s %d" words.round table.turns.round) (State.scene table) ] in
  lines_in Cyan (fitting "" (String.concat "  ·  " (List.filter_map Fun.id parts)))

let character table (words : Words.t) (one : State.character) =
  let scores = String.concat " " (List.map (fun (ability : Ruleset.ability) ->
      let score = Option.value (List.assoc_opt ability.id one.scores.named) ~default:0 in
      Printf.sprintf "%s%d" (said_in table ability.short) score) table.opened.ruleset.abilities) in
  let down = State.down one in
  let state = if down then words.down else if one.operator then words.operator else "" in
  let most = one.scores.most_hp in
  lines_in (if down then Red else Plain)
    (fitting (Printf.sprintf "  %s  " one.name)
       (Printf.sprintf "HP %s %d/%d  %s  %s" (bar one.hp most) one.hp most scores state))
  @ (match one.items with
      | [] -> []
      | _ :: _ -> lines_in Grey (fitting (Printf.sprintf "      %s: " words.items) (String.concat ", " one.items)))

let earlier (table : State.t) (words : Words.t) =
  (* The scene that is played stands in full under this list. *)
  let over = match List.rev table.scenes with [] -> [] | _ :: before -> before in
  List.rev_map (fun (scene : Event.scene) ->
      let shown = fitting (Printf.sprintf "  %s %d  " words.round scene.round) scene.narration in
      line Grey (Option.value (List.nth_opt shown 0) ~default:""))
    (List.filteri (fun at _ -> at < history) over)

let told_text text = List.map (fun line -> "  " ^ line) (wrap (columns - 2) text)

let scene (table : State.t) (words : Words.t) (scene : Event.scene) =
  let choices =
    if Option.is_some table.turns.decided || Option.is_some table.ended then []
    else
      line Yellow ("  " ^ words.choices)
      :: List.concat (List.mapi (fun at (choice : Event.choice) ->
          let numbered = Printf.sprintf "    %d. " (at + 1) in
          lines_in Yellow (hanging numbered choice.text)
          @ lines_in Grey (fitting (String.make (width numbered) ' ')
                             (Words.stakes table.opened.ruleset table.opened.language choice))) scene.choices) in
  (blank :: lines_in Plain (told_text scene.narration))
  @ (blank :: lines_in Yellow (told_text (words.situation ^ ": " ^ scene.situation)))
  @ choices

let declaration table (words : Words.t) (one : State.declaration) =
  let seat = Printf.sprintf "    %s  " one.seat in
  match one.act with
  | State.Held_back -> lines_in Grey (fitting seat one.intent)
  | State.Rolled { choice; roll; outcome } ->
    let word, ink = came words outcome in
    let notation, faces = rolled table roll in
    lines_in Plain (fitting seat (chosen table one.in_round choice))
    @ lines_in Grey (fitting detail one.intent)
    @ [ line ink (Printf.sprintf "%s%s %2s %+3d = %3d   %s %d   %s" detail notation faces roll.modifier outcome.total
                    words.difficulty roll.against word) ]

let came_to (words : Words.t) (result : State.result) =
  String.concat "  ·  "
    ([ Printf.sprintf "%s +%d" words.goal result.goal; Printf.sprintf "%s +%d" words.danger result.danger ]
     @ List.map (fun (seat, hp) -> Printf.sprintf "%s HP-%d" seat hp) result.lost
     @ List.map (fun (seat, item) -> seat ^ " " ^ item) result.found)

let round table (words : Words.t) number =
  (line Grey (Printf.sprintf "  %s %d" words.round number)
   :: List.concat_map (declaration table words) (State.declared_in table number))
  @ (match State.result_of table number with
      | Some result -> lines_in Cyan (fitting (Printf.sprintf "    %s: " words.result) (came_to words result))
      | None -> [])

let ended (table : State.t) (words : Words.t) (finished : Tally.finished) =
  let outcomes = List.filter_map (fun (one : State.declaration) -> match one.act with
      | State.Rolled { choice = _; roll = _; outcome } -> Some outcome.success
      | State.Held_back -> None) table.declarations in
  let standing = List.filter (fun one -> not (State.down one)) table.party in
  let counted = Printf.sprintf "%s %d  ·  %s %d  ·  %s %d/%d  ·  %s %d/%d" words.score finished.score words.rounds
      table.rounds_closed words.checks (List.length (List.filter Fun.id outcomes)) (List.length outcomes) words.standing
      (List.length standing) (List.length table.party) in
  lines_in Red (fitting (Printf.sprintf "◆ %s: " words.ended) (words.ending finished.ending))
  @ lines_in Yellow (fitting "  " counted)
  @ [ line Grey ("  " ^ (if finished.opens_next then words.opens else words.stops)) ]

(* What the table waits for now. *)
let tail (table : State.t) (words : Words.t) =
  match Tally.finished table, State.pending table, table.stall, State.question table with
  | Some finished, (Some _ | None), (Some _ | None), (Some _ | None) -> ended table words finished
  | None, Some _, (Some _ | None), (Some _ | None) ->
    let telling = if Option.is_none (State.scene table) then words.opening
      else if Option.is_some table.turns.decided then words.closing else words.narrating in
    [ line Cyan ("◆ " ^ telling) ]
  | None, None, Some stall, (Some _ | None) -> lines_in Red (fitting "◆ " stall.reason)
  | None, None, None, Some _ -> [ line Cyan ("◆ " ^ words.waiting) ]
  | None, None, None, None -> []

let unopened =
  [ line Cyan Words.english.title; blank; line Grey "No campaign is open. To open one:";
    line Plain "  - Tell the game master Keeper the premise. It opens it with trpg_open.";
    line Plain "  - Or choose this table in the Dashboard, Lanes > Add-ons, and run Open."; blank;
    line Grey (Printf.sprintf "How to play: %s in the masc repository." guide) ]

let lines = function
  | None -> unopened
  | Some (table : State.t) ->
    let words = words_of table in
    let owing = Turns.waiting String.equal table.turns in
    title table words
    @ [ line Grey (tracks table words); rule words.party ]
    @ List.concat_map (character table words) table.party
    @ (rule words.history :: earlier table words)
    @ Option.fold ~none:[] ~some:(scene table words) (State.scene table)
    @ (rule words.declarations :: List.concat_map (round table words) (shown_rounds table))
    @ (match table.told with
        | Some told ->
          (blank :: lines_in Plain (told_text told.narration)) @ (blank :: lines_in Yellow (told_text told.epilogue))
        | None -> [])
    @ (match owing with
        | [] -> []
        | _ :: _ -> lines_in Grey (fitting (Printf.sprintf "  %s: " words.waiting_for) (String.concat ", " owing)))
    @ (rule words.title :: tail table words)

let dice (table : State.t) =
  let words = words_of table in
  let sides = table.opened.ruleset.numbers.dice_sides in
  let of_declaration (one : State.declaration) = match one.act with
    | State.Held_back -> []
    | State.Rolled { choice = _; roll; outcome } ->
      let word, ink = came words outcome in
      let notation, faces = rolled table roll in
      let told = [ line Plain (Printf.sprintf "%s %s %+d = %d" notation faces roll.modifier outcome.total);
                   line ink (Printf.sprintf "%s %d %s" words.difficulty roll.against word) ] in
      let last = List.length roll.dice - 1 in
      List.mapi (fun at value : Yojson.Safe.t ->
          `Assoc [ "sides", `Int sides; "value", `Int value; "round", `Int one.in_round; "seat", `String one.seat;
                   "index", `Int at; "told", `List (if at = last then told else []) ]) roll.dice in
  List.concat_map (fun number -> List.concat_map of_declaration (State.declared_in table number)) (shown_rounds table)

let picture_round (table : State.t) : Yojson.Safe.t =
  if not table.draws then `Null
  else
    let round = match table.told, State.scene table with
      | Some told, (Some _ | None) -> `Int told.of_round
      | None, Some scene -> `Int scene.round
      | None, None -> `Null in
    `Assoc [ "round", round ]

(* -- What the page has to know. -- *)

(* Every wide letter, as runs of code points from first to last. The page
   places letters by these, so it counts columns as [width] does. *)
let wide_runs = lazy (
  let joined runs point = match runs with
    | (first, last) :: rest when last = point - 1 -> (first, point) :: rest
    | [] | _ :: _ -> (point, point) :: runs in
  let rec go letter runs =
    let runs = if is_wide letter then joined runs (Uchar.to_int letter) else runs in
    if Uchar.equal letter Uchar.max then List.rev runs else go (Uchar.succ letter) runs in
  go Uchar.min [])

let layout () : (string * Yojson.Safe.t) list =
  [ "columns", `Int columns;
    "wide", `List (List.map (fun (first, last) : Yojson.Safe.t -> `List [ `Int first; `Int last ]) (Lazy.force wide_runs));
    "rule", `String rule_letter; "full", `String full; "empty", `String empty;
    "picture", `Assoc [ "width", `Int Trpg_picture.grid_width; "height", `Int Trpg_picture.grid_height ] ]

(* -- The campaigns. -- *)

let label (tally : Tally.t) =
  let words = Words.of_language tally.opened.language in
  let number = match tally.design with
    | Some design -> Printf.sprintf "%d (%s %s)" tally.number words.design (Event.proposal_text design)
    | None -> string_of_int tally.number in
  match tally.finished with
  | None -> number ^ " · " ^ words.playing
  | Some finished ->
    Printf.sprintf "%s · %s · %s %d" number (words.ending_name finished.ending) words.score finished.score

let opened_from (tally : Tally.t) designs =
  Option.map (fun design ->
      let words = Words.of_language tally.opened.language in
      let proposed (one : Design.proposed) = Trpg_scene_laws.same_proposal one.proposal design in
      let found = Option.bind designs (fun (designs : Design.t) -> List.find_opt proposed designs.proposals) in
      let named = words.design ^ " " ^ Event.proposal_text design in
      Option.fold ~none:named ~some:(fun (one : Design.proposed) -> named ^ " · " ^ one.reason) found) tally.design

let next_designs (shown : Flow.shown) =
  let words = Option.fold ~none:Words.english ~some:words_of shown.current.table in
  let opening = Trpg_campaigns.opens shown.current in
  let designed = Flow.designs_next shown in
  let waiting, unreadable, proposals, notes = match shown.designs with
    | Ok designs -> View.waits_for_a_design shown designs, [],
                    View.last Tally.shown (Design.proposals_for designs opening),
                    View.last Tally.shown (Design.notes_for designs opening)
    | Error why -> designed, [ why ], [], [] in
  match designed, unreadable, proposals, notes with
  | false, [], [], [] -> []
  | (true | false), _, _, _ ->
    let head = Printf.sprintf "%s %d" words.next opening in
    let proposed (one : Design.proposed) =
      let narrowed = one.difficulty.narrowed and checks = one.difficulty.checks in
      Printf.sprintf "%s %s · %s %d %s %d · %s %d~%d · %s" words.design (Event.proposal_text one.proposal) words.goal
        narrowed.design_goal_track words.danger narrowed.design_danger_track words.difficulty checks.low checks.high
        one.reason in
    let noted (one : Design.noted) =
      Printf.sprintf "%s %s · %s" words.note (Event.proposal_text one.on) one.note in
    ((if waiting then head ^ " · " ^ words.waiting_design else head) :: unreadable)
    @ List.map proposed proposals @ List.map noted notes
