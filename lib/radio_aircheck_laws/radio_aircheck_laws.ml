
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

(** val complete : bool -> bool -> bool -> bool -> bool **)

let complete finished positive whole ended =
  (&&) ((&&) ((&&) finished positive) whole) ended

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
