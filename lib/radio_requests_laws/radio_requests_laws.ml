
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

type state =
| Pending
| Played
| Replied
| Dismissed

type request = { rq_channel : string; rq_song : string option;
                 rq_state : state; rq_reply : string option;
                 rq_coming : bool; rq_prepared : bool; rq_created : int;
                 rq_place : int }

(** val undecided : state -> bool **)

let undecided = function
| Pending -> true
| Played -> false
| Replied -> false
| Dismissed -> false

(** val pending : request -> bool **)

let pending r =
  undecided r.rq_state

(** val recent : int option -> request -> bool **)

let recent since r =
  match since with
  | Some start -> (<=) start r.rq_created
  | None -> true

(** val unanswered : int option -> request -> bool **)

let unanswered since r =
  (&&) ((&&) (pending r) (negb r.rq_coming)) (recent since r)

(** val holds_airtime : int option -> request -> bool **)

let holds_airtime since r =
  (&&) (pending r) ((||) (recent since r) r.rq_coming)

(** val has_room : int -> int -> bool **)

let has_room most waiting =
  (<) waiting most

type refusal =
| Elsewhere
| Another_song
| Taken

(** val other_song : string option -> string option -> bool **)

let other_song a b =
  match a with
  | Some one ->
    (match b with
     | Some other -> negb ((=) one other)
     | None -> false)
  | None -> false

(** val free : request -> bool **)

let free r =
  (&&) (pending r) (negb r.rq_coming)

(** val refuses : string -> string option -> request -> refusal option **)

let refuses channel song r =
  if negb ((=) r.rq_channel channel)
  then Some Elsewhere
  else if other_song song r.rq_song
       then Some Another_song
       else if free r then None else Some Taken

type settlement =
| Answered_in_words
| Turned_down

(** val outcome : settlement -> state **)

let outcome = function
| Answered_in_words -> Replied
| Turned_down -> Dismissed

(** val settles : settlement -> request -> state option **)

let settles how r =
  if free r then Some (outcome how) else None

(** val answered_by : string -> request -> bool **)

let answered_by piece r =
  match r.rq_reply with
  | Some reply -> (=) reply piece
  | None -> false

(** val aired : bool -> string -> request -> state option **)

let aired song piece r =
  if (&&) (pending r) (answered_by piece r)
  then Some (if song then Played else Replied)
  else None

(** val carries : string -> string -> bool -> request -> bool **)

let carries channel piece songs_only r =
  (&&)
    ((&&) ((&&) (pending r) ((=) r.rq_channel channel)) (answered_by piece r))
    (match r.rq_song with
     | Some _ -> true
     | None -> negb songs_only)

(** val on_its_way : request -> bool **)

let on_its_way r =
  (||) r.rq_coming r.rq_prepared

(** val fresh : int option -> request -> bool **)

let fresh since r =
  match since with
  | Some start -> (<=) start r.rq_created
  | None -> false

(** val older : request -> request -> bool **)

let older a b =
  if (=) a.rq_created b.rq_created
  then (<=) a.rq_place b.rq_place
  else (<) a.rq_created b.rq_created

(** val before : int option -> request -> request -> bool **)

let before since a b =
  if on_its_way a
  then if on_its_way b then older a b else false
  else if on_its_way b
       then true
       else if fresh since a
            then if fresh since b then older a b else true
            else if fresh since b then false else older a b

type claim =
| Check_play
| Say of settlement

type resolution =
| Unchanged
| Not_played
| Already_handled
| Save of settlement

(** val claimed : claim -> state **)

let claimed = function
| Check_play -> Played
| Say how -> outcome how

(** val same_state : state -> state -> bool **)

let same_state s other =
  match s with
  | Pending ->
    (match other with
     | Pending -> true
     | Played -> false
     | Replied -> false
     | Dismissed -> false)
  | Played ->
    (match other with
     | Pending -> false
     | Played -> true
     | Replied -> false
     | Dismissed -> false)
  | Replied ->
    (match other with
     | Pending -> false
     | Played -> false
     | Replied -> true
     | Dismissed -> false)
  | Dismissed ->
    (match other with
     | Pending -> false
     | Played -> false
     | Replied -> false
     | Dismissed -> true)

(** val respond : claim -> request -> resolution **)

let respond c r =
  if same_state r.rq_state (claimed c)
  then Unchanged
  else (match c with
        | Check_play -> Not_played
        | Say how ->
          (match settles how r with
           | Some _ -> Save how
           | None -> Already_handled))
