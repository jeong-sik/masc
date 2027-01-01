type slot =
| One
| Two
| Three

type round =
| Forwards
| Backwards

type part =
| Idea of slot
| Ranking of round

let slots = One :: (Two :: (Three :: []))

let same_slot one other =
  match one, other with
  | One, One | Two, Two | Three, Three -> true
  | One, (Two | Three) | Two, (One | Three) | Three, (One | Two) -> false

type miss =
| Not_usable
| Nobody_to_ask

type ('answer, 'why) told =
| Said of 'answer
| Missed of 'why * miss

type ('answer, 'why) asked = { came : 'answer option; missed : 'why list;
                               over : bool }

let unasked = { came = None; missed = []; over = false }

let tries = 2

let heard what question =
  if question.over then question
  else match what with
    | Said given -> { came = Some given; missed = question.missed; over = true }
    | Missed (because, how) ->
      let missed = because :: question.missed in
      { came = None; missed;
        over = (match how with Nobody_to_ask -> true | Not_usable -> tries <= List.length missed) }

let reopened question = match question.came with Some _ -> question | None -> unasked

let has_come question = match question.came with Some _ -> true | None -> false

type ('idea, 'ranking, 'why) state = { first_idea : ('idea, 'why) asked;
                                      second_idea : ('idea, 'why) asked;
                                      third_idea : ('idea, 'why) asked;
                                      forwards : ('ranking, 'why) asked;
                                      backwards : ('ranking, 'why) asked }

let begun = { first_idea = unasked; second_idea = unasked; third_idea = unasked;
              forwards = unasked; backwards = unasked }

let idea_at now = function
  | One -> now.first_idea
  | Two -> now.second_idea
  | Three -> now.third_idea

let ranking_at now = function
  | Forwards -> now.forwards
  | Backwards -> now.backwards

type ('idea, 'ranking, 'why) news =
| Of_idea of slot * ('idea, 'why) told
| Of_ranking of round * ('ranking, 'why) told

let hear now = function
  | Of_idea (One, what) -> { now with first_idea = heard what now.first_idea }
  | Of_idea (Two, what) -> { now with second_idea = heard what now.second_idea }
  | Of_idea (Three, what) -> { now with third_idea = heard what now.third_idea }
  | Of_ranking (Forwards, what) -> { now with forwards = heard what now.forwards }
  | Of_ranking (Backwards, what) -> { now with backwards = heard what now.backwards }

let reopen now =
  { first_idea = reopened now.first_idea; second_idea = reopened now.second_idea;
    third_idea = reopened now.third_idea; forwards = reopened now.forwards;
    backwards = reopened now.backwards }

let recorded calls = List.fold_left (fun now call -> List.fold_left hear (reopen now) call) begun calls

let came_to now = List.filter (fun which -> has_come (idea_at now which)) slots

let given_by question = match question.came with Some what -> [ what ] | None -> []

let rankings now = given_by now.forwards @ given_by now.backwards

let is_ranked now = match rankings now with [] -> false | _ :: _ -> true

let places_all order =
  List.length order = List.length slots
  && List.for_all (fun which -> List.exists (same_slot which) order) slots

let rec place which = function
  | [] -> 0
  | one :: rest -> if same_slot which one then 0 else 1 + place which rest

let rec places which = function
  | [] -> 0
  | order :: rest -> place which order + places which rest

let stands_before first orders one other =
  places one orders < places other orders
  || (places one orders = places other orders && place one first <= place other first)

let rec insert before one = function
  | [] -> [ one ]
  | next :: rest -> if before one next then one :: next :: rest else next :: insert before one rest

let rec best_first before = function
  | [] -> []
  | one :: rest -> insert before one (best_first before rest)

let highest order_of now =
  match List.map order_of (rankings now) with
  | [] -> came_to now
  | first :: rest -> List.filteri (fun at _ -> at < 2) (best_first (stands_before first (first :: rest)) first)

type 'why ask = { about : part; attempt : int; again : 'why option }

let asks_of about question =
  if question.over then []
  else [ { about; attempt = List.length question.missed + 1; again = List.nth_opt question.missed 0 } ]

let idea_asks now =
  asks_of (Idea One) now.first_idea @ asks_of (Idea Two) now.second_idea @ asks_of (Idea Three) now.third_idea

let ranking_asks now = asks_of (Ranking Forwards) now.forwards @ asks_of (Ranking Backwards) now.backwards

type 'why next =
| Ask of 'why ask list
| Keep of slot list

let next_of order_of now =
  match idea_asks now with
  | one :: rest -> Ask (one :: rest)
  | [] ->
    if List.for_all (fun which -> has_come (idea_at now which)) slots
    then (match ranking_asks now with one :: rest -> Ask (one :: rest) | [] -> Keep (highest order_of now))
    else Keep (came_to now)

type standing =
| Unknown
| Gathering
| Ready of bool

type call =
| Begin_it
| Leave_it
| Ask_for_the_rest

let when_called = function
  | Unknown -> Begin_it
  | Gathering -> Leave_it
  | Ready ranked -> if ranked then Leave_it else Ask_for_the_rest

let unknown_fact same sheet named = List.find_opt (fun one -> not (List.exists (same one) sheet)) named

let rec pull place first others =
  if place <= 0 then first, others
  else match others with
    | [] -> first, others
    | next :: rest -> let one, left = pull (place - 1) next rest in one, first :: left

let rec draw roll turn wanted pool =
  if wanted <= 0 then []
  else match pool with
    | [] -> []
    | first :: others ->
      let one, left = pull (roll turn (List.length pool)) first others in
      one :: draw roll (turn + 1) (wanted - 1) left

let reading_order roll which =
  let drawn = draw roll 0 (List.length slots) slots in
  match which with Forwards -> drawn | Backwards -> List.rev drawn

let hand roll suits ways =
  let suited = draw roll 0 (List.length slots) (List.filter suits ways) in
  suited @ draw roll 0 (List.length slots - List.length suited) (List.filter (fun one -> not (suits one)) ways)

let rec combine all others = match all, others with
  | one :: rest, other :: others -> (one, other) :: combine rest others
  | [], _ | _ :: _, [] -> []

let deal roll suits ways = combine slots (hand roll suits ways)
