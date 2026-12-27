
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

(** val signed_off : bool -> bool -> bool -> bool -> bool -> bool **)

let signed_off closing covering spoken listener question =
  (&&) ((&&) ((&&) ((&&) closing covering) spoken) (negb listener))
    (negb question)

type progress =
| Lost
| Unsent
| Received

(** val sending : int -> progress **)

let sending attempts =
  if (<=) attempts 0 then Unsent else Lost

(** val holds_turn :
    bool -> bool -> bool -> progress -> bool -> bool -> bool **)

let holds_turn review rewriting own delivery already_playing substantial =
  if (||) review ((&&) rewriting own)
  then (match delivery with
        | Lost -> false
        | Unsent -> (||) (negb rewriting) already_playing
        | Received -> (||) already_playing ((&&) (negb rewriting) substantial))
  else false

type decision =
| No_presenter
| Stage_in_use
| In_conversation
| With_editor
| After_stop
| Signed_off
| Guest_missed
| Call_presenter

(** val decide :
    bool -> bool -> bool -> bool -> bool -> bool -> bool -> decision **)

let decide active stage question reviewing stopped covered missed =
  if negb active
  then No_presenter
  else if stage
       then Stage_in_use
       else if question
            then In_conversation
            else if reviewing
                 then With_editor
                 else if stopped
                      then After_stop
                      else if covered
                           then Signed_off
                           else if missed
                                then Guest_missed
                                else Call_presenter

(** val solo : bool -> bool -> bool -> bool -> bool -> bool -> bool **)

let solo own standalone audible queued pending listener =
  (&&)
    ((&&) ((&&) ((&&) ((&&) own standalone) audible) (negb queued))
      (negb pending))
    (negb listener)

type song_cue =
| Quiet
| Write_next
| Before_end
| Remind

(** val while_playing :
    bool -> bool -> int -> int -> int -> int -> int option -> song_cue **)

let while_playing eligible ready left lead delay minimum elapsed =
  if (&&) ((&&) eligible (negb ready)) ((<) 0 left)
  then if (<) lead left
       then Write_next
       else (match elapsed with
             | Some age ->
               if (&&) ((&&) ((<) 0 delay) ((<) minimum left))
                    ((<=) delay age)
               then Remind
               else Quiet
             | None -> Before_end)
  else Quiet

(** val offer_relief :
    bool -> bool -> bool -> bool -> int -> int -> int option -> bool **)

let offer_relief away queued can_fit outstanding delay now = function
| Some start ->
  (&&)
    ((&&) ((&&) ((&&) ((&&) away (negb queued)) can_fit) (negb outstanding))
      ((<) 0 delay))
    ((<=) delay ((fun a b -> if a <= b then 0 else a - b) now start))
| None -> false
