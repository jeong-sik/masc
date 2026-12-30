
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

type turn =
| Statement
| First_question
| Follow_up
| Sign_off
| Comment
| Invalid_turn

(** val intention : bool -> bool -> bool -> bool -> bool -> turn **)

let intention required thread invite closing prompt =
  if invite
  then if closing
       then Invalid_turn
       else if thread then Follow_up else First_question
  else if prompt
       then Invalid_turn
       else if closing
            then if thread then Sign_off else Invalid_turn
            else if thread
                 then if required then Invalid_turn else Comment
                 else Statement

(** val suggestion : bool -> bool -> bool -> bool -> turn -> bool **)

let suggestion author version song scripted choice =
  (&&) ((&&) author version)
    (match choice with
     | Statement -> false
     | First_question -> false
     | Follow_up -> negb song
     | Sign_off -> (||) song scripted
     | Comment -> false
     | Invalid_turn -> false)

(** val substitution : bool -> bool -> bool -> bool **)

let substitution scripted song requested =
  (&&) ((&&) scripted song) (negb requested)

(** val unintroduced : bool -> bool -> bool -> bool **)

let unintroduced presenter needs_intro planned =
  negb ((&&) presenter ((||) needs_intro planned))

(** val previous : bool -> bool -> bool -> bool **)

let previous song heard waiting =
  (&&) ((&&) song heard) (negb waiting)
