
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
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

type kind =
| Bulletin
| Spot
| Pitch
| Schedule_note

type state =
| Pending
| Approved
| Queued
| Aired
| Dismissed
| Expired

(** val undecided : state -> bool **)

let undecided = function
| Pending -> true
| Approved -> true
| Queued -> false
| Aired -> false
| Dismissed -> false
| Expired -> false

(** val is_open : state -> bool **)

let is_open = function
| Pending -> true
| Approved -> true
| Queued -> true
| Aired -> false
| Dismissed -> false
| Expired -> false

(** val aired : state -> bool **)

let aired = function
| Pending -> false
| Approved -> false
| Queued -> false
| Aired -> true
| Dismissed -> false
| Expired -> false

(** val airs : state -> bool **)

let airs = function
| Pending -> false
| Approved -> false
| Queued -> true
| Aired -> false
| Dismissed -> false
| Expired -> false

(** val stops : state -> bool **)

let stops = function
| Pending -> false
| Approved -> false
| Queued -> true
| Aired -> true
| Dismissed -> false
| Expired -> false

(** val moves : state -> state -> bool **)

let moves to0 from =
  (&&) (undecided from)
    (match to0 with
     | Pending -> false
     | Approved -> true
     | Queued -> true
     | Aired -> true
     | Dismissed -> true
     | Expired -> false)

type credit = { cr_source : string; cr_publisher : string; cr_until : int }

(** val same_feed : credit -> credit -> bool **)

let same_feed a b =
  (=) a.cr_source b.cr_source

(** val one_of : string list -> credit -> bool **)

let one_of names c =
  existsb ((=) c.cr_source) names

(** val in_time : int -> credit -> bool **)

let in_time now c =
  (<) now c.cr_until

(** val longer : credit option -> credit -> credit option **)

let longer best c =
  match best with
  | Some b -> if (<) b.cr_until c.cr_until then Some c else Some b
  | None -> Some c

(** val longest : credit option -> credit list -> credit option **)

let rec longest best = function
| [] -> best
| c :: rest -> longest (longer best c) rest

(** val credited :
    string list option -> credit -> credit list -> credit option **)

let credited allowed own others =
  match allowed with
  | Some names ->
    longest (if one_of names own then Some own else None)
      (filter (one_of names) others)
  | None -> Some own

(** val until_of : credit option -> int option **)

let until_of = function
| Some c -> Some c.cr_until
| None -> None

(** val deadline : int -> kind -> int option -> int -> int option **)

let deadline lasts k until created =
  match k with
  | Bulletin ->
    (match until with
     | Some t -> Some t
     | None -> Some ((+) created lasts))
  | Spot -> None
  | Pitch -> None
  | Schedule_note -> None

(** val over : int -> int option -> bool **)

let over now = function
| Some t -> (<=) t now
| None -> false

type story = { st_kind : kind; st_state : state; st_created : int;
               st_own : credit option; st_others : credit list }

(** val lapses : int -> int -> credit option -> story -> bool **)

let lapses lasts now own st =
  over now (deadline lasts st.st_kind (until_of own) st.st_created)

(** val seen :
    int -> int -> string list option -> story -> state * credit option **)

let seen lasts now allowed st =
  if is_open st.st_state
  then (match st.st_own with
        | Some own ->
          (match credited allowed own st.st_others with
           | Some c ->
             if lapses lasts now (Some c) st
             then (Expired, (Some c))
             else (st.st_state, (Some c))
           | None -> (Dismissed, (Some own)))
        | None ->
          if lapses lasts now None st
          then (Expired, None)
          else (st.st_state, None))
  else (st.st_state, st.st_own)

type fate =
| Stays
| Credited of credit
| Ends

(** val retires : int -> int -> string list option -> story -> fate **)

let retires lasts now allowed st =
  if (&&) (is_open st.st_state) (lapses lasts now st.st_own st)
  then (match st.st_own with
        | Some own ->
          (match credited allowed own st.st_others with
           | Some c -> if in_time now c then Credited c else Ends
           | None -> Ends)
        | None -> Ends)
  else Stays

(** val follows : int -> string list -> credit -> credit list -> fate **)

let follows now names own others =
  match credited (Some names) own others with
  | Some c ->
    if in_time now c
    then if same_feed own c then Stays else Credited c
    else if one_of names own then Stays else Ends
  | None -> Ends

(** val gives_up : string list -> string list -> bool **)

let gives_up names sources =
  negb (existsb (fun name -> existsb ((=) name) sources) names)

type lead = { ld_id : string; ld_state : state; ld_published : int;
              ld_long : bool; ld_own : credit; ld_others : credit list }

(** val offered : int -> string list option -> lead -> credit option **)

let offered now allowed l =
  if (&&) (undecided l.ld_state) ((<=) l.ld_published now)
  then (match credited allowed l.ld_own l.ld_others with
        | Some c -> if in_time now c then Some c else None
        | None -> None)
  else None

(** val without : string -> string list -> string list **)

let without name names =
  filter (fun other -> negb ((=) name other)) names

(** val one_each : int -> string list -> lead list -> (lead * credit) list **)

let rec one_each now names = function
| [] -> []
| l :: rest ->
  if l.ld_long
  then one_each now names rest
  else (match offered now (Some names) l with
        | Some c -> (l, c) :: (one_each now (without c.cr_source names) rest)
        | None -> one_each now names rest)

type pick = { pk_editor : string option; pk_checked : int; pk_from : 
              int; pk_until : int }

(** val by_editor : string option -> pick -> bool **)

let by_editor editor p =
  match p.pk_editor with
  | Some name ->
    (match editor with
     | Some wanted -> (=) name wanted
     | None -> false)
  | None -> true

(** val recommended : int -> string option -> state -> pick -> bool **)

let recommended now editor s p =
  match s with
  | Pending -> false
  | Approved ->
    (&&)
      ((&&) ((&&) (by_editor editor p) ((<=) p.pk_checked now))
        ((<=) p.pk_from now))
      ((<) now p.pk_until)
  | Queued -> false
  | Aired -> false
  | Dismissed -> false
  | Expired -> false

type copy = { cp_credit : credit; cp_title : string; cp_published : int }

(** val current : int -> copy -> bool **)

let current now c =
  (&&) ((<=) c.cp_published now) (in_time now c.cp_credit)

(** val nobody : copy list -> bool **)

let nobody = function
| [] -> true
| _ :: _ -> false

(** val same_instant : int list -> bool **)

let same_instant = function
| [] -> true
| t :: rest -> forallb ((=) t) rest

(** val headline : copy list -> string option **)

let headline = function
| [] -> None
| c :: rest ->
  if forallb (fun d -> (=) c.cp_title d.cp_title) rest
  then Some c.cp_title
  else None

(** val agreed : int list -> copy list -> string option **)

let agreed times live =
  if same_instant times then headline live else None

type dispute = { ds_published : int; ds_withdrawn : bool }

type standing = { sd_state : state; sd_held : bool; sd_title : string;
                  sd_until : int; sd_published : int; sd_former : string list }

type known =
| Unknown
| First_disputed of dispute
| Known of standing

type verdict =
| Ignore
| Repeat
| Correct
| Open_dispute
| Keep_dispute
| Hold of bool
| First
| Replace of bool
| Confirm

(** val reissues : bool -> bool -> standing -> verdict **)

let reissues on_air complete l =
  if (&&) on_air complete
  then Replace (negb l.sd_held)
  else Hold (negb l.sd_held)

(** val rewrites : bool -> bool -> standing -> string -> verdict **)

let rewrites on_air complete l title =
  if (=) title l.sd_title
  then if aired l.sd_state
       then Ignore
       else if l.sd_held
            then reissues on_air complete l
            else if on_air then Confirm else Ignore
  else if aired l.sd_state
       then Correct
       else if existsb ((=) title) l.sd_former
            then Repeat
            else reissues on_air complete l

(** val revises :
    bool -> bool -> standing -> int list -> copy list -> verdict **)

let revises on_air complete l times live =
  match agreed (l.sd_published :: times) live with
  | Some title -> rewrites on_air complete l title
  | None ->
    if (&&) (same_instant (l.sd_published :: times)) (nobody live)
    then Ignore
    else if aired l.sd_state then Correct else Hold (negb l.sd_held)

(** val usable : int -> standing -> bool **)

let usable now l =
  (||) (aired l.sd_state)
    ((&&) ((||) l.sd_held (is_open l.sd_state)) ((<) now l.sd_until))

(** val reconciles :
    int -> bool -> bool -> known -> int list -> copy list -> verdict **)

let reconciles now on_air complete k times live =
  match k with
  | Unknown ->
    if (&&) on_air (negb (nobody live))
    then (match agreed times live with
          | Some _ -> First
          | None -> Open_dispute)
    else Ignore
  | First_disputed d ->
    if (&&) ((&&) on_air (negb (nobody live))) (negb d.ds_withdrawn)
    then (match agreed (d.ds_published :: times) live with
          | Some _ -> if complete then First else Keep_dispute
          | None -> Keep_dispute)
    else Ignore
  | Known l ->
    if usable now l then revises on_air complete l times live else Ignore

(** val judges : int -> bool -> bool -> known -> copy list -> verdict **)

let judges now on_air complete k copies =
  let heard =
    match k with
    | Unknown -> false
    | First_disputed _ -> false
    | Known l -> aired l.sd_state
  in
  reconciles now on_air complete k (map (fun c -> c.cp_published) copies)
    (filter (fun c -> (||) heard (current now c)) copies)

(** val earlier : int -> int -> int **)

let earlier a b =
  if (<=) a b then a else b

(** val bounded : credit list -> credit -> credit **)

let bounded bounds c =
  match find (same_feed c) bounds with
  | Some b ->
    { cr_source = c.cr_source; cr_publisher = c.cr_publisher; cr_until =
      (earlier b.cr_until c.cr_until) }
  | None -> c

(** val edition : int -> credit -> credit list -> copy list -> credit list **)

let edition now own others live =
  filter (in_time now)
    (map (bounded (own :: others)) (map (fun c -> c.cp_credit) live))

(** val another : credit -> int -> copy -> bool **)

let another own published c =
  (&&) (negb (same_feed own c.cp_credit)) ((=) c.cp_published published)

(** val joins : credit -> int -> copy list -> credit list **)

let joins own published live =
  map (fun c -> c.cp_credit) (filter (another own published) live)

(** val station_words :
    story -> bool -> bool -> string option -> string option **)

let station_words st staff held words =
  match st.st_kind with
  | Bulletin ->
    (match st.st_state with
     | Pending -> None
     | Approved ->
       (match st.st_own with
        | Some _ -> None
        | None -> if (&&) staff (negb held) then words else None)
     | Queued -> None
     | Aired -> None
     | Dismissed -> None
     | Expired -> None)
  | Spot -> None
  | Pitch -> None
  | Schedule_note -> None

type reading =
| Read_now
| Record_again
| Leave_out

(** val reading_for : bool -> bool -> bool -> reading **)

let reading_for ready fits may_record =
  if ready
  then if fits then Read_now else Leave_out
  else if may_record then Record_again else Leave_out

(** val current_notice : bool -> bool -> bool **)

let current_notice =
  (&&)

(** val as_aired :
    string list -> int -> bool -> bool -> bool -> credit -> bool **)

let as_aired names now whole checked corrected original =
  (&&)
    ((&&)
      ((&&) (current_notice whole (in_time now original))
        (one_of names original))
      checked)
    (negb corrected)

type publication =
| Retired_copy
| Not_yet_published
| May_read

(** val for_script : bool -> bool -> state -> publication **)

let for_script same published effective =
  if (&&) same (undecided effective)
  then if published then May_read else Not_yet_published
  else Retired_copy
