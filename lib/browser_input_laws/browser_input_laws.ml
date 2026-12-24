
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
 end

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

(** val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1 **)

let fold_left f =
  let rec fold_left0 l a0 =
    match l with
    | [] -> a0
    | b :: l0 -> fold_left0 l0 (f a0 b)
  in fold_left0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

type dialog_member =
| No_dialog
| A_dialog
| Not_a_dialog

type said =
| A_receipt of bool * dialog_member
| Null
| Another_value

type resolution =
| Transient
| Permanent

type refusable_gesture =
| Click
| Double_click
| Drag_and_drop

type thrown =
| Target_not_resolved of resolution
| Another_error

type reach =
| Page_scope
| Space_scope

type pending = { generation : string; command_id : string;
                 page_label : string; scope : reach }

type origin =
| By_agent
| Origin_unknown

type page = { space : int; label : string option; target : string;
              opened : origin }

type binding = { of_command : string; of_generation : string; at_step : 
                 int; source : page; current : page }

type 'why unreleased =
| Receipt_with_dialog
| Void_answer
| Undeclared_answer
| Never_returned
| Native_window_unconfirmed of 'why
| Conflicting_evidence

type ('completion, 'why) step_answer =
| Receipt_without_dialog
| Native_window_tail of 'completion
| Refused_before_press of resolution
| Unreleased of 'why unreleased

(** val answer_of_said : said -> ('a1, 'a2) step_answer **)

let answer_of_said = function
| A_receipt (declared, dialog) ->
  if declared
  then (match dialog with
        | No_dialog -> Receipt_without_dialog
        | A_dialog -> Unreleased Receipt_with_dialog
        | Not_a_dialog -> Unreleased Undeclared_answer)
  else Unreleased Undeclared_answer
| Null -> Unreleased Void_answer
| Another_value -> Unreleased Undeclared_answer

(** val answer_of_error :
    refusable_gesture option -> thrown -> ('a1, 'a2) step_answer **)

let answer_of_error gesture error =
  match gesture with
  | Some r ->
    (match r with
     | Click ->
       (match error with
        | Target_not_resolved kind -> Refused_before_press kind
        | Another_error -> Unreleased Never_returned)
     | Double_click ->
       (match error with
        | Target_not_resolved kind -> Refused_before_press kind
        | Another_error -> Unreleased Never_returned)
     | Drag_and_drop ->
       (match error with
        | Target_not_resolved kind -> Refused_before_press kind
        | Another_error -> Unreleased Never_returned))
  | None -> Unreleased Never_returned

type 'completion evidence =
| Receipt_step of int
| Window_step of 'completion

type 'completion proof =
| Released_by_receipts of int list
| Completed_by_evidence of 'completion evidence list

type 'completion settled =
| No_hold
| Released of 'completion proof

type 'why doubt = { index : int; answer : 'why unreleased }

type 'why unconfirmed =
| Step_not_released of 'why doubt
| Held_by_script_report

type ('completion, 'why) verdict =
| Settled of 'completion settled
| Unconfirmed of 'why unconfirmed

(** val stricter :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) step_answer -> ('a1, 'a2) step_answer
    -> ('a1, 'a2) step_answer **)

let stricter same_completion kept later =
  match kept with
  | Receipt_without_dialog ->
    (match later with
     | Receipt_without_dialog -> kept
     | Native_window_tail _ -> Unreleased Conflicting_evidence
     | Refused_before_press _ -> Unreleased Conflicting_evidence
     | Unreleased _ -> later)
  | Native_window_tail a ->
    (match later with
     | Receipt_without_dialog -> Unreleased Conflicting_evidence
     | Native_window_tail b ->
       if same_completion a b then kept else Unreleased Conflicting_evidence
     | Refused_before_press _ -> Unreleased Conflicting_evidence
     | Unreleased _ -> later)
  | Refused_before_press _ ->
    (match later with
     | Receipt_without_dialog -> Unreleased Conflicting_evidence
     | Native_window_tail _ -> Unreleased Conflicting_evidence
     | Refused_before_press _ -> kept
     | Unreleased _ -> later)
  | Unreleased _ -> kept

(** val put_answer :
    ('a1 -> 'a1 -> bool) -> int -> ('a1, 'a2) step_answer -> (int * ('a1,
    'a2) step_answer) list -> (int * ('a1, 'a2) step_answer) list **)

let put_answer same_completion =
  let rec put_answer0 step new0 = function
  | [] -> (step, new0) :: []
  | p :: rest ->
    let (at_, kept) = p in
    if (=) at_ step
    then (at_, (stricter same_completion kept new0)) :: rest
    else (at_, kept) :: (put_answer0 step new0 rest)
  in put_answer0

(** val one_each :
    ('a1 -> 'a1 -> bool) -> (int * ('a1, 'a2) step_answer) list ->
    (int * ('a1, 'a2) step_answer) list **)

let one_each same_completion answers =
  fold_left (fun steps one ->
    put_answer same_completion (fst one) (snd one) steps) answers []

(** val same_text : string option -> string option -> bool **)

let same_text a b =
  match a with
  | Some a0 -> (match b with
                | Some b0 -> (=) a0 b0
                | None -> false)
  | None -> (match b with
             | Some _ -> false
             | None -> true)

(** val same_origin : origin -> origin -> bool **)

let same_origin a b =
  match a with
  | By_agent -> (match b with
                 | By_agent -> true
                 | Origin_unknown -> false)
  | Origin_unknown ->
    (match b with
     | By_agent -> false
     | Origin_unknown -> true)

(** val same_page : page -> page -> bool **)

let same_page a b =
  (&&)
    ((&&) ((&&) ((=) a.space b.space) (same_text a.label b.label))
      ((=) a.target b.target))
    (same_origin a.opened b.opened)

(** val same_command : binding -> binding -> bool **)

let same_command a b =
  (&&)
    ((&&) ((=) a.of_command b.of_command)
      ((=) a.of_generation b.of_generation))
    (same_page a.source b.source)

type ('completion, 'why) reading =
| Clear of 'completion evidence list
| Doubtful of 'why doubt

(** val and_then :
    'a1 evidence -> ('a1, 'a2) reading -> ('a1, 'a2) reading **)

let and_then one = function
| Clear steps -> Clear (one :: steps)
| Doubtful first -> Doubtful first

(** val read_steps :
    ('a1 -> binding) -> binding option -> (int * ('a1, 'a2) step_answer) list
    -> ('a1, 'a2) reading **)

let read_steps binding_of =
  let rec read_steps0 before = function
  | [] -> Clear []
  | p :: rest ->
    let (step, s) = p in
    (match s with
     | Receipt_without_dialog ->
       and_then (Receipt_step step) (read_steps0 before rest)
     | Native_window_tail window ->
       let whose = binding_of window in
       if (&&) ((=) whose.at_step step)
            (match before with
             | Some other -> same_command other whose
             | None -> true)
       then and_then (Window_step window) (read_steps0 (Some whose) rest)
       else Doubtful { index = step; answer = Conflicting_evidence }
     | Refused_before_press _ -> read_steps0 before rest
     | Unreleased reason -> Doubtful { index = step; answer = reason })
  in read_steps0

(** val receipts_only : 'a1 evidence list -> int list option **)

let receipts_only steps =
  let rec receipts_only0 = function
  | [] -> Some []
  | e :: rest ->
    (match e with
     | Receipt_step step ->
       (match receipts_only0 rest with
        | Some receipts -> Some (step :: receipts)
        | None -> None)
     | Window_step _ -> None)
  in receipts_only0 steps

(** val judge :
    ('a1 -> 'a1 -> bool) -> ('a1 -> binding) -> (int * ('a1, 'a2)
    step_answer) list -> ('a1, 'a2) verdict **)

let judge same_completion binding_of answers =
  match read_steps binding_of None (one_each same_completion answers) with
  | Clear steps ->
    (match steps with
     | [] -> Settled No_hold
     | _ :: _ ->
       Settled (Released
         (match receipts_only steps with
          | Some receipts -> Released_by_receipts receipts
          | None -> Completed_by_evidence steps)))
  | Doubtful first -> Unconfirmed (Step_not_released first)

type ('completion, 'why) report =
| Agreed of ('completion, 'why) verdict
| Contradicted of 'why unconfirmed

(** val heard :
    ('a1 -> 'a1 -> bool) -> ('a1 -> binding) -> bool -> (int * ('a1, 'a2)
    step_answer) list -> (int * ('a1, 'a2) step_answer) option -> ('a1, 'a2)
    report **)

let heard same_completion binding_of says_released answers failed_step =
  match judge same_completion binding_of
          (app answers
            (match failed_step with
             | Some one -> one :: []
             | None -> [])) with
  | Settled how ->
    if says_released
    then Agreed (Settled how)
    else (match failed_step with
          | Some p ->
            let (_, s) = p in
            (match s with
             | Receipt_without_dialog ->
               Agreed (Unconfirmed Held_by_script_report)
             | Native_window_tail _ ->
               Agreed (Unconfirmed Held_by_script_report)
             | Refused_before_press _ -> Agreed (Settled how)
             | Unreleased _ -> Agreed (Unconfirmed Held_by_script_report))
          | None -> Agreed (Unconfirmed Held_by_script_report))
  | Unconfirmed reason ->
    if says_released then Contradicted reason else Agreed (Unconfirmed reason)

type readiness =
| Command_settled
| Release_uncertain of pending

type state =
| Available of readiness
| Pending of pending * readiness

(** val begin_holding : state -> pending -> state **)

let begin_holding now which =
  match now with
  | Available previous -> Pending (which, previous)
  | Pending (earlier, _) -> Pending (which, (Release_uncertain earlier))

(** val says_settled : state -> bool **)

let says_settled = function
| Available now0 ->
  (match now0 with
   | Command_settled -> true
   | Release_uncertain _ -> false)
| Pending (_, _) -> false

(** val windows_of : 'a1 settled -> 'a1 list **)

let windows_of = function
| No_hold -> []
| Released by_ ->
  (match by_ with
   | Released_by_receipts _ -> []
   | Completed_by_evidence steps ->
     flat_map (fun one ->
       match one with
       | Receipt_step _ -> []
       | Window_step window -> window :: []) steps)

(** val closes : ('a1 -> binding) -> int -> pending -> 'a1 -> bool **)

let closes binding_of here which window =
  let whose = binding_of window in
  (&&)
    ((&&)
      ((&&)
        ((&&) ((=) whose.of_command which.command_id)
          ((=) whose.of_generation which.generation))
        ((=) whose.source.space here))
      (same_text whose.source.label (Some which.page_label)))
    (match which.scope with
     | Page_scope -> same_page whose.current whose.source
     | Space_scope -> true)

type settlement =
| Now of state
| Another_input
| Not_its_evidence

(** val settle :
    ('a1 -> binding) -> int -> state -> string -> 'a1 settled -> settlement **)

let settle binding_of here now about how =
  match now with
  | Available _ -> Another_input
  | Pending (which, previous) ->
    if (=) which.generation about
    then (match how with
          | No_hold -> Now (Available previous)
          | Released _ ->
            if forallb (closes binding_of here which) (windows_of how)
            then Now (Available Command_settled)
            else Not_its_evidence)
    else Another_input

(** val at_first : state **)

let at_first =
  Available Command_settled
