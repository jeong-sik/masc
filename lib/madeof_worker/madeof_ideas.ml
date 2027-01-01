open Argument_shape

(* -- Facts. -- *)

type sheet = { text : string; ids : string list }

(* A question carries the whole sheet, and it has to fit into one reply. *)
let most_bytes = 256 * 1024

let bare cell =
  String.of_seq (Seq.filter (function '*' | '`' | ' ' | '\t' -> false | _ -> true) (String.to_seq cell))

let first_cell line = match String.split_on_char '|' (String.trim line) with
  | "" :: cell :: _ :: _ -> Some (bare cell)
  | _ -> None

let is_rule cell = String.contains cell '-' && String.for_all (function '-' | ':' -> true | _ -> false) cell

(* The row above a rule names the columns. *)
let rec ids_of = function
  | Some _ :: (Some below :: _ as rest) when is_rule below -> ids_of rest
  | Some cell :: rest when not (String.equal cell "" || is_rule cell) -> cell :: ids_of rest
  | (Some _ | None) :: rest -> ids_of rest
  | [] -> []

let sheet text =
  if String.length text > most_bytes then Error (Printf.sprintf "must have at most %d bytes" most_bytes)
  else if not (String_util.is_valid_utf8 text) then Error "must be UTF-8 text"
  else match ids_of (List.map first_cell (String.split_on_char '\n' text)) with
    | [] -> Error "must have a Markdown table whose first column numbers the facts"
    | ids -> Ok { text; ids }

(* -- Answers. -- *)

type slot = One | Two | Three
type round = Forwards | Backwards
type part = Idea of slot | Ranking of round

let slots = [ One; Two; Three ]
let rounds = [ Forwards; Backwards ]
let parts = List.map (fun slot -> Idea slot) slots @ List.map (fun round -> Ranking round) rounds

let part_name = function
  | Idea One -> "idea_1"
  | Idea Two -> "idea_2"
  | Idea Three -> "idea_3"
  | Ranking Forwards -> "pick_1"
  | Ranking Backwards -> "pick_2"

let part_of_name name = List.find_opt (fun part -> String.equal name (part_name part)) parts

let output = function
  | Idea _ as part -> part_name part
  | Ranking _ -> "pick"

type idea = { name : string; opening : string; sent : (string * Yojson.Safe.t) list }
type note = { strong : string; weak : string }
type ranking = { order : slot list; notes : (slot * note) list }

let fact_of { ids; _ } = checked (fun id ->
    if List.mem (bare id) ids then Ok id
    else Error (Printf.sprintf "is %s, which the sheet does not have. It has %s" id (String.concat ", " ids))) text

let idea_from sheet =
  let others = List.fold_left (fun before line -> let+ () = before and+ (_ : string) = need line text in ()) nothing
      [ "insight"; "act"; "change"; "hardest"; "phone"; "only_here"; "risk" ] in
  let fields =
    let+ name = need "name" text
    and+ opening = need "opening" text
    and+ () = others
    and+ (_ : string list) = need "facts" (many ~least:1 (fact_of sheet)) in
    name, opening in
  closed (let+ (name, opening), sent = as_sent fields in { name; opening; sent })

let each_once named =
  if List.compare_lengths named slots = 0 && List.for_all (fun slot -> List.mem slot named) slots then Ok ()
  else Error "must name each idea once"

(* What an idea is called where it is ranked. *)
let labels = [ "가"; "나"; "다" ]

let draw ~seed wanted pool =
  let dice = Digestif.SHA256.(to_raw_string (digest_string seed)) in
  let rec from at pool = match pool with
    | _ :: _ when at < wanted ->
      let place = Char.code dice.[at] mod List.length pool in
      List.nth pool place :: from (at + 1) (List.filteri (fun other _ -> other <> place) pool)
    | _ -> [] in
  from 0 pool

let reading_order ~gathering round =
  let drawn = draw ~seed:gathering (List.length slots) slots in
  List.combine labels (match round with Forwards -> drawn | Backwards -> List.rev drawn)

let ranking_from read_as =
  let named = one_of read_as in
  let note = closed (
      let+ slot = need "idea" named and+ strong = need "strong" text and+ weak = need "weak" text in
      slot, { strong; weak }) in
  closed (
    let+ order = need "order" (checked (fun order -> Result.map (fun () -> order) (each_once order)) (many named))
    and+ notes = need "notes" (checked (fun notes ->
        Result.map (fun () -> notes) (each_once (List.map fst notes))) (many note)) in
    { order; notes })

type 'a told = Said of 'a | Missed of { why : string; final : bool }
type answer = Idea_told of slot * idea told | Ranking_told of round * ranking told

let read sheet ~gathering part json =
  let the_answer shape = Argument_shape.read shape "the answer" json in
  match part with
  | Idea slot -> Result.map (fun idea -> Idea_told (slot, Said idea)) (the_answer (idea_from sheet))
  | Ranking round ->
    Result.map (fun ranking -> Ranking_told (round, Said ranking))
      (the_answer (ranking_from (reading_order ~gathering round)))

let missed part ~why ~final = match part with
  | Idea slot -> Idea_told (slot, Missed { why; final })
  | Ranking round -> Ranking_told (round, Missed { why; final })

(* -- What is next. -- *)

(* The newest miss comes first. *)
type 'a asked = { said : 'a option; missed : string list; over : bool }
type t = { ideas : (slot * idea asked) list; rankings : (round * ranking asked) list }

let begun =
  let unasked = { said = None; missed = []; over = false } in
  { ideas = List.map (fun slot -> slot, unasked) slots;
    rankings = List.map (fun round -> round, unasked) rounds }

(* A question is asked once more when its answer could not be used. *)
let tries = 2

let heard told asked =
  if asked.over then asked
  else match told with
    | Said said -> { asked with said = Some said; over = true }
    | Missed { why; final } ->
      let missed = why :: asked.missed in
      { asked with missed; over = final || List.compare_length_with missed tries >= 0 }

let at key change = List.map (fun (other, asked) -> other, if other = key then change asked else asked)

let hear state = function
  | Idea_told (slot, told) -> { state with ideas = at slot (heard told) state.ideas }
  | Ranking_told (round, told) -> { state with rankings = at round (heard told) state.rankings }

let reopen { ideas; rankings } =
  let open_again (key, asked) =
    key, if Option.is_some asked.said then asked else { said = None; missed = []; over = false } in
  { ideas = List.map open_again ideas; rankings = List.map open_again rankings }

type ask = { part : part; attempt : int; again : string option }
type next = Ask of ask list | Keep of slot list

let waiting part asked = List.filter_map (fun (key, { missed; over; _ }) ->
    if over then None
    else Some { part = part key; attempt = List.length missed + 1; again = List.nth_opt missed 0 }) asked

let idea { ideas; _ } slot = Option.bind (List.assoc_opt slot ideas) (fun asked -> asked.said)
let came state = List.filter (fun slot -> Option.is_some (idea state slot)) slots

let ranked { rankings; _ } = List.filter_map (fun (_, asked) -> asked.said) rankings

let is_ranked state = not (List.is_empty (ranked state))

(* Kept of three ideas that were ranked. *)
let kept = 2

let highest state = match ranked state with
  | [] -> came state
  | first :: _ as rankings ->
    let place slot { order; _ } = List.length (List.take_while (fun other -> other <> slot) order) in
    let places slot = List.fold_left (fun sum ranking -> sum + place slot ranking) 0 rankings in
    (* Where the places come to the same, the first ranking decides. *)
    List.take kept (List.stable_sort (fun one other -> Int.compare (places one) (places other)) first.order)

let next state =
  match waiting (fun slot -> Idea slot) state.ideas with
  | _ :: _ as asks -> Ask asks
  | [] when List.compare_lengths (came state) slots < 0 -> Keep (came state)
  | [] ->
    (match waiting (fun round -> Ranking round) state.rankings with
     | _ :: _ as asks -> Ask asks
     | [] -> Keep (highest state))

let notes state slot = List.filter_map (fun { notes; _ } -> List.assoc_opt slot notes) (ranked state)

let misses { ideas; rankings } =
  let of_part part asked =
    List.concat_map (fun (key, { missed; _ }) -> List.rev_map (fun why -> part key, why) missed) asked in
  of_part (fun slot -> Idea slot) ideas @ of_part (fun round -> Ranking round) rankings
