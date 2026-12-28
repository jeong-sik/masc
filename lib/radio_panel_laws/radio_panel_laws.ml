
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

(** val named : string option -> string -> bool **)

let named known name =
  match known with
  | Some it -> (=) it name
  | None -> false

(** val both_named : string option -> string option -> bool **)

let both_named a = function
| Some name -> named a name
| None -> false

(** val alike : string option -> string option -> bool **)

let alike a b =
  match a with
  | Some _ -> both_named a b
  | None -> negb (match b with
                  | Some _ -> true
                  | None -> false)

type sort =
| Voice
| Track
| Spot

type status =
| Queued
| Playing
| Finished
| Skipped
| Failed
| Cancelled

type piece = { pc_id : string; pc_channel : string; pc_sort : sort;
               pc_status : status; pc_panel : bool;
               pc_speaker : string option; pc_thread : string option;
               pc_programme : string option; pc_words : string option;
               pc_recorded : bool; pc_song : bool; pc_admitted : int;
               pc_created : int; pc_started : int option;
               pc_ends : int option; pc_order : int }

(** val queued : piece -> bool **)

let queued p =
  match p.pc_status with
  | Queued -> true
  | Playing -> false
  | Finished -> false
  | Skipped -> false
  | Failed -> false
  | Cancelled -> false

(** val finished : piece -> bool **)

let finished p =
  match p.pc_status with
  | Queued -> false
  | Playing -> false
  | Finished -> true
  | Skipped -> false
  | Failed -> false
  | Cancelled -> false

(** val cancelled : piece -> bool **)

let cancelled p =
  match p.pc_status with
  | Queued -> false
  | Playing -> false
  | Finished -> false
  | Skipped -> false
  | Failed -> false
  | Cancelled -> true

(** val on_air : piece -> bool **)

let on_air p =
  match p.pc_status with
  | Queued -> false
  | Playing -> true
  | Finished -> true
  | Skipped -> false
  | Failed -> false
  | Cancelled -> false

(** val dropped : piece -> bool **)

let dropped p =
  match p.pc_status with
  | Queued -> false
  | Playing -> false
  | Finished -> false
  | Skipped -> true
  | Failed -> true
  | Cancelled -> true

(** val began : piece -> bool **)

let began p =
  match p.pc_started with
  | Some _ -> true
  | None -> false

(** val voice : piece -> bool **)

let voice p =
  match p.pc_sort with
  | Voice -> true
  | Track -> false
  | Spot -> false

(** val reached : int -> int option -> bool **)

let reached now = function
| Some t -> (<=) t now
| None -> false

(** val too_old : int -> piece -> bool **)

let too_old oldest p =
  (&&) (queued p) ((<) p.pc_created oldest)

(** val expires : int -> piece -> piece option -> bool **)

let expires oldest p intro =
  (||) (too_old oldest p)
    ((&&) (queued p)
      (match intro with
       | Some line -> too_old oldest line
       | None -> false))

(** val never_played : int -> piece -> bool **)

let never_played oldest p =
  (&&) ((&&) (cancelled p) (negb (began p))) ((<) p.pc_created oldest)

type state =
| Open
| Answered
| Declined
| Withdrawn
| Expired

type ask = { ak_id : string; ak_channel : string; ak_thread : string;
             ak_host : string; ak_guest : string; ak_prompt : string;
             ak_turn : int; ak_question : string option;
             ak_reply : string option; ak_callout : string option;
             ak_state : state; ak_created : int; ak_updated : int }

type exchange = { ex_ask : ask; ex_question : piece option;
                  ex_reply : piece option }

(** val invites : piece -> (string * string) option **)

let invites p =
  match p.pc_speaker with
  | Some host ->
    (match p.pc_thread with
     | Some thread ->
       if (&&) (voice p) (negb p.pc_panel) then Some (host, thread) else None
     | None -> None)
  | None -> None

(** val later : int -> int -> int **)

let later a b =
  if (<=) a b then b else a

(** val highest : int list -> int **)

let rec highest = function
| [] -> 0
| turn :: rest -> later turn (highest rest)

(** val next_turn : int list -> int **)

let next_turn turns =
  Stdlib.Int.succ (highest turns)

(** val undecided : state -> bool **)

let undecided = function
| Open -> true
| Answered -> false
| Declined -> false
| Withdrawn -> false
| Expired -> false

(** val decides : state -> state -> bool **)

let decides to0 from =
  (&&) (undecided from) (negb (undecided to0))

(** val answered : state -> bool **)

let answered = function
| Open -> false
| Answered -> true
| Declined -> false
| Withdrawn -> false
| Expired -> false

(** val said_by : ask -> string -> piece -> bool **)

let said_by a who p =
  (&&)
    ((&&)
      ((&&) ((=) p.pc_channel a.ak_channel) (named p.pc_thread a.ak_thread))
      (named p.pc_speaker who))
    (voice p)

(** val question : exchange -> piece option **)

let question e =
  match e.ex_question with
  | Some p ->
    if (&&) (said_by e.ex_ask e.ex_ask.ak_host p) (negb p.pc_panel)
    then Some p
    else None
  | None -> None

(** val reply : exchange -> piece option **)

let reply e =
  match e.ex_reply with
  | Some p ->
    if (&&) (said_by e.ex_ask e.ex_ask.ak_guest p) p.pc_panel
    then Some p
    else None
  | None -> None

(** val usable : int -> exchange -> bool **)

let usable cutoff e =
  (&&) (undecided e.ex_ask.ak_state)
    (match question e with
     | Some q ->
       (||) (queued q)
         ((&&) ((&&) (on_air q) (began q))
           (negb (reached cutoff q.pc_started)))
     | None -> false)

(** val overdue : int -> exchange -> bool **)

let overdue cutoff e =
  (&&) (undecided e.ex_ask.ak_state)
    (match question e with
     | Some q -> (&&) (on_air q) (reached cutoff q.pc_started)
     | None -> false)

(** val reserves : int -> string -> bool -> bool -> exchange -> bool **)

let reserves cutoff programme introduces may_wait e =
  (&&) ((&&) (usable cutoff e) (negb introduces))
    (match question e with
     | Some q ->
       (&&) (named q.pc_programme programme) ((||) (negb (queued q)) may_wait)
     | None -> false)

(** val may_air : bool -> int -> exchange -> bool **)

let may_air starting oldest e =
  match e.ex_ask.ak_state with
  | Open -> false
  | Answered ->
    (match reply e with
     | Some _ ->
       (match question e with
        | Some q ->
          if queued q
          then (&&) (negb starting) ((<=) oldest q.pc_created)
          else (&&) (on_air q) (began q)
        | None -> false)
     | None -> false)
  | Declined -> false
  | Withdrawn -> false
  | Expired -> false

(** val breaks : int -> piece -> exchange -> bool **)

let breaks oldest line e =
  match e.ex_question with
  | Some q ->
    (&&)
      ((&&)
        ((&&)
          ((&&) ((=) e.ex_ask.ak_channel line.pc_channel)
            (named line.pc_thread e.ex_ask.ak_thread))
          ((<) q.pc_admitted line.pc_admitted))
        (alike q.pc_programme line.pc_programme))
      ((||)
        ((||) (dropped q)
          ((&&) (negb (began q))
            ((||) ((<) q.pc_created oldest)
              (negb
                (match e.ex_ask.ak_state with
                 | Open -> true
                 | Answered -> true
                 | Declined -> false
                 | Withdrawn -> false
                 | Expired -> false)))))
        (match e.ex_reply with
         | Some r ->
           (&&) ((<) r.pc_admitted line.pc_admitted)
             ((||) (dropped r) (too_old oldest r))
         | None -> false))
  | None -> false

(** val context_holds : int -> piece -> exchange list -> bool **)

let context_holds oldest line earlier =
  negb (existsb (breaks oldest line) earlier)

(** val stands : int -> piece -> bool **)

let stands oldest p =
  (&&) (negb (dropped p)) (negb (too_old oldest p))

(** val belongs : string -> string option -> piece -> bool **)

let belongs channel programme p =
  (&&) ((=) p.pc_channel channel) (both_named p.pc_programme programme)

(** val has_the_floor : string -> string -> exchange -> bool **)

let has_the_floor channel programme e =
  match e.ex_ask.ak_state with
  | Open -> false
  | Answered ->
    (match reply e with
     | Some r -> (&&) (belongs channel (Some programme) r) (on_air r)
     | None -> false)
  | Declined -> false
  | Withdrawn -> false
  | Expired -> false

(** val hands_back :
    int -> string -> string -> string option -> string option -> bool ->
    exchange -> bool **)

let hands_back now channel thread floor wanted talked_later e =
  (&&)
    ((&&)
      ((&&)
        ((&&)
          ((&&)
            ((&&) ((=) e.ex_ask.ak_channel channel)
              ((=) e.ex_ask.ak_thread thread))
            (both_named floor e.ex_ask.ak_reply))
          (match wanted with
           | Some id -> named e.ex_ask.ak_reply id
           | None -> true))
        (negb talked_later))
      (match e.ex_question with
       | Some q -> reached now q.pc_ends
       | None -> false))
    (match e.ex_reply with
     | Some r -> (&&) (finished r) (reached now r.pc_ends)
     | None -> false)

(** val follows : piece -> piece -> bool **)

let follows q r =
  match q.pc_started with
  | Some asked ->
    (match r.pc_started with
     | Some told ->
       (||) ((<) q.pc_order r.pc_order)
         ((&&) ((=) q.pc_order r.pc_order) ((<=) asked told))
     | None -> false)
  | None -> false

(** val heard : exchange -> (piece * piece) option **)

let heard e =
  match e.ex_ask.ak_state with
  | Open -> None
  | Answered ->
    (match question e with
     | Some q ->
       (match reply e with
        | Some r ->
          if (&&)
               ((&&) ((&&) (finished q) (finished r))
                 (alike q.pc_programme r.pc_programme))
               (follows q r)
          then Some (q, r)
          else None
        | None -> None)
     | None -> None)
  | Declined -> None
  | Withdrawn -> None
  | Expired -> None

(** val quotable : piece -> bool **)

let quotable p =
  (&&) p.pc_recorded (match p.pc_words with
                      | Some _ -> true
                      | None -> false)

(** val listed : string list -> piece -> bool **)

let listed ids p =
  existsb ((=) p.pc_id) ids

(** val quoted : string list -> exchange -> (piece * piece) option **)

let quoted told e =
  match heard e with
  | Some p ->
    let (q, r) = p in
    if (&&) ((&&) (quotable q) (quotable r))
         (negb ((&&) (listed told q) (listed told r)))
    then Some (q, r)
    else None
  | None -> None

type draft = { df_host : string; df_guest : string;
               df_prompt : string option; df_words : string;
               df_answer : string option; df_programme : string option;
               df_ask : string option; df_before : int option;
               df_told : string list }

(** val repeats : draft -> exchange -> bool **)

let repeats d e =
  (&&)
    ((&&)
      ((&&) ((=) e.ex_ask.ak_host d.df_host)
        ((=) e.ex_ask.ak_guest d.df_guest))
      (match d.df_before with
       | Some turn -> (<) e.ex_ask.ak_turn turn
       | None -> true))
    (match quoted d.df_told e with
     | Some p ->
       let (q, r) = p in
       (&&)
         ((&&) (both_named r.pc_programme q.pc_programme)
           ((||)
             ((||) (named d.df_prompt e.ex_ask.ak_prompt)
               (named q.pc_words d.df_words))
             (both_named r.pc_words d.df_answer)))
         (match d.df_ask with
          | Some id -> (=) e.ex_ask.ak_id id
          | None -> both_named q.pc_programme d.df_programme)
     | None -> false)

(** val said_before : draft -> exchange list -> exchange option **)

let said_before d conversation =
  find (repeats d) conversation

(** val ended_by : int -> int -> string -> string -> exchange -> bool **)

let ended_by now turn host programme e =
  (&&) ((&&) ((=) e.ex_ask.ak_host host) ((=) e.ex_ask.ak_turn turn))
    (match heard e with
     | Some p ->
       let (q, r) = p in
       (&&)
         ((&&) (named q.pc_programme programme)
           (named r.pc_programme programme))
         (reached now r.pc_ends)
     | None -> false)

(** val took_part : string -> exchange -> bool **)

let took_part invitation e =
  (||) ((=) e.ex_ask.ak_id invitation)
    (match e.ex_ask.ak_state with
     | Open -> false
     | Answered ->
       (match e.ex_reply with
        | Some r -> (&&) ((=) r.pc_channel e.ex_ask.ak_channel) (began r)
        | None -> false)
     | Declined -> false
     | Withdrawn -> false
     | Expired -> false)

(** val within : int -> int -> int option -> bool **)

let within from until = function
| Some t -> (&&) ((<=) from t) ((<=) t until)
| None -> false

(** val returns_after :
    int -> string -> piece -> piece -> string option -> ask -> bool **)

let returns_after since programme song intro thread a =
  (&&)
    ((&&)
      ((&&)
        ((&&)
          ((&&)
            ((&&)
              ((&&)
                ((&&)
                  ((&&)
                    ((&&)
                      ((&&)
                        ((&&)
                          ((&&)
                            ((&&)
                              ((&&)
                                (match song.pc_sort with
                                 | Voice -> false
                                 | Track -> song.pc_song
                                 | Spot -> false)
                                ((=) song.pc_channel a.ak_channel))
                              (on_air song))
                            (named song.pc_programme programme))
                          (named song.pc_speaker a.ak_host))
                        (voice intro))
                      (negb intro.pc_panel))
                    (finished intro))
                  ((=) intro.pc_channel song.pc_channel))
                (named intro.pc_programme programme))
              (named intro.pc_speaker a.ak_host))
            (alike intro.pc_thread song.pc_thread))
          (named thread a.ak_thread))
        (match intro.pc_started with
         | Some t -> (<=) since t
         | None -> false))
      (match song.pc_started with
       | Some t -> reached t intro.pc_ends
       | None -> false))
    (within since a.ak_created song.pc_started)

type decision =
| Accepts
| Passes

(** val ahead : string -> int -> int -> int option -> piece -> bool **)

let ahead programme oldest closed stopped q =
  (&&)
    ((&&)
      ((&&)
        ((&&) (named q.pc_programme programme) ((<=) oldest q.pc_created))
        (match stopped with
         | Some t -> (<) t q.pc_created
         | None -> true))
      (negb (began q)))
    ((<) closed q.pc_admitted)

(** val decided_early :
    string -> string -> int -> int -> int option -> exchange -> decision
    option **)

let decided_early host programme oldest closed stopped e =
  match question e with
  | Some q ->
    if (&&) ((=) e.ex_ask.ak_host host)
         (ahead programme oldest closed stopped q)
    then (match e.ex_ask.ak_state with
          | Open -> None
          | Answered ->
            (match reply e with
             | Some r ->
               if (&&) ((&&) (queued q) (queued r))
                    (named r.pc_programme programme)
               then Some Accepts
               else None
             | None -> None)
          | Declined ->
            if (||) (queued q) (cancelled q) then Some Passes else None
          | Withdrawn -> None
          | Expired -> None)
    else None
  | None -> None

type callout = { co_ask : ask; co_next_turn : bool; co_asked_since : 
                 bool; co_moved_on : bool }

(** val calls : string option -> int option -> callout -> bool **)

let calls host since c =
  (&&)
    ((&&)
      ((&&) (negb c.co_next_turn)
        (match c.co_ask.ak_state with
         | Open -> false
         | Answered ->
           (match c.co_ask.ak_callout with
            | Some _ -> true
            | None -> false)
         | Declined -> false
         | Withdrawn -> false
         | Expired -> false))
      (match host with
       | Some name -> (=) c.co_ask.ak_host name
       | None -> true))
    (match since with
     | Some t -> (<=) t c.co_ask.ak_updated
     | None -> true)

(** val called :
    string option -> int option -> callout list -> callout option **)

let called host since callouts =
  match find (calls host since) callouts with
  | Some c -> if (||) c.co_asked_since c.co_moved_on then None else Some c
  | None -> None

type letter = { lt_channel : string option; lt_thread : string option;
                lt_guest : string option; lt_host : string option }

(** val addressed : string -> letter -> ask -> bool **)

let addressed guest l a =
  (&&)
    ((&&)
      ((&&) ((&&) ((=) a.ak_guest guest) (named l.lt_guest guest))
        (named l.lt_host a.ak_host))
      (named l.lt_channel a.ak_channel))
    (named l.lt_thread a.ak_thread)

type duty =
| Regular
| Newsroom
| Relief

(** val duty_of : bool -> bool -> duty **)

let duty_of news = function
| true -> Relief
| false -> if news then Newsroom else Regular

(** val standalone : piece -> duty -> bool -> bool -> bool -> bool **)

let standalone p role intro response invitation =
  match role with
  | Regular -> (&&) (voice p) (negb ((||) ((||) intro response) invitation))
  | Newsroom -> false
  | Relief -> false

(** val survives : bool -> piece option -> bool **)

let survives same = function
| Some p -> (&&) same (negb (dropped p))
| None -> false

(** val latest_intact : exchange -> bool -> bool -> bool **)

let latest_intact e asked answered_here =
  let live =
    match e.ex_ask.ak_state with
    | Open -> true
    | Answered -> true
    | Declined -> true
    | Withdrawn -> false
    | Expired -> true
  in
  let response =
    match e.ex_ask.ak_reply with
    | Some _ -> survives answered_here (reply e)
    | None -> true
  in
  (&&) ((&&) live (survives asked (question e))) response

(** val since_close : int -> int -> int -> bool **)

let since_close first stopped closed =
  (&&) ((<) stopped first) ((<) closed first)

(** val continues : int -> int -> int -> exchange -> bool -> bool -> bool **)

let continues first stopped closed e asked answered_here =
  (&&) (since_close first stopped closed)
    (latest_intact e asked answered_here)

type outcome =
| Closed_turn of state
| At_cut
| Unlinked
| Playing_answer
| Interrupted_answer
| Not_aired

(** val shows_name : state -> bool **)

let shows_name = function
| Open -> true
| Answered -> true
| Declined -> true
| Withdrawn -> false
| Expired -> true

(** val spoken_reply : status option -> outcome **)

let spoken_reply = function
| Some s ->
  (match s with
   | Queued -> Not_aired
   | Playing -> Playing_answer
   | Finished -> Closed_turn Answered
   | Skipped -> Interrupted_answer
   | Failed -> Not_aired
   | Cancelled -> Not_aired)
| None -> Not_aired

(** val reported : state -> bool -> bool -> status option -> outcome **)

let reported s by_cut related spoken =
  if shows_name s
  then if (&&) (negb by_cut)
            (match spoken with
             | Some _ -> false
             | None -> true)
       then At_cut
       else if related
            then if answered s then spoken_reply spoken else Closed_turn s
            else Unlinked
  else Closed_turn Withdrawn

(** val missed_turn : outcome -> bool **)

let missed_turn = function
| Closed_turn how ->
  (match how with
   | Open -> false
   | Answered -> false
   | Declined -> true
   | Withdrawn -> false
   | Expired -> true)
| At_cut -> false
| Unlinked -> false
| Playing_answer -> false
| Interrupted_answer -> false
| Not_aired -> false

(** val shows_answer : outcome -> bool **)

let shows_answer = function
| Closed_turn how ->
  (match how with
   | Open -> false
   | Answered -> true
   | Declined -> false
   | Withdrawn -> false
   | Expired -> false)
| At_cut -> false
| Unlinked -> false
| Playing_answer -> false
| Interrupted_answer -> false
| Not_aired -> false

(** val recorded_words : piece -> bool **)

let recorded_words p =
  (&&) p.pc_recorded (match p.pc_words with
                      | Some _ -> true
                      | None -> false)

(** val on_record : piece -> bool **)

let on_record p =
  (&&) (recorded_words p)
    (match p.pc_status with
     | Queued -> false
     | Playing -> began p
     | Finished -> began p
     | Skipped -> began p
     | Failed -> false
     | Cancelled -> false)

(** val mention : bool -> bool -> bool -> bool -> bool **)

let mention asked replied returned decision0 =
  (||) ((||) ((||) asked replied) returned) decision0

(** val follows_question : piece -> piece -> int -> int -> bool **)

let follows_question q r asked heard_at =
  (||) ((<) q.pc_order r.pc_order)
    ((&&) ((=) q.pc_order r.pc_order) ((<=) asked heard_at))

(** val in_assignment : (int * int) option -> int -> int -> int -> bool **)

let in_assignment range first at_time seq =
  match range with
  | Some p ->
    let (lower, upper) = p in
    (&&) ((<=) seq upper) ((||) ((<) at_time first) ((<) lower seq))
  | None -> true

(** val response_within :
    string -> int -> int -> (int * int) option -> piece -> piece -> int ->
    int -> bool **)

let response_within key first past range q r asked at_time =
  (&&)
    ((&&)
      ((&&) ((&&) (on_record r) (named r.pc_programme key))
        ((<) at_time past))
      (follows_question q r asked at_time))
    (in_assignment range first at_time r.pc_order)

type playback =
| No_recording
| Queued_answer
| Started_answer of piece

(** val on_programme : string option -> piece -> bool **)

let on_programme key p =
  match key with
  | Some id -> named p.pc_programme id
  | None -> true

(** val during : int -> int -> int -> bool **)

let during first past at_time =
  (&&) ((<=) first at_time) ((<) at_time past)

(** val playback_of :
    string option -> int -> int -> piece -> int -> exchange -> playback **)

let playback_of key first past q asked e =
  if answered e.ex_ask.ak_state
  then (match reply e with
        | Some r ->
          if on_programme key r
          then (match r.pc_started with
                | Some at_time ->
                  if (&&) ((&&) (on_record r) ((<) at_time past))
                       (follows_question q r asked at_time)
                  then Started_answer r
                  else No_recording
                | None ->
                  if (&&) ((&&) (queued r) (recorded_words r))
                       (during first past r.pc_created)
                  then Queued_answer
                  else No_recording)
          else No_recording
        | None -> No_recording)
  else No_recording

(** val arrives_here : int -> playback -> bool **)

let arrives_here first = function
| No_recording -> false
| Queued_answer -> false
| Started_answer r ->
  (match r.pc_started with
   | Some stamp -> (<=) first stamp
   | None -> false)

(** val declined_here : int -> int -> ask -> bool **)

let declined_here first past a =
  match a.ak_state with
  | Open -> false
  | Answered -> false
  | Declined -> during first past a.ak_updated
  | Withdrawn -> false
  | Expired -> during first past a.ak_updated

(** val recap_turn :
    string option -> int -> int -> exchange -> (piece * playback) option **)

let recap_turn key first past e =
  match question e with
  | Some q ->
    (match q.pc_started with
     | Some asked ->
       let a = playback_of key first past q asked e in
       let carried =
         match key with
         | Some _ ->
           (||) (arrives_here first a) (declined_here first past e.ex_ask)
         | None -> false
       in
       if (&&)
            ((&&) ((&&) (on_programme key q) (on_record q)) ((<) asked past))
            ((||) ((<=) first asked) carried)
       then Some (q, a)
       else None
     | None -> None)
  | None -> None

(** val resume_from : int -> piece -> piece -> bool **)

let resume_from stopped q r =
  (&&) ((&&) ((<) stopped q.pc_admitted) (on_air q)) (on_air r)

(** val asked_here : string -> int -> int -> int -> exchange -> bool **)

let asked_here programme first past closed e =
  match recap_turn (Some programme) first past e with
  | Some p ->
    let (q, _) = p in
    (&&) ((<) closed q.pc_admitted)
      (match q.pc_started with
       | Some at_time -> (<=) first at_time
       | None -> false)
  | None -> false

(** val heard_now : string -> int -> ask -> exchange -> bool **)

let heard_now programme now wanted e =
  (&&)
    ((&&)
      ((&&) ((=) e.ex_ask.ak_id wanted.ak_id)
        (both_named e.ex_ask.ak_reply wanted.ak_reply))
      (ended_by now wanted.ak_turn wanted.ak_host programme e))
    (match question e with
     | Some q -> (&&) (reached now q.pc_started) (reached now q.pc_ends)
     | None -> false)

(** val last_question :
    string -> int -> int -> int -> string option -> exchange list -> exchange
    option **)

let last_question programme first past closed topic newest =
  match topic with
  | Some thread ->
    find (fun e ->
      (&&) ((=) e.ex_ask.ak_thread thread)
        (asked_here programme first past closed e))
      newest
  | None -> find (asked_here programme first past closed) newest

(** val latest_answer :
    string -> int -> int -> int -> int -> ask -> exchange list -> bool **)

let latest_answer programme first past closed now wanted newest =
  match last_question programme first past closed None newest with
  | Some e -> heard_now programme now wanted e
  | None -> false

(** val reads_return : bool -> bool -> bool -> bool **)

let reads_return current own available =
  (&&) ((&&) current own) available

(** val before_question :
    string -> string list -> string list -> string list option **)

let rec before_question target seen = function
| [] -> None
| id :: rest ->
  if (=) id target
  then Some seen
  else before_question target (id :: seen) rest

(** val preview_for : string option -> exchange -> bool **)

let preview_for guest e =
  (&&) ((&&) (named guest e.ex_ask.ak_guest) (undecided e.ex_ask.ak_state))
    (match question e with
     | Some q ->
       (&&) ((&&) (named e.ex_ask.ak_question q.pc_id) (queued q))
         (negb (began q))
     | None -> false)

(** val own_turn : ask -> ask -> bool **)

let own_turn current earlier =
  (&&)
    ((&&)
      ((&&)
        ((&&)
          ((&&) ((=) earlier.ak_channel current.ak_channel)
            ((=) earlier.ak_thread current.ak_thread))
          ((=) earlier.ak_host current.ak_host))
        ((=) earlier.ak_guest current.ak_guest))
      ((<) earlier.ak_turn current.ak_turn))
    (answered earlier.ak_state)

type preview =
| Omit
| Only_answer
| Both_lines

(** val prepared_lines :
    ask -> string option -> exchange -> bool -> bool -> preview **)

let prepared_lines current programme e question_ready answer_ready =
  if (&&) (own_turn current e.ex_ask) answer_ready
  then (match question e with
        | Some q ->
          (match reply e with
           | Some r ->
             if (&&)
                  ((&&)
                    ((&&)
                      ((&&)
                        ((&&) (named e.ex_ask.ak_question q.pc_id)
                          (named e.ex_ask.ak_reply r.pc_id))
                        (both_named q.pc_programme programme))
                      (both_named r.pc_programme programme))
                    (queued r))
                  (negb (began r))
             then if began q
                  then if on_air q then Only_answer else Omit
                  else if (&&) (queued q) question_ready
                       then Both_lines
                       else Omit
             else Omit
           | None -> Omit)
        | None -> Omit)
  else Omit

(** val heard_by :
    string -> string -> int -> exchange -> (piece * piece) option **)

let heard_by programme host now e =
  if (&&) ((=) e.ex_ask.ak_host host) (heard_now programme now e.ex_ask e)
  then quoted [] e
  else None

(** val opens_for : ask -> exchange -> bool **)

let opens_for latest e =
  (&&)
    ((&&) ((<) (Stdlib.Int.succ 0) latest.ak_turn)
      ((=) e.ex_ask.ak_turn (Stdlib.Int.succ 0)))
    ((=) e.ex_ask.ak_thread latest.ak_thread)

type retraction =
| Keep_turn
| End_question
| Erase_answer

(** val retract : bool -> bool -> bool -> state -> retraction **)

let retract operator host guest = function
| Open -> if (||) ((||) operator host) guest then End_question else Keep_turn
| Answered -> if (||) operator guest then Erase_answer else Keep_turn
| Declined -> Keep_turn
| Withdrawn -> Keep_turn
| Expired -> Keep_turn

(** val cancel_question : piece -> bool **)

let cancel_question p =
  (&&) (queued p) (negb (began p))

(** val retire_answer : status -> status option **)

let retire_answer = function
| Queued -> Some Cancelled
| Playing -> Some Skipped
| Finished -> None
| Skipped -> None
| Failed -> None
| Cancelled -> None

(** val consent_for : bool -> bool -> bool -> bool -> bool **)

let consent_for accept consent words extras =
  if accept
  then (&&) consent words
  else negb ((||) ((||) consent words) extras)

type guest_path =
| Reject_reply
| File_reply
| Record_reply

(** val guest_route : bool -> bool -> bool -> guest_path **)

let guest_route review preparing submit =
  if review
  then if (&&) preparing submit then File_reply else Reject_reply
  else if submit then Reject_reply else Record_reply

(** val guest_options :
    bool -> bool -> bool -> bool -> bool -> bool -> bool **)

let guest_options invited aside mixer share note submit =
  (&&)
    ((&&) ((||) invited (negb ((||) ((||) aside share) note)))
      ((||) (negb aside) mixer)) ((||) (negb note) submit)

(** val shared_reply : bool -> bool -> bool **)

let shared_reply preparing share =
  (&&) preparing share
