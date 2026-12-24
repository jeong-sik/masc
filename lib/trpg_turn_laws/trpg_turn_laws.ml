
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
  (** val eqb : int -> int -> bool **)

  let rec eqb n m =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ ->
      (fun z s n -> if n <= 0 then z () else s (n - 1))
        (fun _ -> true)
        (fun _ -> false)
        m)
      (fun n' ->
      (fun z s n -> if n <= 0 then z () else s (n - 1))
        (fun _ -> false)
        (fun m' -> eqb n' m')
        m)
      n

  (** val leb : int -> int -> bool **)

  let rec leb n m =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> true)
      (fun n' ->
      (fun z s n -> if n <= 0 then z () else s (n - 1))
        (fun _ -> false)
        (fun m' -> leb n' m')
        m)
      n

  (** val ltb : int -> int -> bool **)

  let ltb n m =
    leb (Stdlib.Int.succ n) m
 end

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

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

type 'seat member = { who : 'seat; operators : bool; down : bool }

type telling =
| Nothing_asked
| The_host_tells
| Told_badly
| The_operator_decides

type ('seat, 'decision) table = { round : int; choices : int;
                                  party : 'seat member list; whole : 
                                  bool; declared : 'seat list; closed : 
                                  bool; counted : int; next : telling;
                                  question : bool;
                                  decided : 'decision option;
                                  end_told : bool; ended : bool }

type refusal =
| Over
| Not_over
| No_scene
| Another_round
| Round_closed
| No_such_choice
| Not_at_the_table
| At_the_table_already
| Answers_its_question
| The_operator_has_a_seat
| Is_down
| Has_declared
| Says_nothing
| Next_is_asked
| The_operator_owes
| Answer_first
| Nothing_is_asked
| Nothing_was_refused
| Only_the_operator_holds_back
| Another_end

type turn =
| Takes of bool
| Refuses of refusal

type line =
| Sits_down
| Declares
| Closes_the_round
| Asks_next
| Asks_the_operator
| Answers_the_question
| Tells_the_scene
| Tells_the_end
| Refuses_the_telling
| Asks_the_decision
| Answers_the_decision
| Ends

type answer =
| Write of line list
| Refused of refusal

type taken =
| Takes_choice of int
| Holds_back of bool * bool

type ('seat, 'decision) event =
| Next_asked of int * ('seat -> bool) * 'decision option
| Scene_told of int * int
| End_told of int
| Telling_refused
| Decision_asked
| Decision_answered
| Declared of int * 'seat * int option
| Operator_asked
| Operator_answered
| Closed_by_hand_or_all
| Joined of 'seat member
| Ended of 'decision option
| Plays_nothing

type ('seat, 'decision) reading =
| Reads of ('seat, 'decision) table
| Misread of refusal

(** val over : ('a1, 'a2) table -> bool **)

let over t =
  match t.decided with
  | Some _ -> true
  | None -> t.ended

(** val has_declared :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> bool **)

let has_declared same t s =
  existsb (same s) t.declared

(** val member_of :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> 'a1 member option **)

let member_of same t s =
  find (fun m -> same s m.who) t.party

(** val owes :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 member -> bool **)

let owes same t m =
  (&&) (negb m.down) (negb (has_declared same t m.who))

(** val seat_turn :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> turn **)

let seat_turn same t s =
  match member_of same t s with
  | Some m ->
    if m.operators
    then Refuses Answers_its_question
    else if m.down
         then Refuses Is_down
         else if has_declared same t s
              then Refuses Has_declared
              else Takes false
  | None -> if t.whole then Refuses Not_at_the_table else Takes true

(** val turn_of : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> turn **)

let turn_of same t s =
  if over t
  then Refuses Over
  else ((fun z s n -> if n <= 0 then z () else s (n - 1))
          (fun _ -> Refuses No_scene)
          (fun _ ->
          if t.closed then Refuses Round_closed else seat_turn same t s)
          t.round)

(** val offered : ('a1, 'a2) table -> int -> bool **)

let offered t choice =
  (&&) (Nat.leb (Stdlib.Int.succ 0) choice) (Nat.leb choice t.choices)

(** val declare :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> int -> int -> turn **)

let declare same t s named choice =
  if over t
  then Refuses Over
  else ((fun z s n -> if n <= 0 then z () else s (n - 1))
          (fun _ -> Refuses No_scene)
          (fun _ ->
          if Nat.eqb named t.round
          then if t.closed
               then Refuses Round_closed
               else if offered t choice
                    then seat_turn same t s
                    else Refuses No_such_choice
          else Refuses Another_round)
          t.round)

(** val waiting : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 list **)

let waiting same t =
  if over t
  then []
  else ((fun z s n -> if n <= 0 then z () else s (n - 1))
          (fun _ -> [])
          (fun _ ->
          match t.next with
          | Nothing_asked ->
            map (fun m -> m.who)
              (filter (fun m ->
                (&&) (owes same t m) ((||) (negb t.closed) m.operators))
                t.party)
          | The_host_tells -> []
          | Told_badly -> []
          | The_operator_decides -> [])
          t.round)

(** val operator_up : ('a1, 'a2) table -> 'a1 member option **)

let operator_up t =
  find (fun m -> (&&) m.operators (negb m.down)) t.party

(** val joined : ('a1, 'a2) table -> 'a1 member -> ('a1, 'a2) table **)

let joined t one =
  { round = t.round; choices = t.choices; party = (app t.party (one :: []));
    whole = t.whole; declared = t.declared; closed = t.closed; counted =
    t.counted; next = t.next; question = t.question; decided = t.decided;
    end_told = t.end_told; ended = t.ended }

(** val marked : ('a1, 'a2) table -> 'a1 -> ('a1, 'a2) table **)

let marked t s =
  { round = t.round; choices = t.choices; party = t.party; whole = t.whole;
    declared = (s :: t.declared); closed = t.closed; counted = t.counted;
    next = t.next; question = t.question; decided = t.decided; end_told =
    t.end_told; ended = t.ended }

(** val shut : ('a1, 'a2) table -> ('a1, 'a2) table **)

let shut t =
  { round = t.round; choices = t.choices; party = t.party; whole = t.whole;
    declared = t.declared; closed = true; counted = t.counted; next = t.next;
    question = t.question; decided = t.decided; end_told = t.end_told;
    ended = t.ended }

(** val with_next : ('a1, 'a2) table -> telling -> ('a1, 'a2) table **)

let with_next t now =
  { round = t.round; choices = t.choices; party = t.party; whole = t.whole;
    declared = t.declared; closed = t.closed; counted = t.counted; next =
    now; question = t.question; decided = t.decided; end_told = t.end_told;
    ended = t.ended }

(** val with_question : ('a1, 'a2) table -> bool -> ('a1, 'a2) table **)

let with_question t asked =
  { round = t.round; choices = t.choices; party = t.party; whole = t.whole;
    declared = t.declared; closed = t.closed; counted = t.counted; next =
    t.next; question = asked; decided = t.decided; end_told = t.end_told;
    ended = t.ended }

(** val falls : ('a1 -> bool) -> 'a1 member -> 'a1 member **)

let falls fallen m =
  { who = m.who; operators = m.operators; down =
    ((||) m.down (fallen m.who)) }

(** val counts : ('a1, 'a2) table -> int -> bool **)

let counts t target =
  (&&)
    ((&&) (Nat.leb (Stdlib.Int.succ 0) t.round)
      (Nat.eqb target (Stdlib.Int.succ t.round)))
    (Nat.ltb t.counted t.round)

(** val settled :
    ('a1, 'a2) table -> ('a1 -> bool) -> 'a2 option -> ('a1, 'a2) table **)

let settled t fallen comes_to =
  { round = t.round; choices = t.choices; party =
    (map (falls fallen) t.party); whole = t.whole; declared = t.declared;
    closed = t.closed; counted = t.round; next = t.next; question =
    t.question; decided = comes_to; end_told = t.end_told; ended = t.ended }

(** val round_done : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> bool **)

let round_done same t =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> false)
    (fun _ ->
    if t.closed
    then forallb (fun m -> negb ((&&) m.operators (owes same t m))) t.party
    else (&&) t.whole (forallb (fun m -> negb (owes same t m)) t.party))
    t.round

(** val goes_on : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> line list **)

let goes_on same t =
  if round_done same t
  then if t.closed
       then Asks_next :: []
       else Closes_the_round :: (Asks_next :: [])
  else []

(** val declaring :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> int -> int -> bool ->
    answer **)

let declaring same t s named choice says =
  match declare same t s named choice with
  | Takes sits ->
    if says
    then Write
           (app (if sits then Sits_down :: [] else [])
             (Declares :: (goes_on same
                            (marked
                              (if sits
                               then joined t { who = s; operators = false;
                                      down = false }
                               else t)
                              s))))
    else Refused Says_nothing
  | Refuses why -> Refused why

(** val operator_takes : ('a1, 'a2) table -> bool -> int option -> taken **)

let operator_takes t says = function
| Some choice ->
  if offered t choice
  then if says then Takes_choice choice else Holds_back (false, true)
  else Holds_back (says, false)
| None -> Holds_back (says, false)

(** val operator_declaring :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> ('a1 * line list) option **)

let operator_declaring same t =
  if t.question
  then (match operator_up t with
        | Some m ->
          Some (m.who,
            (Answers_the_question :: (Declares :: (goes_on same
                                                    (marked t m.who)))))
        | None -> None)
  else None

(** val closing :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> int -> answer **)

let closing same t named =
  if over t
  then Refused Over
  else ((fun z s n -> if n <= 0 then z () else s (n - 1))
          (fun _ -> Refused No_scene)
          (fun _ ->
          if Nat.eqb named t.round
          then (match t.next with
                | Nothing_asked ->
                  if t.closed
                  then Refused The_operator_owes
                  else Write
                         (Closes_the_round :: (if round_done same (shut t)
                                               then Asks_next :: []
                                               else []))
                | The_host_tells -> Refused Next_is_asked
                | Told_badly -> Refused Next_is_asked
                | The_operator_decides -> Refused Next_is_asked)
          else Refused Another_round)
          t.round)

(** val sitting :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> bool -> answer **)

let sitting same t s says =
  if over t
  then Refused Over
  else if existsb (fun m -> m.operators) t.party
       then Refused The_operator_has_a_seat
       else if says
            then (match member_of same t s with
                  | Some _ -> Refused At_the_table_already
                  | None ->
                    ((fun z s n -> if n <= 0 then z () else s (n - 1))
                       (fun _ -> Write (Sits_down :: []))
                       (fun _ ->
                       match t.next with
                       | Nothing_asked ->
                         Write (Sits_down :: (Asks_the_operator :: []))
                       | The_host_tells -> Write (Sits_down :: [])
                       | Told_badly -> Write (Sits_down :: [])
                       | The_operator_decides -> Write (Sits_down :: []))
                       t.round))
            else Refused Says_nothing

(** val telling_told : ('a1, 'a2) table -> answer **)

let telling_told t =
  match t.next with
  | Nothing_asked -> Refused Nothing_is_asked
  | The_host_tells ->
    (match t.decided with
     | Some _ -> Write (Tells_the_end :: (Ends :: []))
     | None ->
       Write
         (Tells_the_scene :: (match operator_up t with
                              | Some _ -> Asks_the_operator :: []
                              | None -> [])))
  | Told_badly -> Refused Nothing_is_asked
  | The_operator_decides -> Refused Nothing_is_asked

(** val telling_failed : ('a1, 'a2) table -> answer **)

let telling_failed t =
  match t.next with
  | Nothing_asked -> Refused Nothing_is_asked
  | The_host_tells -> Write (Refuses_the_telling :: (Asks_the_decision :: []))
  | Told_badly -> Refused Nothing_is_asked
  | The_operator_decides -> Refused Nothing_is_asked

(** val deciding : ('a1, 'a2) table -> bool -> answer **)

let deciding t again =
  match t.next with
  | Nothing_asked -> Refused Nothing_is_asked
  | The_host_tells -> Refused Nothing_is_asked
  | Told_badly -> Refused Nothing_is_asked
  | The_operator_decides ->
    Write
      (Answers_the_decision :: ((if again then Asks_next else Ends) :: []))

(** val ending : ('a1, 'a2) table -> answer **)

let ending t =
  if t.ended
  then Refused Over
  else (match t.next with
        | Nothing_asked ->
          if t.question then Refused Answer_first else Write (Ends :: [])
        | The_host_tells ->
          if t.question then Refused Answer_first else Write (Ends :: [])
        | Told_badly ->
          if t.question then Refused Answer_first else Write (Ends :: [])
        | The_operator_decides -> Refused Answer_first)

(** val asks : line -> bool **)

let asks = function
| Sits_down -> false
| Declares -> false
| Closes_the_round -> false
| Asks_next -> true
| Asks_the_operator -> false
| Answers_the_question -> false
| Tells_the_scene -> false
| Tells_the_end -> false
| Refuses_the_telling -> false
| Asks_the_decision -> false
| Answers_the_decision -> false
| Ends -> false

(** val when_measured : bool -> line list -> line list **)

let when_measured fits lines =
  if fits
  then lines
  else if existsb asks lines then app lines (Ends :: []) else lines

(** val opened : 'a1 member list -> ('a1, 'a2) table **)

let opened sitting_down =
  { round = 0; choices = 0; party = sitting_down; whole =
    (match sitting_down with
     | [] -> false
     | _ :: _ -> true);
    declared = []; closed = false; counted = 0; next = Nothing_asked;
    question = false; decided = None; end_told = false; ended = false }

(** val read_declaration :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> int option -> ('a1,
    'a2) reading **)

let read_declaration same t s choice =
  match member_of same t s with
  | Some m ->
    if m.down
    then Misread Is_down
    else if has_declared same t s
         then Misread Has_declared
         else (match choice with
               | Some number ->
                 if offered t number
                 then Reads (marked t s)
                 else Misread No_such_choice
               | None ->
                 if m.operators
                 then Reads (marked t s)
                 else Misread Only_the_operator_holds_back)
  | None -> Misread Not_at_the_table

(** val finished : ('a1, 'a2) table -> ('a1, 'a2) table **)

let finished t =
  { round = t.round; choices = t.choices; party = t.party; whole = t.whole;
    declared = t.declared; closed = t.closed; counted = t.counted; next =
    Nothing_asked; question = false; decided = t.decided; end_told =
    t.end_told; ended = true }

(** val read :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) table -> ('a1,
    'a2) event -> ('a1, 'a2) reading **)

let read same same_end t one =
  if t.ended
  then Misread Over
  else (match one with
        | Next_asked (target, fallen, comes_to) ->
          Reads
            (with_next
              (if counts t target then settled t fallen comes_to else t)
              The_host_tells)
        | Scene_told (number, offers) ->
          (match t.decided with
           | Some _ -> Misread Over
           | None ->
             if Nat.eqb number (Stdlib.Int.succ t.round)
             then if Nat.leb (Stdlib.Int.succ 0) offers
                  then Reads { round = number; choices = offers; party =
                         t.party; whole = t.whole; declared = []; closed =
                         false; counted = t.counted; next = Nothing_asked;
                         question = t.question; decided = None; end_told =
                         t.end_told; ended = false }
                  else Misread No_such_choice
             else Misread Another_round)
        | End_told number ->
          (match t.decided with
           | Some _ ->
             if t.end_told
             then Misread Over
             else if Nat.eqb number (Stdlib.Int.succ t.round)
                  then Reads { round = t.round; choices = t.choices; party =
                         t.party; whole = t.whole; declared = t.declared;
                         closed = t.closed; counted = t.counted; next =
                         Nothing_asked; question = t.question; decided =
                         t.decided; end_told = true; ended = false }
                  else Misread Another_round
           | None -> Misread Not_over)
        | Telling_refused -> Reads (with_next t Told_badly)
        | Decision_asked ->
          (match t.next with
           | Nothing_asked -> Misread Nothing_was_refused
           | The_host_tells -> Misread Nothing_was_refused
           | Told_badly -> Reads (with_next t The_operator_decides)
           | The_operator_decides -> Misread Nothing_was_refused)
        | Decision_answered ->
          (match t.next with
           | Nothing_asked -> Misread Nothing_is_asked
           | The_host_tells -> Misread Nothing_is_asked
           | Told_badly -> Misread Nothing_is_asked
           | The_operator_decides -> Reads (with_next t Told_badly))
        | Declared (number, s, choice) ->
          (match t.decided with
           | Some _ -> Misread Over
           | None ->
             ((fun z s n -> if n <= 0 then z () else s (n - 1))
                (fun _ -> Misread No_scene)
                (fun _ ->
                if Nat.eqb number t.round
                then read_declaration same t s choice
                else Misread Another_round)
                t.round))
        | Operator_asked -> Reads (with_question t true)
        | Operator_answered -> Reads (with_question t false)
        | Closed_by_hand_or_all ->
          (match t.decided with
           | Some _ -> Misread Over
           | None -> Reads (shut t))
        | Joined m ->
          (match t.decided with
           | Some _ -> Misread Over
           | None -> Reads (joined t m))
        | Ended how ->
          (match t.decided with
           | Some truly ->
             (match how with
              | Some claimed ->
                if same_end truly claimed
                then Reads (finished t)
                else Misread Another_end
              | None -> Misread Another_end)
           | None ->
             (match how with
              | Some _ -> Misread Another_end
              | None -> Reads (finished t)))
        | Plays_nothing -> Reads t)

(** val open_story : ('a1, 'a2) table -> 'a3 option -> 'a3 option **)

let open_story t last =
  match t.next with
  | Nothing_asked -> None
  | The_host_tells -> last
  | Told_badly -> None
  | The_operator_decides -> None

(** val open_decision : ('a1, 'a2) table -> 'a3 option -> 'a3 option **)

let open_decision t last =
  match t.next with
  | Nothing_asked -> None
  | The_host_tells -> None
  | Told_badly -> None
  | The_operator_decides -> last

(** val open_question : ('a1, 'a2) table -> 'a3 option -> 'a3 option **)

let open_question t last =
  if t.question then last else None

(** val may_stop : ('a1, 'a2) table -> bool **)

let may_stop t =
  (||) (negb t.end_told) t.ended
