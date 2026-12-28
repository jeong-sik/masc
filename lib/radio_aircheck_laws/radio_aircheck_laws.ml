
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

(** val window : int **)

let window =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))

(** val in_full : bool -> bool -> bool -> bool **)

let in_full finished positive whole =
  (&&) ((&&) finished positive) whole

(** val complete : bool -> bool -> bool -> bool -> bool **)

let complete finished positive whole ended =
  (&&) (in_full finished positive whole) ended

(** val own_voice : bool -> bool -> bool -> bool -> bool -> bool **)

let own_voice panel fill newsroom recorded spoken =
  (&&) ((&&) ((&&) ((&&) (negb panel) (negb fill)) (negb newsroom)) recorded)
    spoken

type bounds =
| Incomplete
| Reversed
| Recorded of int * int

(** val interval : int option -> int option -> bounds **)

let interval lower upper =
  match lower with
  | Some lo ->
    (match upper with
     | Some hi -> if (<=) lo hi then Recorded (lo, hi) else Reversed
     | None -> Incomplete)
  | None -> Incomplete

(** val inside : int -> int option -> int -> bool **)

let inside floor ceiling seq =
  (&&) ((<) floor seq)
    (match ceiling with
     | Some last -> (<=) seq last
     | None -> true)

(** val retained : bool -> int -> int -> bool **)

let retained archived interruption seq =
  (||) archived ((<) interruption seq)

(** val linked : int -> int list -> bool **)

let linked line = function
| [] -> false
| song :: l -> (match l with
                | [] -> (<) line song
                | _ :: _ -> false)

(** val feedback : bool -> bool -> bool -> bool **)

let feedback author approved has_note =
  (&&) ((&&) author approved) has_note

type access =
| Elsewhere
| Forbidden
| Still_live
| Not_completed
| Shared
| Personal

(** val read_report :
    bool -> bool -> bool -> bool -> bool -> bool -> bool -> bool -> access **)

let read_report same_channel operator current enabled newsroom own ended completed =
  if same_channel
  then if (||) operator
            ((&&) ((&&) current enabled) ((||) newsroom ((&&) own completed)))
       then if ended
            then if completed
                 then if (&&) own (negb operator) then Personal else Shared
                 else Not_completed
            else Still_live
       else Forbidden
  else Elsewhere

(** val offer_report : bool -> bool -> bool -> bool -> bool **)

let offer_report current enabled allowed observed =
  (&&) ((&&) ((&&) current enabled) allowed) observed

type edit =
| No_line
| Unchanged
| Conflict
| Save

(** val edit_note : bool -> bool -> int -> int -> edit **)

let edit_note visible same expected current =
  if visible
  then if same
       then Unchanged
       else if (=) expected current then Save else Conflict
  else No_line

type coverage = { covered_to : int; unlogged : int; gap_start : int;
                  longest : int }

(** val blank : int -> coverage **)

let blank first =
  { covered_to = first; unlogged = 0; gap_start = first; longest = 0 }

(** val advance : coverage -> int -> int -> coverage **)

let advance c start finish =
  let gap = (fun a b -> if a <= b then 0 else a - b) start c.covered_to in
  { covered_to = (Stdlib.Int.max c.covered_to (Stdlib.Int.max start finish));
  unlogged = ((+) c.unlogged gap); gap_start =
  (if (<) c.longest gap then c.covered_to else c.gap_start); longest =
  (Stdlib.Int.max c.longest gap) }

(** val finish_at : int -> int -> int option -> int **)

let finish_at past recorded handover =
  Stdlib.Int.min recorded
    (match handover with
     | Some next -> Stdlib.Int.min past next
     | None -> past)

(** val music_during : int -> int -> int -> int -> bool **)

let music_during first start onset finish =
  (&&) ((<=) (Stdlib.Int.max first start) onset) ((<) onset finish)

(** val restart_at_cut : bool -> bool -> bool -> bool **)

let restart_at_cut bounded other earlier =
  (&&) bounded ((||) other earlier)

(** val continuous : bool -> int option -> int -> bool **)

let continuous since next last =
  (&&) since (match next with
              | Some change -> (<) last change
              | None -> true)

(** val presenter_start : bool -> bool -> bool -> bool -> bool -> bool **)

let presenter_start recorded panel named news host_read =
  (&&) ((&&) ((&&) recorded (negb panel)) named) ((||) (negb news) host_read)

type offering =
| No_offer
| Offer_only
| With_lines

(** val cover_page : bool -> bool -> bool -> bool -> bool -> offering **)

let cover_page current available operator invited requested =
  if (&&) ((&&) current available) ((||) operator invited)
  then if (&&) ((&&) (negb operator) invited) requested
       then With_lines
       else Offer_only
  else No_offer

(** val came_back : int -> int option -> bool **)

let came_back cover = function
| Some seq -> (<) cover seq
| None -> false

(** val sounded : bool -> bool -> bool -> bool -> bool -> bool **)

let sounded track inside0 due playing observed =
  (||) track ((&&) inside0 ((||) ((||) due (negb playing)) observed))

(** val set_aside :
    bool -> bool -> bool -> bool -> bool -> int -> int -> bool **)

let set_aside queued approved revised removed alone line song =
  (&&) ((&&) ((&&) ((&&) ((&&) queued approved) revised) removed) alone)
    ((<=) song line)

(** val replayable : bool -> bool -> bool -> bool -> bool -> bool -> bool **)

let replayable whole recent recorded scheduled words news =
  (&&) ((&&) ((&&) ((&&) ((&&) whole recent) recorded) scheduled) words)
    (negb news)

(** val introduces : bool -> bool -> bool -> bool -> bool **)

let introduces replay presenter same_channel earlier =
  (&&) ((&&) ((&&) replay presenter) same_channel) earlier

type ('a, 'b) replay_item =
| Speech of 'a
| Music of 'b

(** val has_speech : ('a1, 'a2) replay_item list -> bool **)

let rec has_speech = function
| [] -> false
| r :: rest -> (match r with
                | Speech _ -> true
                | Music _ -> has_speech rest)

(** val episode :
    ('a1, 'a2) replay_item list -> ('a1, 'a2) replay_item list **)

let episode items =
  if has_speech items then items else []

(** val release_sound : bool -> bool -> bool -> bool **)

let release_sound enabled same_take same_file =
  (&&) ((&&) enabled same_take) same_file
