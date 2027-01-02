
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
  (** val divmod : int -> int -> int -> int -> int * int **)

  let rec divmod x y q u =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> (q, u))
      (fun x' ->
      (fun z s n -> if n <= 0 then z () else s (n - 1))
        (fun _ -> divmod x' y (Stdlib.Int.succ q) y)
        (fun u' -> divmod x' y q u')
        u)
      x
 end

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type regime =
| RG_live
| RG_held
| RG_off

type minute_due =
| MD_none
| MD_notice
| MD_paid

type slot =
| SL_hosted
| SL_reading
| SL_hostless

type head =
| HD_none
| HD_ready
| HD_continues

type panel =
| PA_none
| PA_waiting
| PA_answer_ready
| PA_pickup

type playing =
| PL_nothing
| PL_ambience
| PL_opening
| PL_queue
| PL_panel
| PL_song
| PL_timed
| PL_news
| PL_reading
| PL_report

type state = { regime_of : regime; minute : minute_due; slot_of : slot;
               head_of : head; turn_running : bool; panel_of : panel;
               on_air : playing; opening_fits : bool; song_fits : bool;
               news_fits : bool; report_fits : bool; part_fits : bool;
               ambience_ready : bool; listener_first : bool }

type action =
| A_continue
| A_stop
| A_silence
| A_ambience
| A_opening
| A_timed
| A_queue
| A_panel
| A_report
| A_song
| A_news
| A_read

(** val hold : state -> action **)

let hold s =
  if s.ambience_ready then A_ambience else A_silence

(** val quiet_fill : state -> action **)

let quiet_fill s =
  if s.listener_first
  then hold s
  else if s.report_fits
       then A_report
       else if s.song_fits
            then A_song
            else if s.news_fits
                 then A_news
                 else if s.part_fits then A_read else hold s

(** val due : state -> bool **)

let due s =
  match s.minute with
  | MD_none -> false
  | MD_notice -> true
  | MD_paid -> true

(** val bound_speech : state -> action option **)

let bound_speech s =
  match s.panel_of with
  | PA_none ->
    (match s.head_of with
     | HD_none -> None
     | HD_ready -> None
     | HD_continues -> Some A_queue)
  | PA_waiting ->
    (match s.head_of with
     | HD_none -> None
     | HD_ready -> None
     | HD_continues -> Some A_queue)
  | PA_answer_ready -> Some A_panel
  | PA_pickup ->
    (match s.head_of with
     | HD_none -> None
     | HD_ready -> None
     | HD_continues -> Some A_queue)

(** val head_ready : state -> bool **)

let head_ready s =
  match s.head_of with
  | HD_none -> false
  | HD_ready -> true
  | HD_continues -> true

(** val choose_live : state -> action **)

let choose_live s =
  match bound_speech s with
  | Some a -> a
  | None ->
    (match s.panel_of with
     | PA_none ->
       if due s
       then A_timed
       else if s.opening_fits
            then A_opening
            else if head_ready s
                 then A_queue
                 else (match s.slot_of with
                       | SL_hosted -> quiet_fill s
                       | SL_reading -> if s.part_fits then A_read else hold s
                       | SL_hostless -> quiet_fill s)
     | PA_waiting ->
       if head_ready s then A_queue else if due s then A_timed else hold s
     | PA_answer_ready ->
       if head_ready s then A_queue else if due s then A_timed else hold s
     | PA_pickup ->
       if head_ready s then A_queue else if due s then A_timed else hold s)

(** val choose : state -> action **)

let choose s =
  match s.regime_of with
  | RG_live -> choose_live s
  | RG_held ->
    (match bound_speech s with
     | Some a -> a
     | None -> if head_ready s then A_queue else A_silence)
  | RG_off -> A_silence

(** val decide : state -> action **)

let decide s =
  match s.on_air with
  | PL_nothing -> choose s
  | PL_ambience ->
    (match choose s with
     | A_continue -> A_continue
     | A_stop -> A_stop
     | A_silence -> A_stop
     | A_ambience -> A_continue
     | A_opening -> A_opening
     | A_timed -> A_timed
     | A_queue -> A_queue
     | A_panel -> A_panel
     | A_report -> A_report
     | A_song -> A_song
     | A_news -> A_news
     | A_read -> A_read)
  | PL_opening ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_queue ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_panel ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_song ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_timed ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_news ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_reading ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_report ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)

type occurrence = { oc_slot : int; oc_paid : bool }

type world = { w_regime : regime; w_occurrence : occurrence option;
               w_slot : slot; w_head : head; w_turn : bool; w_panel : 
               panel; w_air : playing; w_left : int; w_opening : int option;
               w_song : int option; w_news : int option;
               w_report : int option; w_part : int option; w_ambience : 
               bool; w_listener : bool }

(** val fits : int -> int option -> bool **)

let fits left = function
| Some seconds -> (<=) seconds left
| None -> false

(** val due_of : int -> occurrence option -> minute_due **)

let due_of served = function
| Some oc ->
  if (<=) oc.oc_slot served
  then MD_none
  else if oc.oc_paid then MD_paid else MD_notice
| None -> MD_none

(** val abstract : int -> world -> state **)

let abstract served w =
  { regime_of = w.w_regime; minute = (due_of served w.w_occurrence);
    slot_of = w.w_slot; head_of = w.w_head; turn_running = w.w_turn;
    panel_of = w.w_panel; on_air = w.w_air; opening_fits =
    (fits w.w_left w.w_opening); song_fits = (fits w.w_left w.w_song);
    news_fits = (fits w.w_left w.w_news); report_fits =
    (fits w.w_left w.w_report); part_fits = (fits w.w_left w.w_part);
    ambience_ready = w.w_ambience; listener_first = w.w_listener }

(** val clock : int -> world -> action **)

let clock served w =
  decide (abstract served w)

(** val timed_slot : int -> world -> int option **)

let timed_slot served w =
  match clock served w with
  | A_continue -> None
  | A_stop -> None
  | A_silence -> None
  | A_ambience -> None
  | A_opening -> None
  | A_timed ->
    (match w.w_occurrence with
     | Some oc -> Some oc.oc_slot
     | None -> None)
  | A_queue -> None
  | A_panel -> None
  | A_report -> None
  | A_song -> None
  | A_news -> None
  | A_read -> None

type material =
| M_other
| M_id
| M_interlude
| M_news
| M_booking

type observation = { started : material; cut : bool; asked_ahead : bool;
                     turn_held : bool; timed_deadline : bool }

(** val required_material : minute_due -> action -> material option **)

let required_material minute0 = function
| A_continue -> None
| A_stop -> None
| A_silence -> None
| A_ambience -> None
| A_opening -> None
| A_timed ->
  (match minute0 with
   | MD_none -> None
   | MD_notice -> Some M_id
   | MD_paid -> Some M_booking)
| A_queue -> None
| A_panel -> None
| A_report -> None
| A_song -> None
| A_news -> None
| A_read -> None

(** val material_mismatch :
    int -> world -> observation -> action -> material option **)

let material_mismatch served w obs aired =
  match required_material (due_of served w.w_occurrence) aired with
  | Some m ->
    (match m with
     | M_other -> Some M_other
     | M_id ->
       let expected = Some M_id in
       (match obs.started with
        | M_other -> expected
        | M_id -> None
        | M_interlude -> expected
        | M_news -> expected
        | M_booking -> expected)
     | M_interlude -> Some M_interlude
     | M_news -> Some M_news
     | M_booking ->
       let expected = Some M_booking in
       (match obs.started with
        | M_other -> expected
        | M_id -> expected
        | M_interlude -> expected
        | M_news -> expected
        | M_booking -> None))
  | None -> None

type reason =
| Notice_fills
| Interlude_at_notice
| Free_timed_minute
| Reserve_deferred
| Music_cut_for_line
| Fill_while_panel_waits
| Song_after_decline
| Notices_after_answer
| Timed_waits_for_turn
| Station_audio_for_listener
| Timed_waits_for_news
| Turn_kept_for_request
| Opening_blocked
| Report_waits
| Notice_for_part
| Book_first
| Head_before_timed
| Edited_news_unused

(** val all_reasons : reason list **)

let all_reasons =
  Notice_fills :: (Interlude_at_notice :: (Free_timed_minute :: (Reserve_deferred :: (Music_cut_for_line :: (Fill_while_panel_waits :: (Song_after_decline :: (Notices_after_answer :: (Timed_waits_for_turn :: (Station_audio_for_listener :: (Timed_waits_for_news :: (Turn_kept_for_request :: (Opening_blocked :: (Report_waits :: (Notice_for_part :: (Book_first :: (Head_before_timed :: (Edited_news_unused :: [])))))))))))))))))

(** val fills : action -> bool **)

let fills = function
| A_continue -> false
| A_stop -> false
| A_silence -> false
| A_ambience -> false
| A_opening -> false
| A_timed -> false
| A_queue -> false
| A_panel -> false
| A_report -> true
| A_song -> true
| A_news -> true
| A_read -> true

(** val holds : action -> bool **)

let holds = function
| A_continue -> false
| A_stop -> false
| A_silence -> true
| A_ambience -> true
| A_opening -> false
| A_timed -> false
| A_queue -> false
| A_panel -> false
| A_report -> false
| A_song -> false
| A_news -> false
| A_read -> false

(** val aired_length : world -> action -> int option **)

let aired_length w = function
| A_continue -> None
| A_stop -> None
| A_silence -> None
| A_ambience -> None
| A_opening -> None
| A_timed -> None
| A_queue -> None
| A_panel -> None
| A_report -> w.w_report
| A_song -> w.w_song
| A_news -> None
| A_read -> w.w_part

(** val crosses_minute : world -> observation -> action -> bool **)

let crosses_minute w obs aired =
  (&&) obs.timed_deadline
    (match aired_length w aired with
     | Some seconds -> negb ((<=) seconds w.w_left)
     | None -> false)

(** val describes :
    minute_due -> world -> observation -> action -> action -> reason -> bool **)

let describes minute0 w obs aired candidate row =
  let notice =
    match aired with
    | A_continue -> false
    | A_stop -> false
    | A_silence -> false
    | A_ambience -> false
    | A_opening -> false
    | A_timed ->
      (match obs.started with
       | M_other -> false
       | M_id -> true
       | M_interlude -> false
       | M_news -> false
       | M_booking -> false)
    | A_queue -> false
    | A_panel -> false
    | A_report -> false
    | A_song -> false
    | A_news -> false
    | A_read -> false
  in
  let pending =
    match minute0 with
    | MD_none -> false
    | MD_notice -> true
    | MD_paid -> true
  in
  let fill_or_hold = (||) (fills candidate) (holds candidate) in
  (match row with
   | Notice_fills ->
     (||) ((&&) ((&&) notice (negb pending)) fill_or_hold)
       (match aired with
        | A_continue -> false
        | A_stop -> false
        | A_silence ->
          (match candidate with
           | A_continue -> fills candidate
           | A_stop -> fills candidate
           | A_silence -> fills candidate
           | A_ambience -> true
           | A_opening -> fills candidate
           | A_timed -> fills candidate
           | A_queue -> fills candidate
           | A_panel -> fills candidate
           | A_report -> fills candidate
           | A_song -> fills candidate
           | A_news -> fills candidate
           | A_read -> fills candidate)
        | A_ambience -> false
        | A_opening -> false
        | A_timed -> false
        | A_queue -> false
        | A_panel -> false
        | A_report -> false
        | A_song -> false
        | A_news -> false
        | A_read -> false)
   | Interlude_at_notice ->
     (match aired with
      | A_continue -> false
      | A_stop -> false
      | A_silence -> false
      | A_ambience -> false
      | A_opening -> false
      | A_timed -> false
      | A_queue -> false
      | A_panel -> false
      | A_report -> false
      | A_song ->
        (match obs.started with
         | M_other -> false
         | M_id -> false
         | M_interlude ->
           (match candidate with
            | A_continue -> fill_or_hold
            | A_stop -> fill_or_hold
            | A_silence -> fill_or_hold
            | A_ambience -> fill_or_hold
            | A_opening -> fill_or_hold
            | A_timed -> pending
            | A_queue -> fill_or_hold
            | A_panel -> fill_or_hold
            | A_report -> fill_or_hold
            | A_song -> fill_or_hold
            | A_news -> fill_or_hold
            | A_read -> fill_or_hold)
         | M_news -> false
         | M_booking -> false)
      | A_news -> false
      | A_read -> false)
   | Free_timed_minute ->
     (match candidate with
      | A_continue -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_stop -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_silence -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_ambience -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_opening -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_timed ->
        (match minute0 with
         | MD_none -> (&&) (crosses_minute w obs aired) fill_or_hold
         | MD_notice -> true
         | MD_paid -> (&&) (crosses_minute w obs aired) fill_or_hold)
      | A_queue -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_panel -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_report -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_song -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_news -> (&&) (crosses_minute w obs aired) fill_or_hold
      | A_read -> (&&) (crosses_minute w obs aired) fill_or_hold)
   | Reserve_deferred ->
     (match aired with
      | A_continue -> false
      | A_stop -> false
      | A_silence ->
        (match candidate with
         | A_continue -> false
         | A_stop -> false
         | A_silence -> false
         | A_ambience -> false
         | A_opening -> false
         | A_timed -> false
         | A_queue -> false
         | A_panel -> false
         | A_report -> false
         | A_song -> true
         | A_news -> false
         | A_read -> false)
      | A_ambience -> false
      | A_opening -> false
      | A_timed -> false
      | A_queue -> false
      | A_panel -> false
      | A_report -> false
      | A_song -> false
      | A_news -> false
      | A_read -> false)
   | Music_cut_for_line ->
     (match w.w_air with
      | PL_nothing -> false
      | PL_ambience -> false
      | PL_opening -> false
      | PL_queue -> false
      | PL_panel -> false
      | PL_song ->
        (match candidate with
         | A_continue ->
           (match aired with
            | A_continue -> false
            | A_stop -> false
            | A_silence -> false
            | A_ambience -> false
            | A_opening -> false
            | A_timed -> false
            | A_queue -> obs.cut
            | A_panel -> obs.cut
            | A_report -> false
            | A_song -> false
            | A_news -> false
            | A_read -> false)
         | A_stop -> false
         | A_silence -> false
         | A_ambience -> false
         | A_opening -> false
         | A_timed -> false
         | A_queue -> false
         | A_panel -> false
         | A_report -> false
         | A_song -> false
         | A_news -> false
         | A_read -> false)
      | PL_timed -> false
      | PL_news -> false
      | PL_reading -> false
      | PL_report -> false)
   | Fill_while_panel_waits ->
     (match w.w_panel with
      | PA_none -> false
      | PA_waiting ->
        (&&)
          ((||) notice
            (match aired with
             | A_continue -> false
             | A_stop -> false
             | A_silence -> false
             | A_ambience -> false
             | A_opening -> false
             | A_timed -> false
             | A_queue -> false
             | A_panel -> false
             | A_report -> true
             | A_song -> false
             | A_news -> false
             | A_read -> false))
          (match candidate with
           | A_continue -> holds candidate
           | A_stop -> holds candidate
           | A_silence -> holds candidate
           | A_ambience -> holds candidate
           | A_opening -> holds candidate
           | A_timed -> true
           | A_queue -> holds candidate
           | A_panel -> holds candidate
           | A_report -> holds candidate
           | A_song -> holds candidate
           | A_news -> holds candidate
           | A_read -> holds candidate)
      | PA_answer_ready -> false
      | PA_pickup -> false)
   | Song_after_decline ->
     (match w.w_panel with
      | PA_none -> false
      | PA_waiting -> false
      | PA_answer_ready -> false
      | PA_pickup ->
        (match aired with
         | A_continue -> false
         | A_stop -> false
         | A_silence -> false
         | A_ambience -> false
         | A_opening -> false
         | A_timed -> false
         | A_queue -> false
         | A_panel -> false
         | A_report -> false
         | A_song -> holds candidate
         | A_news -> false
         | A_read -> false))
   | Notices_after_answer ->
     (match w.w_panel with
      | PA_none -> false
      | PA_waiting -> false
      | PA_answer_ready -> false
      | PA_pickup ->
        (&&)
          ((||) notice
            (match aired with
             | A_continue -> false
             | A_stop -> false
             | A_silence -> false
             | A_ambience -> false
             | A_opening -> false
             | A_timed -> false
             | A_queue -> false
             | A_panel -> false
             | A_report -> true
             | A_song -> false
             | A_news -> false
             | A_read -> false))
          (holds candidate))
   | Timed_waits_for_turn ->
     (match candidate with
      | A_continue -> false
      | A_stop -> false
      | A_silence -> false
      | A_ambience -> false
      | A_opening -> false
      | A_timed ->
        (match w.w_panel with
         | PA_none -> (||) w.w_listener obs.turn_held
         | PA_waiting -> true
         | PA_answer_ready -> (||) w.w_listener obs.turn_held
         | PA_pickup -> true)
      | A_queue -> false
      | A_panel -> false
      | A_report -> false
      | A_song -> false
      | A_news -> false
      | A_read -> false)
   | Station_audio_for_listener ->
     (&&)
       ((||) notice
         (match aired with
          | A_continue -> false
          | A_stop -> false
          | A_silence -> false
          | A_ambience -> false
          | A_opening -> false
          | A_timed -> false
          | A_queue -> false
          | A_panel -> false
          | A_report -> false
          | A_song -> true
          | A_news -> false
          | A_read -> false))
       ((||) ((&&) w.w_listener (holds candidate))
         ((&&) obs.turn_held
           (match candidate with
            | A_continue -> false
            | A_stop -> false
            | A_silence -> false
            | A_ambience -> false
            | A_opening -> false
            | A_timed -> false
            | A_queue -> false
            | A_panel -> false
            | A_report -> true
            | A_song -> false
            | A_news -> false
            | A_read -> false)))
   | Timed_waits_for_news ->
     (match candidate with
      | A_continue -> false
      | A_stop -> false
      | A_silence -> false
      | A_ambience -> false
      | A_opening -> false
      | A_timed ->
        (match aired with
         | A_continue -> false
         | A_stop -> false
         | A_silence -> false
         | A_ambience -> false
         | A_opening -> false
         | A_timed -> false
         | A_queue ->
           (match w.w_head with
            | HD_none -> false
            | HD_ready ->
              (match obs.started with
               | M_other -> false
               | M_id -> false
               | M_interlude -> false
               | M_news -> true
               | M_booking -> false)
            | HD_continues -> false)
         | A_panel -> false
         | A_report -> false
         | A_song -> false
         | A_news -> false
         | A_read -> false)
      | A_queue -> false
      | A_panel -> false
      | A_report -> false
      | A_song -> false
      | A_news -> false
      | A_read -> false)
   | Turn_kept_for_request ->
     (match aired with
      | A_continue -> false
      | A_stop -> false
      | A_silence -> (&&) (negb w.w_listener) (fills candidate)
      | A_ambience -> false
      | A_opening -> false
      | A_timed -> false
      | A_queue -> false
      | A_panel -> false
      | A_report -> false
      | A_song -> false
      | A_news -> false
      | A_read -> false)
   | Opening_blocked ->
     (match candidate with
      | A_continue -> false
      | A_stop -> false
      | A_silence -> false
      | A_ambience -> false
      | A_opening ->
        (match aired with
         | A_continue -> false
         | A_stop -> false
         | A_silence -> true
         | A_ambience -> false
         | A_opening -> false
         | A_timed -> true
         | A_queue -> true
         | A_panel -> false
         | A_report -> false
         | A_song -> false
         | A_news -> false
         | A_read -> false)
      | A_timed -> false
      | A_queue -> false
      | A_panel -> false
      | A_report -> false
      | A_song -> false
      | A_news -> false
      | A_read -> false)
   | Report_waits ->
     (match candidate with
      | A_continue -> false
      | A_stop -> false
      | A_silence -> false
      | A_ambience -> false
      | A_opening -> false
      | A_timed -> false
      | A_queue -> false
      | A_panel -> false
      | A_report ->
        (match aired with
         | A_continue -> false
         | A_stop -> false
         | A_silence -> obs.asked_ahead
         | A_ambience -> false
         | A_opening -> false
         | A_timed -> obs.asked_ahead
         | A_queue -> false
         | A_panel -> false
         | A_report -> false
         | A_song -> obs.asked_ahead
         | A_news -> false
         | A_read -> false)
      | A_song -> false
      | A_news -> false
      | A_read -> false)
   | Notice_for_part ->
     (match w.w_slot with
      | SL_hosted -> false
      | SL_reading -> (&&) notice (holds candidate)
      | SL_hostless -> false)
   | Book_first ->
     (match aired with
      | A_continue -> false
      | A_stop -> false
      | A_silence -> false
      | A_ambience -> false
      | A_opening -> false
      | A_timed -> false
      | A_queue -> false
      | A_panel -> false
      | A_report -> false
      | A_song -> false
      | A_news -> false
      | A_read ->
        (match candidate with
         | A_continue -> false
         | A_stop -> false
         | A_silence -> false
         | A_ambience -> false
         | A_opening -> false
         | A_timed -> false
         | A_queue -> false
         | A_panel -> false
         | A_report -> true
         | A_song -> true
         | A_news -> true
         | A_read -> false))
   | Head_before_timed ->
     (match candidate with
      | A_continue -> false
      | A_stop -> false
      | A_silence -> false
      | A_ambience -> false
      | A_opening -> false
      | A_timed ->
        (match aired with
         | A_continue -> false
         | A_stop -> false
         | A_silence -> false
         | A_ambience -> false
         | A_opening -> false
         | A_timed -> false
         | A_queue ->
           (match w.w_head with
            | HD_none -> false
            | HD_ready -> true
            | HD_continues -> false)
         | A_panel -> false
         | A_report -> false
         | A_song -> false
         | A_news -> false
         | A_read -> false)
      | A_queue -> false
      | A_panel -> false
      | A_report -> false
      | A_song -> false
      | A_news -> false
      | A_read -> false)
   | Edited_news_unused ->
     (match candidate with
      | A_continue -> false
      | A_stop -> false
      | A_silence -> false
      | A_ambience -> false
      | A_opening -> false
      | A_timed -> false
      | A_queue -> false
      | A_panel -> false
      | A_report -> false
      | A_song -> false
      | A_news ->
        (match aired with
         | A_continue -> false
         | A_stop -> false
         | A_silence -> true
         | A_ambience -> false
         | A_opening -> false
         | A_timed -> true
         | A_queue -> false
         | A_panel -> false
         | A_report -> false
         | A_song -> false
         | A_news -> false
         | A_read -> false)
      | A_read -> false))

(** val explanations :
    int -> world -> observation -> action -> action -> reason list **)

let explanations served w obs aired candidate =
  filter (describes (due_of served w.w_occurrence) w obs aired candidate)
    all_reasons

type boundary =
| Day_end
| Slot_end
| Timed_minute
| Answer_window

type limit = { lim_at : int; lim_reason : boundary }

(** val earlier : limit -> boundary -> int option -> limit **)

let earlier current why = function
| Some t ->
  if (<) t current.lim_at then { lim_at = t; lim_reason = why } else current
| None -> current

(** val deadline : int -> int option -> int option -> int option -> limit **)

let deadline day closing timed panel_end =
  let last = { lim_at = day; lim_reason = Day_end } in
  let slot_limit = earlier last Slot_end closing in
  let booked = earlier slot_limit Timed_minute timed in
  earlier booked Answer_window panel_end

(** val rounded_up : int -> int -> int **)

let rounded_up scale ticks =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> 0)
    (fun n -> Stdlib.Int.succ
    ((fun a b -> if b = 0 then 0 else a / b) n scale))
    ticks

(** val length_in : int -> int -> int option -> int option **)

let length_in scale left = function
| Some n ->
  let whole = rounded_up scale n in
  Some
  (if (<=) n left
   then Stdlib.Int.min whole
          ((fun a b -> if b = 0 then 0 else a / b) left scale)
   else whole)
| None -> None

(** val song_limit : int -> int -> limit -> limit -> limit **)

let song_limit start least hard cut0 =
  match cut0.lim_reason with
  | Day_end -> hard
  | Slot_end -> hard
  | Timed_minute -> if (<) cut0.lim_at ((+) start least) then hard else cut0
  | Answer_window -> hard

(** val song_end : int -> int -> int -> limit -> limit -> int **)

let song_end start length least hard cut0 =
  Stdlib.Int.min ((+) start length) (song_limit start least hard cut0).lim_at

(** val clip_goes_first : int -> int -> int -> int -> limit -> bool **)

let clip_goes_first now intro length least cut0 =
  match cut0.lim_reason with
  | Day_end -> false
  | Slot_end -> false
  | Timed_minute ->
    (&&) ((<) cut0.lim_at ((+) ((+) now intro) length))
      ((<) cut0.lim_at ((+) ((+) now intro) least))
  | Answer_window -> false

(** val booked_after : int -> int -> int **)

let booked_after =
  Stdlib.Int.max

type line = { ln_private : bool; ln_panel : bool; ln_linked : bool;
              ln_own_voice : bool }

type following =
| Nobody
| From_queue
| Announced_song
| Reply_chime

type pickup =
| No_pickup
| Reply_on_air
| Signed_off of int

type floor = { fl_line : line option; fl_announced : bool; fl_chime : 
               bool; fl_question : bool; fl_pickup : pickup; fl_turn : 
               bool }

(** val follows : floor -> following **)

let follows f =
  let next = if f.fl_chime then Reply_chime else Nobody in
  (match f.fl_line with
   | Some l -> if l.ln_private then next else From_queue
   | None -> if f.fl_announced then Announced_song else next)

(** val front : floor -> head **)

let front f =
  match follows f with
  | Nobody -> HD_none
  | From_queue ->
    (match f.fl_line with
     | Some l -> if l.ln_linked then HD_continues else HD_ready
     | None -> HD_none)
  | Announced_song -> HD_continues
  | Reply_chime -> HD_continues

(** val answer_ready : floor -> bool **)

let answer_ready f =
  match f.fl_line with
  | Some l -> (&&) (negb l.ln_private) l.ln_panel
  | None -> false

(** val waiting_for_host : int -> int -> pickup -> bool **)

let waiting_for_host now hold0 = function
| No_pickup -> false
| Reply_on_air -> true
| Signed_off ended -> (<) now ((+) ended hold0)

(** val conversation : int -> int -> floor -> panel **)

let conversation now hold0 f =
  if answer_ready f
  then PA_answer_ready
  else if f.fl_question
       then PA_waiting
       else if waiting_for_host now hold0 f.fl_pickup
            then PA_pickup
            else PA_none

type programme = { pr_live : bool; pr_stopped_until : int option;
                   pr_stage : bool; pr_unfilled : bool; pr_booked : bool;
                   pr_reading : bool; pr_host : bool }

(** val before_end : int -> int option -> bool **)

let before_end now = function
| Some t -> (<) now t
| None -> false

(** val running : int -> programme -> regime **)

let running now p =
  if p.pr_live
  then if (||) ((||) (before_end now p.pr_stopped_until) p.pr_stage)
            p.pr_unfilled
       then RG_held
       else RG_live
  else RG_off

(** val format_of : programme -> slot **)

let format_of p =
  if p.pr_reading
  then SL_reading
  else if p.pr_host then SL_hosted else SL_hostless

type requests = { rq_pending : bool; rq_recording : bool; rq_holds : 
                  bool; rq_reserved : bool }

(** val listener_turn : programme -> requests -> bool **)

let listener_turn p r =
  (&&) ((&&) (negb p.pr_reading) r.rq_pending)
    ((||) ((||) r.rq_recording r.rq_holds) r.rq_reserved)

(** val request_start : int -> int -> int -> int **)

let request_start now start hold0 =
  Stdlib.Int.max start
    (if (<) now hold0
     then 0
     else Stdlib.Int.succ ((fun a b -> if a <= b then 0 else a - b) now hold0))

(** val reserves : int -> int -> bool -> bool -> bool **)

let reserves since first pending recording =
  (&&) ((&&) pending ((<=) since first)) (negb recording)

(** val before_line : floor -> bool **)

let before_line f =
  match f.fl_line with
  | Some l -> (&&) l.ln_own_voice (negb l.ln_panel)
  | None -> true

(** val welcomes : programme -> floor -> bool -> bool **)

let welcomes p f listener =
  (&&)
    ((&&) ((&&) ((&&) p.pr_booked (negb p.pr_reading)) p.pr_host)
      (negb listener))
    (before_line f)

type offers = { of_timed : occurrence option; of_opening : int option;
                of_song : int option; of_news : int option;
                of_report : int option; of_part : int option;
                of_ambience : bool }

(** val world_of :
    int -> int -> int -> limit -> programme -> floor -> requests -> offers ->
    playing -> int option -> world **)

let world_of scale now hold0 cut0 p f r o active ends =
  let left = (fun a b -> if a <= b then 0 else a - b) cut0.lim_at now in
  let seconds = length_in scale left in
  let listener = listener_turn p r in
  { w_regime = (running now p); w_occurrence = o.of_timed; w_slot =
  (format_of p); w_head = (front f); w_turn = f.fl_turn; w_panel =
  (conversation now hold0 f); w_air =
  (if before_end now ends then active else PL_nothing); w_left =
  ((fun a b -> if b = 0 then 0 else a / b) left scale); w_opening =
  (if welcomes p f listener then seconds o.of_opening else None); w_song =
  (seconds o.of_song); w_news = (seconds o.of_news); w_report =
  (seconds o.of_report); w_part = (seconds o.of_part); w_ambience =
  o.of_ambience; w_listener = listener }

type reading_rule =
| Ordinary
| Unslotted
| Chapter

(** val station_sound :
    playing -> reading_rule -> bool -> bool -> playing option **)

let station_sound air rule booked = function
| true ->
  (match rule with
   | Ordinary -> None
   | Unslotted -> None
   | Chapter -> Some PL_reading)
| false ->
  (match rule with
   | Ordinary -> Some air
   | Unslotted -> if booked then Some air else Some PL_reading
   | Chapter -> Some air)

(** val unmarked : bool -> bool -> bool -> bool -> bool -> playing **)

let unmarked news guest track spot filled =
  if news
  then PL_news
  else if guest
       then PL_panel
       else if track
            then PL_song
            else if (&&) spot filled then PL_timed else PL_queue

(** val book_sound : bool -> bool -> bool -> bool -> bool **)

let book_sound read intro track song =
  (||) ((||) read intro) ((&&) track song)

(** val stage_audio : bool -> bool -> bool -> bool -> bool -> bool -> bool **)

let stage_audio audio apple spotify video shown local_video =
  (||) ((||) ((||) ((||) audio apple) spotify) ((&&) video shown)) local_video
