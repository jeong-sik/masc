module Lane = Librarian_memory_lane
module Outcome = Librarian_slot_outcome
module Laws = Librarian_bottom_laws

type which = Laws.which =
  | With_memory
  | Alone

type t = (Lane.slot_key, Outcome.size_fact, Librarian_question_id.t) Laws.memory

let empty = Laws.empty
let known t which question = Laws.known Librarian_question_id.equal t which question

let vote : Outcome.unanswered -> Outcome.size_fact Laws.vote = function
  | Refused (Sized fact) -> Measured fact
  | Refused Unsized -> Bare
  | Silent (_ : Outcome.silence) -> Quiet
;;

let votes slots = List.map (fun (key, outcome) -> key, vote outcome) slots

let learn t which question slots =
  Laws.learn Lane.equal_slot_key Librarian_question_id.equal t which question (votes slots)
;;

type verdict =
  | Input
  | All_not_input
  | Not_all

let input : Outcome.size_fact -> bool = function
  | Input_too_large -> true
  | Output_over_reserve | Window_reached -> false
;;

let judge (lane : Lane.t) slots =
  Laws.judge Lane.equal_slot_key input (not (List.is_empty lane.unadmitted))
    (lane.http @ lane.cli) (votes slots)
;;

let fold lane slots =
  match judge lane slots with
  | All_inputs -> Input
  | Every_size -> All_not_input
  | Bare_left | Silent_left -> Not_all
;;

let silent (lane : Lane.t) slots =
  Laws.silent Lane.equal_slot_key (not (List.is_empty lane.unadmitted))
    (lane.http @ lane.cli) (votes slots)
;;

let decide which ~current ~replaced (lane : Lane.t) slots =
  Laws.decision Lane.equal_slot_key input which current replaced
    (not (List.is_empty lane.unadmitted)) (lane.http @ lane.cli) (votes slots)
;;
