
val negb : bool -> bool



module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

val named : string option -> string -> bool

val both_named : string option -> string option -> bool

val alike : string option -> string option -> bool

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

val queued : piece -> bool

val finished : piece -> bool

val cancelled : piece -> bool

val on_air : piece -> bool

val dropped : piece -> bool

val began : piece -> bool

val voice : piece -> bool

val reached : int -> int option -> bool

val too_old : int -> piece -> bool

val expires : int -> piece -> piece option -> bool

val never_played : int -> piece -> bool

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

val invites : piece -> (string * string) option

val later : int -> int -> int

val highest : int list -> int

val next_turn : int list -> int

val undecided : state -> bool

val decides : state -> state -> bool

val answered : state -> bool

val said_by : ask -> string -> piece -> bool

val question : exchange -> piece option

val reply : exchange -> piece option

val usable : int -> exchange -> bool

val overdue : int -> exchange -> bool

val reserves : int -> string -> bool -> bool -> exchange -> bool

val may_air : bool -> int -> exchange -> bool

val breaks : int -> piece -> exchange -> bool

val context_holds : int -> piece -> exchange list -> bool

val stands : int -> piece -> bool

val belongs : string -> string option -> piece -> bool

val has_the_floor : string -> string -> exchange -> bool

val hands_back :
  int -> string -> string -> string option -> string option -> bool ->
  exchange -> bool

val follows : piece -> piece -> bool

val heard : exchange -> (piece * piece) option

val quotable : piece -> bool

val listed : string list -> piece -> bool

val quoted : string list -> exchange -> (piece * piece) option

type draft = { df_host : string; df_guest : string;
               df_prompt : string option; df_words : string;
               df_answer : string option; df_programme : string option;
               df_ask : string option; df_before : int option;
               df_told : string list }

val repeats : draft -> exchange -> bool

val said_before : draft -> exchange list -> exchange option

val ended_by : int -> int -> string -> string -> exchange -> bool

val took_part : string -> exchange -> bool

val within : int -> int -> int option -> bool

val returns_after :
  int -> string -> piece -> piece -> string option -> ask -> bool

type decision =
| Accepts
| Passes

val ahead : string -> int -> int -> int option -> piece -> bool

val decided_early :
  string -> string -> int -> int -> int option -> exchange -> decision option

type callout = { co_ask : ask; co_next_turn : bool; co_asked_since : 
                 bool; co_moved_on : bool }

val calls : string option -> int option -> callout -> bool

val called : string option -> int option -> callout list -> callout option

type letter = { lt_channel : string option; lt_thread : string option;
                lt_guest : string option; lt_host : string option }

val addressed : string -> letter -> ask -> bool

type duty =
| Regular
| Newsroom
| Relief

val duty_of : bool -> bool -> duty

val standalone : piece -> duty -> bool -> bool -> bool -> bool

val survives : bool -> piece option -> bool

val latest_intact : exchange -> bool -> bool -> bool

val since_close : int -> int -> int -> bool

val continues : int -> int -> int -> exchange -> bool -> bool -> bool

type outcome =
| Closed_turn of state
| At_cut
| Unlinked
| Playing_answer
| Interrupted_answer
| Not_aired

val shows_name : state -> bool

val spoken_reply : status option -> outcome

val reported : state -> bool -> bool -> status option -> outcome

val missed_turn : outcome -> bool

val shows_answer : outcome -> bool

val recorded_words : piece -> bool

val on_record : piece -> bool

val mention : bool -> bool -> bool -> bool -> bool

val follows_question : piece -> piece -> int -> int -> bool

val in_assignment : (int * int) option -> int -> int -> int -> bool

val response_within :
  string -> int -> int -> (int * int) option -> piece -> piece -> int -> int
  -> bool

type playback =
| No_recording
| Queued_answer
| Started_answer of piece

val on_programme : string option -> piece -> bool

val during : int -> int -> int -> bool

val playback_of :
  string option -> int -> int -> piece -> int -> exchange -> playback

val arrives_here : int -> playback -> bool

val declined_here : int -> int -> ask -> bool

val recap_turn :
  string option -> int -> int -> exchange -> (piece * playback) option

val resume_from : int -> piece -> piece -> bool

val asked_here : string -> int -> int -> int -> exchange -> bool

val heard_now : string -> int -> ask -> exchange -> bool

val last_question :
  string -> int -> int -> int -> string option -> exchange list -> exchange
  option

val latest_answer :
  string -> int -> int -> int -> int -> ask -> exchange list -> bool

val reads_return : bool -> bool -> bool -> bool

val before_question :
  string -> string list -> string list -> string list option

val preview_for : string option -> exchange -> bool

val own_turn : ask -> ask -> bool

type preview =
| Omit
| Only_answer
| Both_lines

val prepared_lines :
  ask -> string option -> exchange -> bool -> bool -> preview

val heard_by : string -> string -> int -> exchange -> (piece * piece) option

val opens_for : ask -> exchange -> bool

type retraction =
| Keep_turn
| End_question
| Erase_answer

val retract : bool -> bool -> bool -> state -> retraction

val cancel_question : piece -> bool

val retire_answer : status -> status option

val consent_for : bool -> bool -> bool -> bool -> bool

type guest_path =
| Reject_reply
| File_reply
| Record_reply

val guest_route : bool -> bool -> bool -> guest_path

val guest_options : bool -> bool -> bool -> bool -> bool -> bool -> bool

val shared_reply : bool -> bool -> bool
