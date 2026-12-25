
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

(** val member : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let member same x l =
  existsb (same x) l

type ('k, 'j) cable_source =
| From_tool_input of 'k * 'j option
| From_elsewhere

type 'k cable_target =
| To_tool_run of 'k
| To_elsewhere

type ('k, 'j) cable = { cable_from : ('k, 'j) cable_source;
                        cable_to : 'k cable_target }

type ('k, 'j) refusal =
| Tool_input_elsewhere of 'k
| Tool_run_other_input of 'k
| Tool_input_unjudged of 'k
| Tool_judge_unknown of 'k * 'j
| Tool_input_twice of 'k

(** val carried : ('a1, 'a2) cable -> 'a1 list **)

let carried c =
  match c.cable_from with
  | From_tool_input (k, _) -> k :: []
  | From_elsewhere -> []

(** val jack_refusals :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let jack_refusals same_keeper c =
  match c.cable_from with
  | From_tool_input (k, _) ->
    (match c.cable_to with
     | To_tool_run k' ->
       if same_keeper k k'
       then []
       else (Tool_input_elsewhere k) :: ((Tool_run_other_input k') :: [])
     | To_elsewhere -> (Tool_input_elsewhere k) :: [])
  | From_elsewhere ->
    (match c.cable_to with
     | To_tool_run k -> (Tool_run_other_input k) :: []
     | To_elsewhere -> [])

(** val judge_refusals :
    ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1, 'a2) cable -> ('a1, 'a2)
    refusal list **)

let judge_refusals same_judge judges c =
  match c.cable_from with
  | From_tool_input (k, judge) ->
    (match judge with
     | Some j ->
       if member same_judge j judges
       then []
       else (Tool_judge_unknown (k, j)) :: []
     | None -> (Tool_input_unjudged k) :: [])
  | From_elsewhere -> []

(** val repeat_refusals :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2) cable -> ('a1, 'a2)
    refusal list **)

let repeat_refusals same_keeper carried_before c =
  map (fun x -> Tool_input_twice x)
    (filter (fun k -> member same_keeper k carried_before) (carried c))

(** val check_after :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 list -> 'a2 list ->
    ('a1, 'a2) cable list -> ('a1, 'a2) refusal list **)

let check_after same_keeper same_judge =
  let rec check_after0 carried_before judges = function
  | [] -> []
  | c :: rest ->
    app (jack_refusals same_keeper c)
      (app (judge_refusals same_judge judges c)
        (app (repeat_refusals same_keeper carried_before c)
          (check_after0 (app (carried c) carried_before) judges rest)))
  in check_after0

(** val check :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1, 'a2)
    cable list -> ('a1, 'a2) refusal list **)

let check same_keeper same_judge judges cs =
  check_after same_keeper same_judge [] judges cs

type ('r, 'n) verdict =
| Run_it
| Stop_it of 'r * 'n
| Ask_a_person of 'n

type ('r, 'n, 'f) judgment =
| Said of ('r, 'n) verdict
| Said_nothing of 'f

type ('c, 'j, 'e, 'b) tool_cable = { tc_id : 'c; tc_judge : 'j;
                                     tc_takes : 'e list; tc_closed : 
                                     'b option }

type ('c, 'j, 'e, 'b) reading =
| Patches_unread
| Not_wired
| Wired of ('c, 'j, 'e, 'b) tool_cable

type ('b, 'r, 'n, 'f) call_stop =
| Stop_closed of 'b
| Stop_judged of 'r * 'n
| Stop_unjudged of 'f
| Stop_path_changed
| Stop_path_unread

type ('b, 'r, 'n, 'f, 'q) taken_end =
| Runs_judged
| Asks_person of 'n
| Waits_already of 'q
| Call_stops of ('b, 'r, 'n, 'f) call_stop

type ('c, 'j, 'e, 'b, 'r, 'n, 'f, 'g, 'q) decision =
| Runs_permitted of 'g
| Gate_answers
| Asks_for_unread_patches
| Waits_unread of 'q
| Cable_answers of ('c, 'j, 'e, 'b) tool_cable
   * ('b, 'r, 'n, 'f, 'q) taken_end

(** val takes :
    ('a3 -> 'a3 -> bool) -> ('a1, 'a2, 'a3, 'a4) tool_cable -> 'a3 -> bool **)

let takes same_kind c e =
  member same_kind e c.tc_takes

(** val stopped_by_second_reading :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
    ('a1, 'a2, 'a3, 'a4) tool_cable -> 'a3 -> ('a1, 'a2, 'a3, 'a4) reading ->
    ('a4, 'a5, 'a6, 'a7) call_stop option **)

let stopped_by_second_reading same_cable same_judge same_kind first e = function
| Patches_unread -> Some Stop_path_unread
| Not_wired -> Some Stop_path_changed
| Wired again ->
  (match again.tc_closed with
   | Some why -> Some (Stop_closed why)
   | None ->
     if (&&)
          ((&&) (same_cable first.tc_id again.tc_id)
            (same_judge first.tc_judge again.tc_judge))
          (takes same_kind again e)
     then None
     else Some Stop_path_changed)

(** val after_judgment :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
    ('a1, 'a2, 'a3, 'a4) tool_cable -> 'a3 -> ('a5, 'a6, 'a7) judgment ->
    (unit -> ('a1, 'a2, 'a3, 'a4) reading) -> (unit -> 'a8 option) -> ('a4,
    'a5, 'a6, 'a7, 'a8) taken_end **)

let after_judgment same_cable same_judge same_kind first e ended second asked_since =
  match ended with
  | Said v ->
    (match v with
     | Run_it ->
       (match stopped_by_second_reading same_cable same_judge same_kind first
                e (second ()) with
        | Some why -> Call_stops why
        | None ->
          (match asked_since () with
           | Some question -> Waits_already question
           | None -> Runs_judged))
     | Stop_it (why, note) -> Call_stops (Stop_judged (why, note))
     | Ask_a_person note -> Asks_person note)
  | Said_nothing why -> Call_stops (Stop_unjudged why)

(** val decide :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
    (unit -> ('a1, 'a2, 'a3, 'a4) reading) -> (unit -> 'a8 option) -> (unit
    -> 'a9 option) -> 'a3 -> (('a1, 'a2, 'a3, 'a4) tool_cable -> ('a5, 'a6,
    'a7) judgment) -> (unit -> ('a1, 'a2, 'a3, 'a4) reading) -> (unit -> 'a9
    option) -> ('a1, 'a2, 'a3, 'a4, 'a5, 'a6, 'a7, 'a8, 'a9) decision **)

let decide same_cable same_judge same_kind first permitted waiting e judge second asked_since =
  match first () with
  | Patches_unread ->
    (match permitted () with
     | Some g -> Runs_permitted g
     | None ->
       (match waiting () with
        | Some question -> Waits_unread question
        | None -> Asks_for_unread_patches))
  | Not_wired -> Gate_answers
  | Wired c ->
    if takes same_kind c e
    then (match permitted () with
          | Some g -> Runs_permitted g
          | None ->
            Cable_answers (c,
              (match c.tc_closed with
               | Some why -> Call_stops (Stop_closed why)
               | None ->
                 (match waiting () with
                  | Some question -> Waits_already question
                  | None ->
                    after_judgment same_cable same_judge same_kind c e
                      (judge c) second asked_since))))
    else Gate_answers
