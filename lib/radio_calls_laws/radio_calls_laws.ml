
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

type call =
| C_script
| C_music
| C_reminder
| C_desk
| C_guest
| C_other

type reason =
| R_ready
| R_now
| R_desk
| R_fill

type value =
| V_id
| V_number
| V_yes
| V_reason of reason
| V_private

type word =
| W_script
| W_revision
| W_channel
| W_start
| W_stop
| W_reason
| W_unfilled
| W_panel
| W_requests
| W_story

(** val tells : call -> reason -> bool **)

let tells c = function
| R_ready -> true
| R_now -> true
| R_desk ->
  (match c with
   | C_script -> false
   | C_music -> false
   | C_reminder -> false
   | C_desk -> true
   | C_guest -> false
   | C_other -> false)
| R_fill ->
  (match c with
   | C_script -> false
   | C_music -> false
   | C_reminder -> true
   | C_desk -> false
   | C_guest -> false
   | C_other -> false)

(** val asked : call -> reason -> word list **)

let asked c = function
| R_ready ->
  (match c with
   | C_script -> []
   | C_music -> W_panel :: (W_requests :: (W_story :: []))
   | C_reminder -> []
   | C_desk -> []
   | C_guest -> []
   | C_other -> [])
| R_now -> []
| R_desk -> []
| R_fill ->
  (match c with
   | C_script -> []
   | C_music -> []
   | C_reminder -> W_unfilled :: []
   | C_desk -> []
   | C_guest -> []
   | C_other -> [])

(** val why : call -> value -> word list **)

let why c = function
| V_id -> []
| V_number -> []
| V_yes -> []
| V_reason r -> if tells c r then W_reason :: (asked c r) else []
| V_private -> []

(** val words : call -> value -> word list **)

let words c v =
  match c with
  | C_script -> W_script :: (W_revision :: (W_channel :: []))
  | C_music -> W_channel :: (W_start :: (W_stop :: (why c v)))
  | C_reminder -> W_channel :: (W_start :: (W_stop :: (why c v)))
  | C_desk -> W_channel :: (W_start :: (W_stop :: (why c v)))
  | C_guest -> W_channel :: []
  | C_other -> W_channel :: (W_start :: (W_stop :: (why c v)))

(** val fits : word -> value -> bool **)

let fits w = function
| V_id ->
  (match w with
   | W_script -> true
   | W_revision -> false
   | W_channel -> true
   | W_start -> false
   | W_stop -> false
   | W_reason -> false
   | W_unfilled -> false
   | W_panel -> false
   | W_requests -> false
   | W_story -> false)
| V_number ->
  (match w with
   | W_script -> false
   | W_revision -> true
   | W_channel -> false
   | W_start -> true
   | W_stop -> true
   | W_reason -> false
   | W_unfilled -> false
   | W_panel -> false
   | W_requests -> false
   | W_story -> false)
| V_yes ->
  (match w with
   | W_script -> false
   | W_revision -> false
   | W_channel -> false
   | W_start -> false
   | W_stop -> false
   | W_reason -> false
   | W_unfilled -> true
   | W_panel -> true
   | W_requests -> true
   | W_story -> true)
| V_reason _ ->
  (match w with
   | W_script -> false
   | W_revision -> false
   | W_channel -> false
   | W_start -> false
   | W_stop -> false
   | W_reason -> true
   | W_unfilled -> false
   | W_panel -> false
   | W_requests -> false
   | W_story -> false)
| V_private -> false

(** val said : call -> (word -> value) -> word list **)

let said c has =
  filter (fun w -> fits w (has w)) (words c (has W_reason))

type receipt =
| T_own
| T_other
| T_none

type status =
| S_kept
| S_refused
| S_another

type answer =
| A_no_line
| A_nothing
| A_said of status * receipt

type outcome =
| O_arrived
| O_taken_for_another
| O_refused
| O_unknown
| O_never_left

(** val learned : answer -> outcome **)

let learned = function
| A_no_line -> O_never_left
| A_nothing -> O_unknown
| A_said (s, t) ->
  (match s with
   | S_kept ->
     (match t with
      | T_own -> O_arrived
      | T_other -> O_taken_for_another
      | T_none -> O_unknown)
   | S_refused -> O_refused
   | S_another -> O_unknown)

(** val unsent_yet : bool -> outcome -> bool **)

let unsent_yet unsent = function
| O_arrived -> false
| O_taken_for_another -> false
| O_refused -> false
| O_unknown -> false
| O_never_left -> unsent

type instruction =
| Keep_waiting
| Send
| Omit_story

type release =
| Leave
| Original
| Without_story

(** val release_call : instruction -> bool -> bool -> bool -> release **)

let release_call action fresh story unsent =
  if fresh
  then (match action with
        | Keep_waiting -> Leave
        | Send -> Original
        | Omit_story -> if (&&) story unsent then Without_story else Original)
  else Leave

(** val batch :
    ('a1 -> string) -> 'a1 list -> string list -> int -> 'a1 list **)

let batch line =
  let rec batch0 ordered busy free =
    match ordered with
    | [] -> []
    | item :: rest ->
      ((fun z s n -> if n <= 0 then z () else s (n - 1))
         (fun _ -> [])
         (fun remaining ->
         if existsb ((=) (line item)) busy
         then batch0 rest busy free
         else item :: (batch0 rest ((line item) :: busy) remaining))
         free)
  in batch0

type dispatch =
| No_controller
| Reconsider
| Select_calls

(** val before_batch : bool -> bool -> bool -> dispatch **)

let before_batch connected pending live =
  if connected
  then if (&&) pending live then Reconsider else Select_calls
  else No_controller

(** val after_batch : bool -> bool -> bool -> bool **)

let after_batch pending committed same =
  if (&&) committed same then false else pending
