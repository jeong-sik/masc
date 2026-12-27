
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

type status =
| Invited
| Committed
| On_air
| Completed
| Declined
| Released
| Superseded

(** val same_status : status -> status -> bool **)

let same_status a b =
  match a with
  | Invited ->
    (match b with
     | Invited -> true
     | Committed -> false
     | On_air -> false
     | Completed -> false
     | Declined -> false
     | Released -> false
     | Superseded -> false)
  | Committed ->
    (match b with
     | Invited -> false
     | Committed -> true
     | On_air -> false
     | Completed -> false
     | Declined -> false
     | Released -> false
     | Superseded -> false)
  | On_air ->
    (match b with
     | Invited -> false
     | Committed -> false
     | On_air -> true
     | Completed -> false
     | Declined -> false
     | Released -> false
     | Superseded -> false)
  | Completed ->
    (match b with
     | Invited -> false
     | Committed -> false
     | On_air -> false
     | Completed -> true
     | Declined -> false
     | Released -> false
     | Superseded -> false)
  | Declined ->
    (match b with
     | Invited -> false
     | Committed -> false
     | On_air -> false
     | Completed -> false
     | Declined -> true
     | Released -> false
     | Superseded -> false)
  | Released ->
    (match b with
     | Invited -> false
     | Committed -> false
     | On_air -> false
     | Completed -> false
     | Declined -> false
     | Released -> true
     | Superseded -> false)
  | Superseded ->
    (match b with
     | Invited -> false
     | Committed -> false
     | On_air -> false
     | Completed -> false
     | Declined -> false
     | Released -> false
     | Superseded -> true)

(** val holds : status -> bool **)

let holds = function
| Invited -> false
| Committed -> true
| On_air -> true
| Completed -> false
| Declined -> false
| Released -> false
| Superseded -> false

type shift = { sh_id : string; sh_channel : string; sh_start : int;
               sh_end : int; sh_title : string; sh_host : string;
               sh_status : status; sh_note : string; sh_roster : bool }

(** val meets : shift -> shift -> bool **)

let meets a b =
  (&&) ((<) a.sh_start b.sh_end) ((<) b.sh_start a.sh_end)

(** val clash : shift -> shift -> bool **)

let clash a b =
  (&&)
    ((&&)
      ((&&) ((&&) (holds a.sh_status) (holds b.sh_status))
        ((=) a.sh_host b.sh_host))
      (negb ((=) a.sh_channel b.sh_channel)))
    (meets a b)

(** val elsewhere : shift list -> shift -> shift option **)

let elsewhere book s =
  find (clash s) book

type booking =
| Refused of shift
| Known of shift
| Confirmed of shift * shift
| Assigned of shift

(** val same_programme : shift -> shift -> bool **)

let same_programme a b =
  (&&) ((&&) ((=) a.sh_host b.sh_host) ((=) a.sh_end b.sh_end))
    ((=) a.sh_title b.sh_title)

(** val says_the_same : shift -> shift -> bool **)

let says_the_same a b =
  (&&)
    ((&&) ((&&) (same_programme a b) (same_status a.sh_status b.sh_status))
      ((=) a.sh_note b.sh_note))
    (if a.sh_roster then b.sh_roster else negb b.sh_roster)

(** val confirmed : shift -> shift -> shift **)

let confirmed known asked =
  { sh_id = known.sh_id; sh_channel = known.sh_channel; sh_start =
    known.sh_start; sh_end = known.sh_end; sh_title = known.sh_title;
    sh_host = known.sh_host; sh_status = asked.sh_status; sh_note =
    asked.sh_note; sh_roster = asked.sh_roster }

(** val placed : shift list -> shift option -> shift -> booking **)

let placed book known asked =
  match elsewhere book asked with
  | Some other -> Refused other
  | None ->
    (match known with
     | Some k ->
       if (&&) ((&&) (holds k.sh_status) (holds asked.sh_status))
            (same_programme k asked)
       then Confirmed (k, (confirmed k asked))
       else Assigned asked
     | None -> Assigned asked)

(** val booked : shift list -> shift option -> shift -> booking **)

let booked book known asked =
  match known with
  | Some k ->
    if says_the_same k asked then Known k else placed book known asked
  | None -> placed book known asked

type moving =
| Not_theirs
| Busy of shift
| Moved of shift

(** val with_status : status -> string option -> shift -> shift **)

let with_status to0 note s =
  { sh_id = s.sh_id; sh_channel = s.sh_channel; sh_start = s.sh_start;
    sh_end = s.sh_end; sh_title = s.sh_title; sh_host = s.sh_host;
    sh_status = to0; sh_note =
    (match note with
     | Some n -> n
     | None -> s.sh_note);
    sh_roster = s.sh_roster }

(** val moved :
    shift list -> string option -> status -> string option -> shift -> moving **)

let moved book by_whom to0 note s =
  if match by_whom with
     | Some who -> (=) who s.sh_host
     | None -> true
  then (match elsewhere book (with_status to0 note s) with
        | Some other -> Busy other
        | None -> Moved (with_status to0 note s))
  else Not_theirs

type follow =
| Nothing
| Ends_its_words
| Resumes_its_programme
| Closes_its_channel

(** val follows : status -> status -> bool -> follow **)

let follows was to0 aired =
  match to0 with
  | Invited -> Nothing
  | Committed -> Nothing
  | On_air ->
    (match was with
     | Invited -> Resumes_its_programme
     | Committed -> Resumes_its_programme
     | On_air -> Nothing
     | Completed -> Resumes_its_programme
     | Declined -> Resumes_its_programme
     | Released -> Resumes_its_programme
     | Superseded -> Resumes_its_programme)
  | Completed -> Ends_its_words
  | Declined -> Nothing
  | Released ->
    (match was with
     | Invited -> Nothing
     | Committed -> Nothing
     | On_air -> if aired then Closes_its_channel else Nothing
     | Completed -> Nothing
     | Declined -> Nothing
     | Released -> Nothing
     | Superseded -> Nothing)
  | Superseded ->
    (match was with
     | Invited -> Nothing
     | Committed -> Nothing
     | On_air -> if aired then Closes_its_channel else Nothing
     | Completed -> Nothing
     | Declined -> Nothing
     | Released -> Nothing
     | Superseded -> Nothing)

(** val on_duty : int -> shift -> bool **)

let on_duty now s =
  (&&) ((&&) (holds s.sh_status) ((<=) s.sh_start now)) ((<) now s.sh_end)

(** val over : int -> shift -> bool **)

let over now s =
  (&&) (holds s.sh_status) ((<=) s.sh_end now)

(** val outstanding : int -> shift -> bool **)

let outstanding now s =
  match s.sh_status with
  | Invited -> (<) now s.sh_end
  | Committed -> (<) now s.sh_end
  | On_air -> (<) now s.sh_end
  | Completed -> false
  | Declined -> false
  | Released -> false
  | Superseded -> false

type noted = { nt_key : string; nt_open : bool }

(** val observes : int -> string -> noted option -> shift -> bool **)

let observes now key last s =
  match s.sh_status with
  | Invited -> false
  | Committed -> false
  | On_air ->
    (&&) ((&&) ((<=) s.sh_start now) ((<) now s.sh_end))
      (match last with
       | Some n -> negb ((&&) ((=) n.nt_key key) n.nt_open)
       | None -> true)
  | Completed -> false
  | Declined -> false
  | Released -> false
  | Superseded -> false

type past = { ps_status : status; ps_since : int }

type tenure = { tn_shift : shift; tn_booked : bool; tn_created : int;
                tn_updated : int; tn_before : past list;
                tn_observed : int option }

(** val invited : past -> bool **)

let invited p =
  match p.ps_status with
  | Invited -> true
  | Committed -> false
  | On_air -> false
  | Completed -> false
  | Declined -> false
  | Released -> false
  | Superseded -> false

(** val accepted_by : int -> past -> bool **)

let accepted_by moment p =
  (&&) (holds p.ps_status) ((<=) p.ps_since moment)

(** val present : tenure -> past **)

let present t =
  { ps_status = t.tn_shift.sh_status; ps_since = t.tn_updated }

(** val held_then : int -> tenure -> bool **)

let held_then moment t =
  (||)
    ((||) (negb (existsb invited t.tn_before))
      (existsb (accepted_by moment) ((present t) :: t.tn_before)))
    (match t.tn_observed with
     | Some seen -> (<=) seen moment
     | None -> false)

(** val held_at : string -> int -> bool -> tenure -> bool **)

let held_at host moment planned t =
  match t.tn_shift.sh_status with
  | Invited -> false
  | Committed ->
    (&&) ((=) t.tn_shift.sh_host host)
      (if t.tn_booked
       then (&&) ((<=) t.tn_created moment) (held_then moment t)
       else (||) ((<=) t.tn_created moment)
              ((&&) planned t.tn_shift.sh_roster))
  | On_air ->
    (&&) ((=) t.tn_shift.sh_host host)
      (if t.tn_booked
       then (&&) ((<=) t.tn_created moment) (held_then moment t)
       else (||) ((<=) t.tn_created moment)
              ((&&) planned t.tn_shift.sh_roster))
  | Completed ->
    (&&) ((=) t.tn_shift.sh_host host)
      (if t.tn_booked
       then (&&) ((<=) t.tn_created moment) (held_then moment t)
       else (||) ((<=) t.tn_created moment)
              ((&&) planned t.tn_shift.sh_roster))
  | Declined -> false
  | Released -> false
  | Superseded -> false

(** val decides : string -> shift -> shift -> bool **)

let decides host s was =
  match was.sh_status with
  | Invited -> false
  | Committed ->
    (&&) ((&&) ((=) was.sh_end s.sh_end) ((=) was.sh_title s.sh_title))
      ((=) was.sh_host host)
  | On_air ->
    (&&) ((&&) ((=) was.sh_end s.sh_end) ((=) was.sh_title s.sh_title))
      ((=) was.sh_host host)
  | Completed -> false
  | Declined -> false
  | Released ->
    (&&) ((&&) ((=) was.sh_end s.sh_end) ((=) was.sh_title s.sh_title))
      ((=) was.sh_host host)
  | Superseded -> true

(** val released_before : string -> shift -> shift list -> bool **)

let released_before host s before =
  match find (decides host s) before with
  | Some was -> same_status was.sh_status Released
  | None -> false

(** val released : string -> shift -> shift list -> bool **)

let released host s before =
  match s.sh_status with
  | Invited -> released_before host s before
  | Committed -> false
  | On_air -> false
  | Completed -> false
  | Declined -> released_before host s before
  | Released -> (||) ((=) s.sh_host host) (released_before host s before)
  | Superseded -> false

type answer =
| Awaited
| Accepted
| Turned_down
| Expired
| Cancelled

type offer = { of_host : string; of_answer : answer; of_updated : int;
               of_expires : int }

(** val is_accepted : offer -> bool **)

let is_accepted o =
  match o.of_answer with
  | Awaited -> false
  | Accepted -> true
  | Turned_down -> false
  | Expired -> false
  | Cancelled -> false

(** val passed_at : offer -> int option **)

let passed_at o =
  match o.of_answer with
  | Awaited -> None
  | Accepted -> None
  | Turned_down -> Some o.of_updated
  | Expired -> Some o.of_expires
  | Cancelled -> None

(** val passed_by : int -> offer -> bool **)

let passed_by moment o =
  match passed_at o with
  | Some passed -> (<=) passed moment
  | None -> false

(** val passed_after : int -> offer -> bool **)

let passed_after moment o =
  match passed_at o with
  | Some passed -> (<) moment passed
  | None -> false

(** val answered : answer -> int -> offer -> offer option **)

let answered to0 now o =
  match o.of_answer with
  | Awaited ->
    Some { of_host = o.of_host; of_answer = to0; of_updated = now;
      of_expires = o.of_expires }
  | Accepted -> None
  | Turned_down -> None
  | Expired -> None
  | Cancelled -> None

(** val lapsed : int -> offer -> bool **)

let lapsed now o =
  match o.of_answer with
  | Awaited -> (<=) o.of_expires now
  | Accepted -> false
  | Turned_down -> false
  | Expired -> false
  | Cancelled -> false

(** val asked_already : answer -> bool **)

let asked_already = function
| Awaited -> true
| Accepted -> false
| Turned_down -> true
| Expired -> true
| Cancelled -> false

type relief =
| Comes
| Nobody_comes
| Unanswered

(** val relief_from : string list -> int -> int -> offer list -> relief **)

let relief_from roster told boundary offers =
  if existsb is_accepted offers
  then Comes
  else if (&&)
            (forallb (fun host ->
              existsb (fun o ->
                (&&) ((=) o.of_host host) (passed_by boundary o)) offers)
              roster)
            (existsb (fun o ->
              (&&)
                ((&&) (existsb ((=) o.of_host) roster) (passed_by boundary o))
                (passed_after told o))
              offers)
       then Nobody_comes
       else Unanswered

type slot = { sl_start : int; sl_end : int; sl_title : string;
              sl_host : string option; sl_open : bool; sl_empty : bool;
              sl_reads : bool }

(** val regular : bool -> string list -> string -> bool **)

let regular free roster who =
  (||) free (existsb ((=) who) roster)

(** val may_cover : bool -> string list -> string list -> string -> bool **)

let may_cover free roster subs who =
  (||) (regular free roster who) (existsb ((=) who) subs)

(** val airing : slot -> bool **)

let airing t =
  (&&) t.sl_open (negb t.sl_empty)

(** val hosted : slot -> bool **)

let hosted t =
  (&&) (airing t) (negb t.sl_reads)

(** val names : slot -> string -> bool **)

let names t who =
  match t.sl_host with
  | Some p -> (=) p who
  | None -> false

(** val of_slot : slot -> shift -> bool **)

let of_slot t s =
  (&&) ((&&) ((=) s.sh_start t.sl_start) ((=) s.sh_end t.sl_end))
    ((=) s.sh_title t.sl_title)

type timetable = string -> int -> slot option

(** val still_planned : timetable -> shift -> bool **)

let still_planned plan s =
  match plan s.sh_channel s.sh_start with
  | Some t ->
    (&&) ((&&) (hosted t) (of_slot t s))
      (if s.sh_roster then names t s.sh_host else true)
  | None -> false

(** val counts : slot -> shift -> bool **)

let counts t s =
  (&&) (of_slot t s)
    (match s.sh_status with
     | Invited -> true
     | Committed -> true
     | On_air -> if s.sh_roster then names t s.sh_host else true
     | Completed -> true
     | Declined -> true
     | Released -> true
     | Superseded -> false)

(** val expected : status -> bool **)

let expected = function
| Invited -> true
| Committed -> true
| On_air -> true
| Completed -> false
| Declined -> false
| Released -> false
| Superseded -> false

(** val without_presenter : shift -> shift **)

let without_presenter s =
  with_status Released (Some "presenter_removed") s

(** val without_programme : shift -> shift **)

let without_programme s =
  with_status Superseded (Some "programme_removed") s

(** val tidied : timetable -> (string -> bool) -> shift -> shift option **)

let tidied plan may s =
  if still_planned plan s
  then if may s.sh_host then None else Some (without_presenter s)
  else Some (without_programme s)

type microphone = { mc_host : string option; mc_shift : shift option }

(** val nobody : shift option -> microphone **)

let nobody s =
  { mc_host = None; mc_shift = s }

(** val promised : string -> slot -> string -> shift **)

let promised channel t p =
  { sh_id = ""; sh_channel = channel; sh_start = t.sl_start; sh_end =
    t.sl_end; sh_title = t.sl_title; sh_host = p; sh_status = Committed;
    sh_note = "scheduled"; sh_roster = true }

(** val by_timetable :
    timetable -> shift list -> string -> slot -> shift option -> microphone **)

let by_timetable plan book channel t s =
  match t.sl_host with
  | Some p ->
    (match elsewhere (filter (still_planned plan) book) (promised channel t p) with
     | Some _ -> nobody s
     | None -> { mc_host = (Some p); mc_shift = s })
  | None -> nobody s

(** val let_go : slot -> shift -> shift list -> bool **)

let let_go t s before =
  match t.sl_host with
  | Some p ->
    (||) (released p s before)
      ((&&) (same_status s.sh_status Declined) ((=) s.sh_host p))
  | None -> false

(** val by_shift :
    timetable -> shift list -> shift list -> string -> slot -> shift ->
    microphone **)

let by_shift plan book before channel t s =
  if holds s.sh_status
  then { mc_host = (Some s.sh_host); mc_shift = (Some s) }
  else if let_go t s before
       then nobody (Some s)
       else (match s.sh_status with
             | Invited -> by_timetable plan book channel t (Some s)
             | Committed -> by_timetable plan book channel t (Some s)
             | On_air -> by_timetable plan book channel t (Some s)
             | Completed -> by_timetable plan book channel t (Some s)
             | Declined -> by_timetable plan book channel t None
             | Released -> by_timetable plan book channel t None
             | Superseded -> by_timetable plan book channel t (Some s))

(** val still_here : (string -> bool) -> shift -> shift **)

let still_here may s =
  if (&&) (expected s.sh_status) (negb (may s.sh_host))
  then without_presenter s
  else s

(** val presents :
    timetable -> (string -> bool) -> shift list -> shift list -> string ->
    slot -> shift option -> microphone **)

let presents plan may book before channel t known =
  if hosted t
  then (match known with
        | Some k ->
          if counts t k
          then by_shift plan book before channel t (still_here may k)
          else by_timetable plan book channel t None
        | None -> by_timetable plan book channel t None)
  else nobody None

type entrance =
| Nobody_enters
| Goes_on
| Enters_anew of string
| Takes_it_up of shift

(** val entering : microphone -> entrance **)

let entering m =
  match m.mc_host with
  | Some p ->
    (match m.mc_shift with
     | Some s ->
       (match s.sh_status with
        | Invited -> Enters_anew p
        | Committed -> Takes_it_up s
        | On_air -> Goes_on
        | Completed -> Goes_on
        | Declined -> Enters_anew p
        | Released -> Enters_anew p
        | Superseded -> Goes_on)
     | None -> Enters_anew p)
  | None -> Nobody_enters

(** val opened : string -> slot -> string -> shift **)

let opened channel t p =
  with_status On_air None (promised channel t p)

type refusal =
| Is_over
| Was_let_go
| Is_held of string
| Is_confirmed
| Is_under_way
| Is_on_duty
| Is_elsewhere of string
| Is_planned_for of string
| Is_of of string
| Has_no_programme
| Has_changed
| Is_settled of status

type reply =
| Not_booked of refusal
| Has_it of shift
| Booked_as of status * bool

(** val running : int -> int -> int -> bool **)

let running from til now =
  (&&) ((<=) from now) ((<) now til)

(** val is_who : string option -> string -> bool **)

let is_who o who =
  match o with
  | Some p -> (=) p who
  | None -> false

(** val needs_a_yes : string option -> string -> bool **)

let needs_a_yes by_whom p =
  match by_whom with
  | Some who -> negb ((=) who p)
  | None -> false

(** val confirmed_as : int -> int -> int -> status **)

let confirmed_as from til now =
  if running from til now then On_air else Committed

(** val booked_status : string option -> string -> slot -> int -> status **)

let booked_status by_whom p t now =
  if needs_a_yes by_whom p
  then Invited
  else confirmed_as t.sl_start t.sl_end now

(** val finds : string -> string -> shift -> reply **)

let finds who p s =
  if (=) s.sh_host p
  then if (=) who p then Has_it s else Not_booked Is_confirmed
  else Not_booked (Is_held s.sh_host)

(** val late :
    string -> string -> slot -> int -> string option -> reply option **)

let late who p t now on_air =
  if (&&) ((<=) t.sl_start now) (negb ((&&) ((=) who p) (is_who on_air who)))
  then Some (Not_booked Is_under_way)
  else None

(** val was_let_go : string -> shift option -> shift list -> bool **)

let was_let_go who found before =
  match found with
  | Some s -> released who s before
  | None -> false

(** val stopped :
    string -> string -> slot -> int -> shift option -> shift list -> string
    option -> reply option **)

let stopped who p t now found before on_air =
  if (&&) ((=) who p) (was_let_go who found before)
  then Some (Not_booked Was_let_go)
  else (match found with
        | Some s ->
          if holds s.sh_status
          then Some (finds who p s)
          else late who p t now on_air
        | None -> late who p t now on_air)

(** val objection :
    string option -> string -> slot -> int -> shift option -> shift list ->
    string option -> reply option **)

let objection by_whom p t now found before on_air =
  match by_whom with
  | Some who -> stopped who p t now found before on_air
  | None -> None

(** val planned_for : string option -> string option -> string option **)

let planned_for by_whom host =
  match by_whom with
  | Some who ->
    (match host with
     | Some p -> if (=) p who then None else Some p
     | None -> None)
  | None -> None

(** val goes_on : status -> string -> microphone -> bool **)

let goes_on st p found =
  match found.mc_shift with
  | Some _ -> false
  | None -> (&&) (same_status st On_air) (is_who found.mc_host p)

(** val if_free :
    string option -> string -> status -> microphone -> string option -> reply **)

let if_free by_whom p st found = function
| Some channel -> Not_booked (Is_elsewhere channel)
| None ->
  (match planned_for by_whom found.mc_host with
   | Some q -> Not_booked (Is_planned_for q)
   | None -> Booked_as (st, (goes_on st p found)))

(** val made :
    string option -> string -> status -> microphone -> string option -> reply **)

let made by_whom p st found busy0 =
  if holds st then if_free by_whom p st found busy0 else Booked_as (st, false)

(** val to_book :
    string option -> string -> slot -> int -> microphone -> shift list ->
    string option -> string option -> reply **)

let to_book by_whom p t now found before on_air busy0 =
  if (<=) t.sl_end now
  then Not_booked Is_over
  else (match objection by_whom p t now found.mc_shift before on_air with
        | Some no -> no
        | None -> made by_whom p (booked_status by_whom p t now) found busy0)

type verdict =
| Cannot of refusal
| Becomes of status

(** val without_a_programme : shift -> refusal option **)

let without_a_programme s =
  if same_status s.sh_status Superseded then Some Has_no_programme else None

(** val no_right : string option -> shift -> refusal option **)

let no_right by_whom s =
  match by_whom with
  | Some who ->
    if (=) who s.sh_host
    then without_a_programme s
    else Some (Is_of s.sh_host)
  | None -> without_a_programme s

(** val may_say_yes : string option -> status -> bool **)

let may_say_yes by_whom st =
  match by_whom with
  | Some _ ->
    (match st with
     | Invited -> true
     | Committed -> true
     | On_air -> false
     | Completed -> false
     | Declined -> false
     | Released -> false
     | Superseded -> false)
  | None -> true

(** val on_offer : slot option -> shift -> bool **)

let on_offer t s =
  match t with
  | Some there -> (&&) (hosted there) (of_slot there s)
  | None -> false

(** val if_theirs : string option -> status -> verdict **)

let if_theirs busy0 st =
  match busy0 with
  | Some channel -> Cannot (Is_elsewhere channel)
  | None -> Becomes st

(** val to_accept :
    string option -> slot option -> bool -> int -> string option -> shift ->
    verdict **)

let to_accept by_whom t able now busy0 s =
  match no_right by_whom s with
  | Some why -> Cannot why
  | None ->
    if (<=) s.sh_end now
    then Cannot Is_over
    else if may_say_yes by_whom s.sh_status
         then if (&&) (on_offer t s) able
              then if_theirs busy0 (confirmed_as s.sh_start s.sh_end now)
              else Cannot Has_changed
         else Cannot (Is_settled s.sh_status)

(** val by_themselves : string option -> bool **)

let by_themselves = function
| Some _ -> true
| None -> false

(** val to_decline : string option -> shift -> verdict **)

let to_decline by_whom s =
  match no_right by_whom s with
  | Some why -> Cannot why
  | None ->
    if (&&) (by_themselves by_whom) (negb (same_status s.sh_status Invited))
    then Cannot (Is_settled s.sh_status)
    else Becomes Declined

(** val on_the_air : int -> shift -> bool **)

let on_the_air now s =
  (||) (same_status s.sh_status On_air) (running s.sh_start s.sh_end now)

(** val to_release : string option -> int -> shift -> verdict **)

let to_release by_whom now s =
  match no_right by_whom s with
  | Some why -> Cannot why
  | None ->
    if expected s.sh_status
    then if (&&) (by_themselves by_whom) (on_the_air now s)
         then Cannot Is_on_duty
         else Becomes Released
    else Cannot (Is_settled s.sh_status)

(** val listed : int -> int -> microphone -> string option **)

let listed til now m =
  match m.mc_shift with
  | Some s ->
    if (&&) (same_status s.sh_status Completed) ((<=) til now)
    then Some s.sh_host
    else m.mc_host
  | None -> m.mc_host

type position = { at_name : string; at_mic : microphone; at_enabled : 
                  bool; at_scheduled : bool; at_open : bool;
                  at_regular : bool; at_standby : bool; at_guest : bool;
                  at_elsewhere : bool; at_cover : bool }

type permission =
| Can_present
| Disabled
| Already_presenting
| Not_registered
| Unassigned
| Other_presenter of string

(** val owns_mic : position -> bool **)

let owns_mic p =
  match p.at_mic.mc_host with
  | Some who -> (=) who p.at_name
  | None -> false

(** val may_relieve : bool -> bool -> bool -> bool **)

let may_relieve host standby guest =
  (||) ((||) host standby) guest

(** val participant : bool -> bool -> bool -> bool -> bool **)

let participant host standby guest news =
  (||) (may_relieve host standby guest) news

(** val busy : position -> bool **)

let busy p =
  (||) p.at_elsewhere
    ((&&) ((&&) p.at_cover (negb (owns_mic p)))
      (may_relieve p.at_regular p.at_standby p.at_guest))

(** val eligible : position -> bool **)

let eligible p =
  (||) p.at_regular
    ((&&) ((&&) p.at_standby (owns_mic p))
      (match p.at_mic.mc_shift with
       | Some s -> holds s.sh_status
       | None -> false))

(** val assigned : position -> permission **)

let assigned p =
  match p.at_mic.mc_host with
  | Some who ->
    if (=) who p.at_name
    then Can_present
    else (match p.at_mic.mc_shift with
          | Some _ -> Other_presenter who
          | None -> if p.at_open then Can_present else Other_presenter who)
  | None ->
    (match p.at_mic.mc_shift with
     | Some _ -> Unassigned
     | None -> if p.at_scheduled then Unassigned else Can_present)

(** val authority : position option -> permission **)

let authority = function
| Some p ->
  if negb p.at_enabled
  then Disabled
  else if busy p
       then Already_presenting
       else if eligible p then assigned p else Not_registered
| None -> Can_present

(** val closing : int -> int -> int -> bool **)

let closing now cut window =
  (&&) ((<) now cut) ((<=) cut ((+) now window))

(** val to_cue : bool -> bool -> slot -> string option -> shift -> bool **)

let to_cue live scheduled t active s =
  (&&)
    ((&&) ((&&) ((&&) ((&&) live scheduled) (hosted t)) (of_slot t s))
      (same_status s.sh_status On_air))
    (is_who active s.sh_host)

(** val preparing : bool -> bool -> bool -> slot -> int -> int -> bool **)

let preparing live fresh scheduled t now window =
  (&&) ((&&) ((&&) ((&&) live fresh) scheduled) t.sl_open)
    (closing now t.sl_end window)

(** val still_ahead : shift option -> bool **)

let still_ahead = function
| Some s ->
  negb
    ((||) (same_status s.sh_status On_air)
      (same_status s.sh_status Completed))
| None -> true

(** val incoming :
    slot -> slot -> string option -> microphone -> string option **)

let incoming here there host next =
  if (&&) ((&&) ((=) here.sl_end there.sl_start) (hosted there))
       (still_ahead next.mc_shift)
  then (match next.mc_host with
        | Some p ->
          if (&&) (airing here) (is_who host p) then None else Some p
        | None -> None)
  else None

(** val private_line : bool -> bool -> string option -> string -> bool **)

let private_line mic back line expected0 =
  (&&) ((&&) mic back) (is_who line expected0)

(** val after_reading : (bool * int) option -> int option **)

let after_reading = function
| Some p -> let (b, since) = p in if b then Some since else None
| None -> None

type commitment =
| From_plan of string option
| From_record of string option

(** val at_handover : bool -> bool -> microphone -> commitment **)

let at_handover future ended m =
  let planned = From_plan (if future then m.mc_host else None) in
  (match m.mc_shift with
   | Some s ->
     (match s.sh_status with
      | Invited -> planned
      | Committed -> From_record m.mc_host
      | On_air -> From_record m.mc_host
      | Completed -> From_record (if ended then Some s.sh_host else m.mc_host)
      | Declined -> From_record m.mc_host
      | Released -> From_record m.mc_host
      | Superseded -> From_record m.mc_host)
   | None -> planned)

(** val always_busy : string list list -> string -> bool **)

let always_busy turns who =
  match turns with
  | [] -> false
  | _ :: _ -> forallb (fun turn -> existsb ((=) who) turn) turns

(** val available_for_relief :
    string list -> string list list -> string list -> string list **)

let available_for_relief excluded turns roster =
  filter (fun who ->
    (&&) (negb (existsb ((=) who) excluded)) (negb (always_busy turns who)))
    roster

(** val choose_relief :
    bool -> string list -> string list -> string option **)

let choose_relief pending excluded roster =
  if pending
  then None
  else (match available_for_relief excluded [] roster with
        | [] -> None
        | who :: _ -> Some who)
