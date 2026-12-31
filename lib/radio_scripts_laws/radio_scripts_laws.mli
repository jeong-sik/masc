
val negb : bool -> bool



module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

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

val outstanding : script -> bool

val unjudged : script -> bool

val keeps_place : script -> bool

val accepts : decision -> bool

val accepted : script -> bool

val to_record : script -> bool

val moved : state -> script -> script

val after : decision -> state

val decided : decision -> script -> script option

val other_song_possible : bool -> bool -> bool

val revised : script -> script option

val decides_anew : bool -> script -> bool

val queued : script -> script option

val withdrawn : bool -> script -> script option

val independent : string -> string option -> string -> bool

val may_decide :
  string -> string option -> string option -> string -> string -> bool

val waits_in : string -> script -> bool

val head : string -> script list -> script option

val at_the_head : script list -> script -> bool

val for_the_editor : script list -> script -> bool

val brings : bool -> string -> int -> script -> bool

type delivery =
| Sending
| Arrived
| Undeliverable
| Called_back

type posted = { po_called_back : bool; po_stopped : bool; po_arrived : 
                bool; po_next : int }

val delivery_of : posted -> delivery

val can_help : int -> posted -> bool

val may_be_replaced : delivery -> bool

type place = { pl_words : bool; pl_song : bool option }

val song_waits : place -> bool

val keeps_song : script -> place -> bool

val keeps_request : script -> place -> bool

val keeps_the_turn : bool -> bool -> script -> bool

val keeps_story : script -> place -> bool

val awaits_ruling : script -> bool

val still_asked : int -> int -> int -> script -> bool

val unanswered : script -> script option

val asked_again : script -> script option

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

val among : string list -> string -> bool

val same_passage : string option -> string option -> bool

val fault_of : evidence -> ruling -> fault option

type turn = { tu_ask : string; tu_host : string; tu_guest : string;
              tu_answered : bool; tu_shared : bool }

val shown_answer : string -> string -> turn option -> string option

val equals : string -> string option -> bool

type answer = { an_script : script; an_editor : string option;
                an_ask : string; an_words : string option;
                an_piece : string option }

val says_what_was_accepted :
  string -> string -> string -> string -> answer -> bool

val may_recall : string -> string -> answer -> bool

type waiting = { wt_speaker : string option; wt_news : bool }

val only_news : string option -> waiting list -> bool

val reviewed_intro : script -> string -> int -> int -> bool

val full_hearing : int -> int -> int -> int -> int -> int -> bool

val reusable : bool -> bool -> bool -> bool -> bool

val on_shelf : string option -> script -> bool

val listed : string option -> bool -> bool -> script -> bool

type notice =
| Invitation
| Returned

val open_notice : notice -> string -> bool -> bool -> script -> bool

val history_for :
  bool -> bool -> 'a1 -> 'a1 list -> int option -> ('a1 list * int option)
  option

val pending_answer : string option -> string -> string -> answer -> bool

val editing : bool -> bool -> script -> bool

val review_turn :
  bool -> bool -> bool -> script -> string option -> string option -> string
  option

val watch_review : bool -> bool -> bool -> int -> bool

type review_action =
| Forget_review
| Await_reader
| Recheck_delivery

val unread : bool -> int option -> int -> review_action

val reissue : bool -> bool -> bool -> bool -> delivery -> bool

val read_copy :
  bool -> bool -> script -> string -> string option -> bool -> bool

val may_change : string option -> int -> script -> bool

val may_redispatch : bool -> bool -> bool -> bool

val needs_note : bool -> bool -> bool -> bool

val explained : bool -> bool -> bool -> bool

val source_checked : decision -> bool -> bool -> bool -> bool

val confirms : decision -> string option -> string option -> bool

val other_picker : string -> string list -> bool

type conversation =
| No_thread
| Start_thread
| Stay_in of string

val conversation_for : bool -> string option -> conversation

val release : script -> decision -> bool -> bool -> bool -> bool

type adjustment =
| Keep_music
| Drop_music
| New_music
| Refuse_music

val adjust : bool -> bool -> bool -> bool -> decision -> adjustment

val may_rewrite : string option -> int -> script -> bool

val keep_observation : bool -> adjustment -> bool

val answer_matches : bool -> string option -> string option -> bool

type receipt =
| Separate
| Existing_copy
| Revise_introduction

val earlier_submission :
  bool -> bool -> bool -> bool -> bool -> bool -> script -> receipt

type destination =
| Microphone
| Editor
| Needs_script

val destination_for : bool -> bool -> bool -> bool -> destination

val asks_permission : bool -> bool -> bool -> bool

val check_reservation : bool -> bool -> bool -> bool

val can_submit : bool -> bool -> bool -> bool -> bool

val planned_break : bool -> bool -> bool -> bool

val needs_report : bool -> bool -> bool -> bool
