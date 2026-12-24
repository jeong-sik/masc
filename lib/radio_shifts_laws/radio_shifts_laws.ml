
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
