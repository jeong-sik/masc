
module Nat =
 struct
 end

type source =
| Podcast
| Live

type ending =
| Heard
| No_transcript
| Unanswered
| Missed

type episode =
| Fetching
| Nothing_sent
| Handed_over
| Over of ending

(** val may_start : source -> episode option -> bool **)

let may_start s = function
| Some e ->
  (match e with
   | Fetching -> false
   | Nothing_sent -> (match s with
                      | Podcast -> true
                      | Live -> false)
   | Handed_over -> false
   | Over _ -> false)
| None -> true

type reply =
| Transcript
| Refusal
| Nothing_left

(** val answered : reply -> episode **)

let answered = function
| Transcript -> Over Heard
| Refusal -> Over No_transcript
| Nothing_left -> Nothing_sent

(** val settled : episode -> episode **)

let settled = function
| Fetching -> Nothing_sent
| Nothing_sent -> Nothing_sent
| Handed_over -> Over Unanswered
| Over o -> Over o

type call =
| Wait
| Listen
| Miss
| Past

(** val live_call : int -> int -> int -> episode option -> call **)

let live_call slack now starts = function
| Some _ -> Past
| None ->
  if (<) now starts
  then Wait
  else if (<) now ((+) starts slack) then Listen else Miss

type 'piece decision =
| Wrote of 'piece
| Passed_over

type ('text, 'piece) kept = { k_until : int; k_text : 'text option;
                              k_passage : 'text option;
                              k_decision : 'piece decision option }

(** val in_use : int -> bool -> int -> bool **)

let in_use now chosen ends =
  (&&) chosen ((<) now ends)

(** val tidied : int -> bool -> ('a1, 'a2) kept -> ('a1, 'a2) kept **)

let tidied now chosen k =
  if in_use now chosen k.k_until
  then k
  else { k_until = k.k_until; k_text = None; k_passage = None; k_decision =
         k.k_decision }

type ('text, 'piece) verdict =
| Writes of 'piece * 'text
| Passes

(** val decided :
    int -> bool -> ('a1, 'a2) verdict -> ('a1, 'a2) kept -> ('a1, 'a2) kept
    option **)

let decided now chosen v k =
  if in_use now chosen k.k_until
  then (match k.k_decision with
        | Some _ -> None
        | None ->
          (match k.k_text with
           | Some words ->
             (match v with
              | Writes (p, passage) ->
                Some { k_until = k.k_until; k_text = (Some words);
                  k_passage = (Some passage); k_decision = (Some (Wrote p)) }
              | Passes ->
                Some { k_until = k.k_until; k_text = (Some words);
                  k_passage = None; k_decision = (Some Passed_over) })
           | None -> None))
  else None

(** val offered : int -> bool -> ('a1, 'a2) kept -> 'a2 option **)

let offered now chosen k =
  if in_use now chosen k.k_until
  then (match k.k_passage with
        | Some _ ->
          (match k.k_decision with
           | Some made ->
             (match made with
              | Wrote p -> Some p
              | Passed_over -> None)
           | None -> None)
        | None -> None)
  else None
