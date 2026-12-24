
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type effect_reading =
| No_effect_observed
| Effect_attempted
| Observation_unavailable

type 'call report =
| Reached_outside
| Own_call of 'call
| Own_session_work of 'call
| Out_of_sight
| Nothing_ran
| Text_shown

type 'call seen = { reached : bool; unexplained : 'call list;
                    out_of_sight : bool; shown : bool }

(** val nothing_yet : 'a1 seen **)

let nothing_yet =
  { reached = false; unexplained = []; out_of_sight = false; shown = false }

(** val effect_of : 'a1 seen -> effect_reading **)

let effect_of s =
  if s.reached
  then Effect_attempted
  else (match s.unexplained with
        | [] ->
          if (||) s.out_of_sight s.shown
          then Observation_unavailable
          else No_effect_observed
        | _ :: _ -> Effect_attempted)

type turn = { callers_own_input : bool; goes_on : bool; step_saved : 
              bool; reading : effect_reading }

type resend =
| Same_request
| Smaller_request

(** val nothing_to_repeat : effect_reading -> bool **)

let nothing_to_repeat = function
| No_effect_observed -> true
| Effect_attempted -> false
| Observation_unavailable -> false

(** val may_resend : resend -> turn -> bool **)

let may_resend what t =
  (&&) ((&&) (nothing_to_repeat t.reading) (negb t.step_saved))
    (match what with
     | Same_request -> true
     | Smaller_request -> (&&) (negb t.callers_own_input) (negb t.goes_on))

(** val note : ('a1 -> 'a1 -> bool) -> 'a1 seen -> 'a1 report -> 'a1 seen **)

let note same s = function
| Reached_outside ->
  { reached = true; unexplained = s.unexplained; out_of_sight =
    s.out_of_sight; shown = s.shown }
| Own_call c ->
  if existsb (same c) s.unexplained
  then s
  else { reached = s.reached; unexplained = (c :: s.unexplained);
         out_of_sight = s.out_of_sight; shown = s.shown }
| Own_session_work c ->
  { reached = s.reached; unexplained =
    (filter (fun other -> negb (same c other)) s.unexplained); out_of_sight =
    s.out_of_sight; shown = s.shown }
| Out_of_sight ->
  { reached = s.reached; unexplained = s.unexplained; out_of_sight = true;
    shown = s.shown }
| Nothing_ran ->
  { reached = s.reached; unexplained = s.unexplained; out_of_sight = false;
    shown = s.shown }
| Text_shown ->
  { reached = s.reached; unexplained = s.unexplained; out_of_sight =
    s.out_of_sight; shown = true }

type failure = { settled_only_here : bool; another_may_serve : bool;
                 progress_saved : bool; new_turn_follows : bool;
                 untried_asked : bool; left_behind : effect_reading }

type 'runtime step =
| Ask of 'runtime * 'runtime list
| Nobody_to_ask
| Hand_over of 'runtime * 'runtime list
| Resume_here
| End_turn

(** val hand_over :
    ('a1 -> bool) -> failure -> 'a1 list -> 'a1 step -> 'a1 step **)

let hand_over untried f remaining otherwise =
  if (&&) f.another_may_serve f.untried_asked
  then (match filter untried remaining with
        | [] -> otherwise
        | next :: others -> Hand_over (next, others))
  else otherwise

(** val next_step :
    ('a1 -> bool) -> failure -> 'a1 list -> 'a1 list -> 'a1 step **)

let next_step untried f callable waiting =
  let remaining = app callable waiting in
  if f.settled_only_here
  then End_turn
  else (match f.left_behind with
        | No_effect_observed ->
          (match remaining with
           | [] -> Nobody_to_ask
           | _ :: _ ->
             if negb f.another_may_serve
             then End_turn
             else if f.progress_saved
                  then hand_over untried f remaining
                         (if f.new_turn_follows then End_turn else Resume_here)
                  else (match callable with
                        | [] -> Nobody_to_ask
                        | next :: others -> Ask (next, (app others waiting))))
        | Effect_attempted ->
          if f.new_turn_follows
          then hand_over untried f remaining End_turn
          else End_turn
        | Observation_unavailable ->
          if f.new_turn_follows
          then hand_over untried f remaining End_turn
          else Resume_here)
