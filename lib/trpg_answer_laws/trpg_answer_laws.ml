
(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

type escape =
| The_operator_stops
| An_answer_does_not_fit
| No_decision_came
| The_request_does_not_fit
| The_story_does_not_fit

(** val escapes : escape list **)

let escapes =
  The_operator_stops :: (An_answer_does_not_fit :: (No_decision_came :: (The_request_does_not_fit :: (The_story_does_not_fit :: []))))

type decides =
| Goes_on
| Stops
| Never_came

type answered =
| A_story
| A_picture
| A_declaration
| A_decision of decides
| A_next_story

(** val ends_as : answered -> escape **)

let ends_as = function
| A_story -> The_story_does_not_fit
| A_picture -> The_story_does_not_fit
| A_declaration -> An_answer_does_not_fit
| A_decision what0 ->
  (match what0 with
   | Goes_on -> An_answer_does_not_fit
   | Stops -> The_operator_stops
   | Never_came -> No_decision_came)
| A_next_story -> The_story_does_not_fit

type 'decision ending =
| As_decided of 'decision
| By_escape of escape

type ('table, 'reason) measured =
| Fits of 'table
| Too_long of 'reason

type ('table, 'write, 'reason) kept =
| Written of 'write * 'table
| Not_written of 'reason

(** val ending_of : ('a1 -> 'a2 option) -> 'a1 -> escape -> 'a2 ending **)

let ending_of decided t otherwise =
  match decided t with
  | Some how -> As_decided how
  | None -> By_escape otherwise

(** val ends : ('a1 -> 'a2 option) -> 'a1 -> 'a2 ending list **)

let ends decided t =
  match decided t with
  | Some how -> (As_decided how) :: []
  | None -> map (fun x -> By_escape x) escapes

(** val first_misfit :
    ('a1 -> 'a3 ending -> 'a2 option) -> 'a1 -> 'a3 ending list -> 'a2 option **)

let first_misfit end_misfit =
  let rec first_misfit0 t = function
  | [] -> None
  | one :: rest ->
    (match end_misfit t one with
     | Some why -> Some why
     | None -> first_misfit0 t rest)
  in first_misfit0

(** val takes :
    ('a1 -> 'a4 option) -> ('a1 -> bool) -> ('a1 -> 'a2 -> ('a1, 'a3)
    measured) -> ('a1 -> 'a4 ending -> 'a3 option) -> 'a1 -> 'a2 -> ('a1, 'a3)
    measured **)

let takes decided ended measure end_misfit t one =
  match measure t one with
  | Fits after ->
    if ended after
    then Fits after
    else (match first_misfit end_misfit after (ends decided after) with
          | Some why -> Too_long why
          | None -> Fits after)
  | Too_long why -> Too_long why

(** val written_or_not :
    ('a1 -> 'a4 option) -> ('a1 -> bool) -> ('a1 -> 'a2 -> ('a1, 'a3)
    measured) -> ('a1 -> 'a4 ending -> 'a3 option) -> 'a1 -> 'a2 -> ('a1, 'a2,
    'a3) kept **)

let written_or_not decided ended measure end_misfit t one =
  match takes decided ended measure end_misfit t one with
  | Fits after -> Written (one, after)
  | Too_long why -> Not_written why

(** val end_it :
    ('a1 -> 'a4 option) -> ('a1 -> bool) -> ('a1 -> 'a2 -> ('a1, 'a3)
    measured) -> ('a1 -> 'a4 ending -> 'a3 option) -> ('a4 ending -> 'a2) ->
    'a1 -> answered -> ('a1, 'a2, 'a3) kept **)

let end_it decided ended measure end_misfit end_now t what =
  written_or_not decided ended measure end_misfit t
    (end_now (ending_of decided t (ends_as what)))

(** val keep :
    ('a1 -> 'a4 option) -> ('a1 -> bool) -> ('a1 -> 'a2 -> ('a1, 'a3)
    measured) -> ('a1 -> 'a4 ending -> 'a3 option) -> ('a4 ending -> 'a2) ->
    'a1 -> answered -> 'a2 -> ('a3 -> 'a2 option) -> ('a1, 'a2, 'a3) kept **)

let keep decided ended measure end_misfit end_now t what came instead =
  match takes decided ended measure end_misfit t came with
  | Fits after -> Written (came, after)
  | Too_long why ->
    (match instead why with
     | Some other ->
       (match takes decided ended measure end_misfit t other with
        | Fits after -> Written (other, after)
        | Too_long _ -> end_it decided ended measure end_misfit end_now t what)
     | None -> end_it decided ended measure end_misfit end_now t what)

(** val maybe : 'a1 option -> 'a1 list **)

let maybe = function
| Some it -> it :: []
| None -> []

(** val listed :
    bool -> 'a1 option -> 'a1 option -> 'a1 list -> 'a1 option -> 'a1 option
    -> 'a1 option -> 'a1 list **)

let listed over story picture seats decision declaration next =
  if over
  then app (maybe picture) (maybe next)
  else app (maybe story)
         (app (maybe picture)
           (app seats (app (maybe decision) (maybe declaration))))

type 'request listing =
| Sends of 'request list
| Blocked

(** val as_far_as_fits :
    ('a1 list -> bool) -> 'a1 list -> 'a1 list -> 'a1 list **)

let as_far_as_fits together =
  let rec as_far_as_fits0 before = function
  | [] -> before
  | one :: more ->
    if together (app before (one :: []))
    then as_far_as_fits0 (app before (one :: [])) more
    else before
  in as_far_as_fits0

(** val sent : ('a1 list -> bool) -> 'a1 list -> 'a1 listing **)

let sent together = function
| [] -> Sends []
| first :: rest ->
  if together (first :: [])
  then Sends (as_far_as_fits together (first :: []) rest)
  else Blocked

(** val most_rounds : (int -> bool) -> int -> int **)

let rec most_rounds fits rounds =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> 0)
    (fun fewer ->
    if fits rounds then rounds else most_rounds fits fewer)
    rounds
