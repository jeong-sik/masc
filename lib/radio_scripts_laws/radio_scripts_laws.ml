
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

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

type state =
| In_review
| Sent_back
| Queued
| Cancelled

type decision =
| Approve
| Revise
| Reselect

type script = { sc_id : string; sc_author : string; sc_programme : string;
                sc_state : state; sc_revision : int;
                sc_decision : decision option }

(** val outstanding : script -> bool **)

let outstanding s =
  match s.sc_state with
  | In_review -> true
  | Sent_back -> true
  | Queued -> false
  | Cancelled -> false

(** val unjudged : script -> bool **)

let unjudged s =
  match s.sc_state with
  | In_review -> false
  | Sent_back -> (match s.sc_decision with
                  | Some _ -> false
                  | None -> true)
  | Queued -> false
  | Cancelled -> false

(** val keeps_place : script -> bool **)

let keeps_place s =
  (&&) (outstanding s) (negb (unjudged s))

(** val accepts : decision -> bool **)

let accepts = function
| Approve -> true
| Revise -> false
| Reselect -> false

(** val accepted : script -> bool **)

let accepted s =
  match s.sc_decision with
  | Some d -> accepts d
  | None -> false

(** val to_record : script -> bool **)

let to_record s =
  match s.sc_state with
  | In_review -> accepted s
  | Sent_back -> false
  | Queued -> false
  | Cancelled -> false

(** val moved : state -> script -> script **)

let moved to0 s =
  { sc_id = s.sc_id; sc_author = s.sc_author; sc_programme = s.sc_programme;
    sc_state = to0; sc_revision = s.sc_revision; sc_decision = s.sc_decision }

(** val after : decision -> state **)

let after = function
| Approve -> In_review
| Revise -> Sent_back
| Reselect -> Sent_back

(** val decided : decision -> script -> script option **)

let decided d s =
  match s.sc_state with
  | In_review ->
    Some { sc_id = s.sc_id; sc_author = s.sc_author; sc_programme =
      s.sc_programme; sc_state = (after d); sc_revision = s.sc_revision;
      sc_decision = (Some d) }
  | Sent_back -> None
  | Queued -> None
  | Cancelled -> None

(** val other_song_possible : bool -> bool -> bool **)

let other_song_possible song request =
  (&&) song (negb request)

(** val revised : script -> script option **)

let revised s =
  match s.sc_state with
  | In_review -> None
  | Sent_back ->
    Some { sc_id = s.sc_id; sc_author = s.sc_author; sc_programme =
      s.sc_programme; sc_state = In_review; sc_revision = (Stdlib.Int.succ
      s.sc_revision); sc_decision = None }
  | Queued -> None
  | Cancelled -> None

(** val decides_anew : bool -> script -> bool **)

let decides_anew said s =
  (||) said (negb (to_record s))

(** val queued : script -> script option **)

let queued s =
  if to_record s then Some (moved Queued s) else None

(** val withdrawn : bool -> script -> script option **)

let withdrawn heard s =
  match s.sc_state with
  | In_review -> Some (moved Cancelled s)
  | Sent_back -> Some (moved Cancelled s)
  | Queued -> if heard then None else Some (moved Cancelled s)
  | Cancelled -> None

(** val independent : string -> string option -> string -> bool **)

let independent author writer actor =
  (&&) (negb ((=) actor author))
    (match writer with
     | Some w -> negb ((=) actor w)
     | None -> true)

(** val may_decide :
    string -> string option -> string option -> string -> string -> bool **)

let may_decide author writer invited actor event =
  (&&) (independent author writer actor)
    (match invited with
     | Some e -> (=) e event
     | None -> false)

(** val waits_in : string -> script -> bool **)

let waits_in programme s =
  (&&) (keeps_place s) ((=) s.sc_programme programme)

(** val head : string -> script list -> script option **)

let head programme scripts =
  find (waits_in programme) scripts

(** val at_the_head : script list -> script -> bool **)

let at_the_head scripts s =
  match head s.sc_programme scripts with
  | Some first -> (=) first.sc_id s.sc_id
  | None -> false

(** val for_the_editor : script list -> script -> bool **)

let for_the_editor scripts s =
  match s.sc_state with
  | In_review -> (&&) (negb (accepted s)) (at_the_head scripts s)
  | Sent_back -> false
  | Queued -> false
  | Cancelled -> false

(** val brings : bool -> string -> int -> script -> bool **)

let brings back actor revision s =
  (&&) ((&&) ((=) s.sc_author actor) ((=) s.sc_revision revision))
    (match s.sc_state with
     | In_review -> false
     | Sent_back -> back
     | Queued -> negb back
     | Cancelled -> false)

type delivery =
| Sending
| Arrived
| Undeliverable
| Called_back

type posted = { po_called_back : bool; po_stopped : bool; po_arrived : 
                bool; po_next : int }

(** val delivery_of : posted -> delivery **)

let delivery_of p =
  if p.po_called_back
  then Called_back
  else if p.po_stopped
       then Undeliverable
       else if p.po_arrived then Arrived else Sending

(** val can_help : int -> posted -> bool **)

let can_help until p =
  match delivery_of p with
  | Sending -> (<) p.po_next until
  | Arrived -> true
  | Undeliverable -> false
  | Called_back -> false

(** val may_be_replaced : delivery -> bool **)

let may_be_replaced = function
| Sending -> false
| Arrived -> true
| Undeliverable -> true
| Called_back -> false

type place = { pl_words : bool; pl_song : bool option }

(** val song_waits : place -> bool **)

let song_waits p =
  match p.pl_song with
  | Some waits -> waits
  | None -> false

(** val keeps_song : script -> place -> bool **)

let keeps_song s p =
  (||) (outstanding s) (song_waits p)

(** val keeps_request : script -> place -> bool **)

let keeps_request s p =
  (||) (outstanding s)
    (match p.pl_song with
     | Some waits -> waits
     | None -> p.pl_words)

(** val keeps_the_turn : bool -> bool -> script -> bool **)

let keeps_the_turn stand_in song s =
  (&&) ((&&) (keeps_place s) song) (negb ((&&) stand_in (to_record s)))

(** val keeps_story : script -> place -> bool **)

let keeps_story s p =
  (||) (outstanding s) p.pl_words

(** val awaits_ruling : script -> bool **)

let awaits_ruling s =
  match s.sc_state with
  | In_review -> (match s.sc_decision with
                  | Some _ -> false
                  | None -> true)
  | Sent_back -> false
  | Queued -> false
  | Cancelled -> false

(** val still_asked : int -> int -> int -> script -> bool **)

let still_asked latest revision round s =
  (&&) ((&&) (awaits_ruling s) ((=) s.sc_revision revision))
    ((=) round latest)

(** val unanswered : script -> script option **)

let unanswered s =
  if awaits_ruling s then Some (moved Sent_back s) else None

(** val asked_again : script -> script option **)

let asked_again s =
  if unjudged s then Some (moved In_review s) else None

type evidence = { ev_cited : string list; ev_held : string list;
                  ev_excerpt : string option; ev_song : bool;
                  ev_request : bool }

type ruling = { ru_decision : decision; ru_note : bool;
                ru_sources : string list; ru_excerpt : string option }

type fault =
| No_note
| Source_not_held
| Source_not_confirmed
| Excerpt_not_confirmed
| No_song_to_change

(** val among : string list -> string -> bool **)

let among all one =
  existsb ((=) one) all

(** val same_passage : string option -> string option -> bool **)

let same_passage cited confirmed =
  match cited with
  | Some c -> (match confirmed with
               | Some v -> (=) c v
               | None -> false)
  | None -> (match confirmed with
             | Some _ -> false
             | None -> true)

(** val fault_of : evidence -> ruling -> fault option **)

let fault_of ev ru =
  if negb ru.ru_note
  then Some No_note
  else (match ru.ru_decision with
        | Approve ->
          if negb (forallb (among ev.ev_held) ev.ev_cited)
          then Some Source_not_held
          else if negb (forallb (among ru.ru_sources) ev.ev_cited)
               then Some Source_not_confirmed
               else if same_passage ev.ev_excerpt ru.ru_excerpt
                    then None
                    else Some Excerpt_not_confirmed
        | Revise -> None
        | Reselect ->
          if other_song_possible ev.ev_song ev.ev_request
          then None
          else Some No_song_to_change)

type turn = { tu_ask : string; tu_host : string; tu_guest : string;
              tu_answered : bool; tu_shared : bool }

(** val shown_answer : string -> string -> turn option -> string option **)

let shown_answer author guest = function
| Some t ->
  if (&&)
       ((&&) ((&&) ((=) t.tu_host author) ((=) t.tu_guest guest))
         t.tu_answered)
       t.tu_shared
  then Some t.tu_ask
  else None
| None -> None

(** val equals : string -> string option -> bool **)

let equals value = function
| Some v -> (=) v value
| None -> false

type answer = { an_script : script; an_editor : string option;
                an_ask : string; an_words : string option;
                an_piece : string option }

(** val says_what_was_accepted :
    string -> string -> string -> string -> answer -> bool **)

let says_what_was_accepted ask guest piece words a =
  match a.an_script.sc_state with
  | In_review -> false
  | Sent_back -> false
  | Queued ->
    (&&)
      ((&&)
        ((&&)
          ((&&)
            ((&&) (accepted a.an_script) ((=) a.an_script.sc_author guest))
            (match a.an_editor with
             | Some e -> negb ((=) e guest)
             | None -> false))
          ((=) a.an_ask ask))
        (equals piece a.an_piece))
      (equals words a.an_words)
  | Cancelled -> false

(** val may_recall : string -> string -> answer -> bool **)

let may_recall reader guest a =
  (||) ((=) reader guest) (equals reader a.an_editor)

type waiting = { wt_speaker : string option; wt_news : bool }

(** val only_news : string option -> waiting list -> bool **)

let only_news host queue =
  forallb (fun w ->
    (&&) w.wt_news
      (match host with
       | Some h -> negb (equals h w.wt_speaker)
       | None -> true))
    queue

(** val reviewed_intro : script -> string -> int -> int -> bool **)

let reviewed_intro s editor reviewed introduced =
  match s.sc_state with
  | In_review -> false
  | Sent_back -> false
  | Queued ->
    (&&) ((&&) (accepted s) (negb ((=) editor s.sc_author)))
      ((<=) reviewed introduced)
  | Cancelled -> false

(** val full_hearing : int -> int -> int -> int -> int -> int -> bool **)

let full_hearing introduced spoken played ended length before =
  (&&)
    ((&&)
      ((&&) ((&&) ((<) introduced spoken) ((<=) spoken played))
        ((<) 0 length))
      ((<=) ((+) played length) ended))
    ((<=) ended before)

(** val reusable : bool -> bool -> bool -> bool -> bool **)

let reusable approved complete same_recording same_note =
  (&&) ((&&) ((&&) approved complete) same_recording) same_note

(** val on_shelf : string option -> script -> bool **)

let on_shelf reader s =
  match reader with
  | Some actor -> (=) actor s.sc_author
  | None -> true

(** val listed : string option -> bool -> bool -> script -> bool **)

let listed reader archive current s =
  (&&) (on_shelf reader s) ((||) archive ((&&) (outstanding s) current))

type notice =
| Invitation
| Returned

(** val open_notice : notice -> string -> bool -> bool -> script -> bool **)

let open_notice kind actor current first s =
  (&&) current
    (match kind with
     | Invitation ->
       (match s.sc_state with
        | In_review -> first
        | Sent_back -> false
        | Queued -> false
        | Cancelled -> false)
     | Returned ->
       (match s.sc_state with
        | In_review -> false
        | Sent_back -> (&&) first (on_shelf (Some actor) s)
        | Queued -> on_shelf (Some actor) s
        | Cancelled -> false))

(** val history_for :
    bool -> bool -> 'a1 -> 'a1 list -> int option -> ('a1 list * int option)
    option **)

let history_for invitation older offered versions oldest =
  if invitation
  then if older then None else Some ((offered :: []), None)
  else let cursor =
         match oldest with
         | Some n -> if (<) (Stdlib.Int.succ 0) n then Some n else None
         | None -> None
       in
       Some (versions, cursor)

(** val pending_answer :
    string option -> string -> string -> answer -> bool **)

let pending_answer reader guest ask a =
  (&&)
    ((&&) ((&&) (equals guest reader) (on_shelf (Some guest) a.an_script))
      (outstanding a.an_script))
    ((=) a.an_ask ask)

(** val editing : bool -> bool -> script -> bool **)

let editing invited latest s =
  match s.sc_state with
  | In_review -> (&&) invited latest
  | Sent_back -> false
  | Queued -> false
  | Cancelled -> false

(** val review_turn :
    bool -> bool -> bool -> script -> string option -> string option ->
    string option **)

let review_turn invited latest live s stored shared =
  match stored with
  | Some id ->
    if (&&) ((&&) (editing invited latest s) live) (equals id shared)
    then Some id
    else None
  | None -> None

(** val watch_review : bool -> bool -> bool -> int -> bool **)

let watch_review enabled live original controller =
  (&&) ((&&) ((&&) enabled live) original) ((<) 0 controller)

type review_action =
| Forget_review
| Await_reader
| Recheck_delivery

(** val unread : bool -> int option -> int -> review_action **)

let unread eligible retained controller =
  if eligible
  then (match retained with
        | Some previous ->
          if (<) previous controller then Recheck_delivery else Await_reader
        | None -> Await_reader)
  else Forget_review

(** val reissue : bool -> bool -> bool -> bool -> delivery -> bool **)

let reissue routed current first same status =
  (&&) ((&&) ((&&) ((&&) routed current) first) same)
    (match status with
     | Sending -> false
     | Arrived -> true
     | Undeliverable -> false
     | Called_back -> false)

(** val read_copy :
    bool -> bool -> script -> string -> string option -> bool -> bool **)

let read_copy invited latest s editor writer passage =
  (&&)
    ((&&) (editing invited latest s) (independent s.sc_author writer editor))
    passage

(** val may_change : string option -> int -> script -> bool **)

let may_change actor revision s =
  (&&) ((&&) (on_shelf actor s) ((=) revision s.sc_revision)) (outstanding s)

(** val may_redispatch : bool -> bool -> bool -> bool **)

let may_redispatch live current replaceable =
  (&&) ((&&) live current) replaceable

(** val needs_note : bool -> bool -> bool -> bool **)

let needs_note reply asks prepared =
  (||) reply ((&&) asks prepared)

(** val explained : bool -> bool -> bool -> bool **)

let explained required fresh saved =
  (||) ((||) (negb required) fresh) saved

(** val source_checked : decision -> bool -> bool -> bool -> bool **)

let source_checked d report checked fresh =
  if (&&) (accepts d) report then (&&) checked fresh else negb checked

(** val confirms : decision -> string option -> string option -> bool **)

let confirms d cited = function
| Some id -> (&&) (accepts d) (equals id cited)
| None -> (match cited with
           | Some _ -> negb (accepts d)
           | None -> true)

(** val other_picker : string -> string list -> bool **)

let other_picker editor curators =
  forallb (fun who -> negb ((=) editor who)) curators

type conversation =
| No_thread
| Start_thread
| Stay_in of string

(** val conversation_for : bool -> string option -> conversation **)

let conversation_for asks = function
| Some id -> Stay_in id
| None -> if asks then Start_thread else No_thread

(** val release : script -> decision -> bool -> bool -> bool -> bool **)

let release s verdict readable explained_now independent_song =
  (&&)
    ((&&) ((&&) ((&&) (to_record s) (accepts verdict)) readable)
      explained_now)
    independent_song

type adjustment =
| Keep_music
| Drop_music
| New_music
| Refuse_music

(** val adjust : bool -> bool -> bool -> bool -> decision -> adjustment **)

let adjust song requested drop replacement = function
| Approve -> Refuse_music
| Revise ->
  if replacement
  then if (&&) (other_song_possible song requested) (negb drop)
       then New_music
       else Refuse_music
  else if drop
       then if other_song_possible song requested
            then Drop_music
            else Refuse_music
       else Keep_music
| Reselect ->
  if (&&) ((&&) (other_song_possible song requested) replacement) (negb drop)
  then New_music
  else Refuse_music

(** val may_rewrite : string option -> int -> script -> bool **)

let may_rewrite actor revision s =
  (&&) ((&&) (equals s.sc_author actor) ((=) revision s.sc_revision))
    (match s.sc_state with
     | In_review -> false
     | Sent_back -> true
     | Queued -> false
     | Cancelled -> false)

(** val keep_observation : bool -> adjustment -> bool **)

let keep_observation drops_guest = function
| Keep_music -> negb drops_guest
| Drop_music -> false
| New_music -> false
| Refuse_music -> false

(** val answer_matches : bool -> string option -> string option -> bool **)

let answer_matches revising wanted prior =
  match wanted with
  | Some a -> (match prior with
               | Some b -> (=) a b
               | None -> revising)
  | None -> true

type receipt =
| Separate
| Existing_copy
| Revise_introduction

(** val earlier_submission :
    bool -> bool -> bool -> bool -> bool -> bool -> script -> receipt **)

let earlier_submission revising story marked same plain pick s =
  if (&&) (outstanding s)
       ((||) story ((&&) ((||) marked (unjudged s)) (negb revising)))
  then if same
       then Existing_copy
       else if (&&) ((&&) ((&&) story (negb revising)) plain) pick
            then (match s.sc_state with
                  | In_review -> Separate
                  | Sent_back ->
                    (match s.sc_decision with
                     | Some d ->
                       (match d with
                        | Approve -> Separate
                        | Revise -> Revise_introduction
                        | Reselect -> Separate)
                     | None -> Separate)
                  | Queued -> Separate
                  | Cancelled -> Separate)
            else Separate
  else Separate

type destination =
| Microphone
| Editor
| Needs_script

(** val destination_for : bool -> bool -> bool -> bool -> destination **)

let destination_for scripted offered sourced repeated =
  if scripted
  then Editor
  else if offered
       then Needs_script
       else if (||) sourced repeated then Editor else Microphone

(** val asks_permission : bool -> bool -> bool -> bool **)

let asks_permission scripted required requested =
  (&&) ((&&) scripted required) (negb requested)

(** val check_reservation : bool -> bool -> bool -> bool **)

let check_reservation limits one live =
  (||) limits ((&&) one live)

(** val can_submit : bool -> bool -> bool -> bool -> bool **)

let can_submit wired desk authority owner =
  (&&) wired ((||) desk ((&&) authority owner))

(** val planned_break : bool -> bool -> bool -> bool **)

let planned_break scripted note question =
  (&&) ((&&) scripted note) (negb question)

(** val needs_report : bool -> bool -> bool -> bool **)

let needs_report review question continuing =
  (&&) ((&&) review question) (negb continuing)
