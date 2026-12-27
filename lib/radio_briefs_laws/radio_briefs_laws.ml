
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
 end

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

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

type research =
| Nothing_yet
| Working
| Ready
| Called_off

type version = { vr_for : string; vr_number : int; vr_written : bool;
                 vr_research : research }

(** val own : string -> version -> bool **)

let own name v =
  (=) name v.vr_for

(** val current : string -> version list -> version option **)

let current name = function
| [] -> None
| v :: _ -> if (&&) (own name v) v.vr_written then Some v else None

(** val last_number : version list -> int **)

let last_number = function
| [] -> 0
| v :: _ -> v.vr_number

type plan =
| Prepared
| Withdrawn
| Missing

(** val plan_of : string -> version list -> plan **)

let plan_of name versions =
  match current name versions with
  | Some _ -> Prepared
  | None ->
    (match find (own name) versions with
     | Some v -> if v.vr_written then Missing else Withdrawn
     | None -> Missing)

(** val settled : research -> bool **)

let settled = function
| Nothing_yet -> false
| Working -> false
| Ready -> true
| Called_off -> true

(** val closes : string -> version -> bool **)

let closes name v =
  (||) ((||) (negb (own name v)) (negb v.vr_written)) (settled v.vr_research)

(** val commission : string -> version list -> int option **)

let commission name versions =
  match find (closes name) versions with
  | Some v -> if own name v then None else Some v.vr_number
  | None -> Some 0

type edit =
| Withdraws
| Leaves_the_sources
| Calls_off
| Brings of bool option

type refusal =
| Nothing_to_withdraw
| Not_the_editor
| Needs_a_mark

type outcome =
| Saves of version
| Refuses of refusal

(** val is_asked : string option -> string option -> bool **)

let is_asked asked author =
  match asked with
  | Some editor ->
    (match author with
     | Some name -> (=) editor name
     | None -> false)
  | None -> false

(** val research_now : string -> version list -> research **)

let research_now name versions =
  match current name versions with
  | Some v -> v.vr_research
  | None -> Nothing_yet

(** val carried : research -> research **)

let carried = function
| Nothing_yet -> Nothing_yet
| Working -> Working
| Ready -> Ready
| Called_off -> Nothing_yet

(** val numbered : string -> int -> bool -> research -> version **)

let numbered name n written r =
  { vr_for = name; vr_number = n; vr_written = written; vr_research = r }

(** val next : string -> version list -> bool -> research -> outcome **)

let next name versions written r =
  Saves (numbered name (Stdlib.Int.succ (last_number versions)) written r)

(** val save :
    string option -> string option -> string -> version list -> edit ->
    outcome **)

let save asked author name versions = function
| Withdraws ->
  (match current name versions with
   | Some _ -> next name versions false Nothing_yet
   | None ->
     (match asked with
      | Some _ -> next name versions false Nothing_yet
      | None -> Refuses Nothing_to_withdraw))
| Leaves_the_sources ->
  next name versions true (carried (research_now name versions))
| Calls_off -> next name versions true Called_off
| Brings still_working ->
  (match still_working with
   | Some b ->
     if b
     then if is_asked asked author
          then next name versions true Working
          else Refuses Not_the_editor
     else next name versions true Ready
   | None ->
     (match research_now name versions with
      | Nothing_yet -> next name versions true Ready
      | Working -> Refuses Needs_a_mark
      | Ready -> next name versions true Ready
      | Called_off -> next name versions true Ready))

(** val songs_first : bool -> int option -> int -> int option **)

let songs_first alone said earlier =
  match said with
  | Some songs -> if (||) alone ((=) songs 0) then Some songs else None
  | None -> if (||) alone ((=) earlier 0) then Some earlier else None

(** val is_a_part : int -> int -> int -> bool **)

let is_a_part start past whole =
  (&&) ((&&) ((<) start past) ((<=) past whole))
    ((||) ((<) 0 start) ((<) past whole))

type desk = { dk_start : int; dk_commission : string }

(** val edition_of : string -> (string * string) list -> string option **)

let edition_of commission0 editions =
  match find (fun e -> (=) commission0 (fst e)) editions with
  | Some e -> Some (snd e)
  | None -> None

(** val asked_now :
    string -> (string * string) list -> desk option list -> (desk * string)
    option **)

let asked_now unused editions = function
| [] -> None
| o :: _ ->
  (match o with
   | Some d ->
     (match edition_of d.dk_commission editions with
      | Some e -> Some (d, e)
      | None -> Some (d, unused))
   | None -> None)

(** val asked_before :
    (string * string) list -> desk option list -> (desk * string) list **)

let asked_before editions = function
| [] -> []
| _ :: later ->
  flat_map (fun place ->
    match place with
    | Some d ->
      (match edition_of d.dk_commission editions with
       | Some e -> (d, e) :: []
       | None -> [])
    | None -> []) later

(** val occurrence : bool -> bool -> int -> int -> bool **)

let occurrence current_settings hosted start actual =
  (&&) ((&&) current_settings hosted) ((=) start actual)

(** val assignment :
    string option -> string -> string option -> string option **)

let assignment scheduled host booking =
  if is_asked scheduled (Some host) then None else booking

(** val editor_line : bool -> bool -> bool **)

let editor_line =
  (&&)

(** val active_desk : bool -> int -> int -> bool **)

let active_desk live first start =
  (&&) live ((=) first start)

type access =
| Ended
| Outside_team
| May_edit

(** val open_to_edit :
    int -> int -> bool -> string option -> string -> access **)

let open_to_edit now past newsroom actor host =
  if (<) now past
  then (match actor with
        | Some name ->
          if (||) newsroom ((=) name host) then May_edit else Outside_team
        | None -> May_edit)
  else Ended

(** val unavailable : (string -> bool) -> string list -> string list **)

let unavailable known songs =
  filter (fun id -> negb (known id)) songs

(** val planning : bool -> bool -> bool **)

let planning =
  (&&)

(** val production_day : bool -> bool -> bool -> bool **)

let production_day live fresh editor =
  (&&) (planning live fresh) editor

(** val still_ahead : int -> int -> bool -> bool -> bool **)

let still_ahead begun first heartbeat observed =
  (&&) ((&&) ((<) begun first) (negb heartbeat)) (negb observed)

(** val in_day : int -> int -> int -> int -> bool **)

let in_day first past start finish =
  (&&) ((&&) ((<=) first start) ((<) start finish)) ((<=) finish past)

type consultation =
| Private_plan
| No_plan
| Read_plan

(** val consult : bool -> bool -> bool -> bool -> bool -> consultation **)

let consult operator assigned member current_settings enabled =
  if (||) operator ((&&) assigned member)
  then if (&&) ((&&) current_settings enabled) member
       then Read_plan
       else No_plan
  else Private_plan

(** val remind : bool -> int -> bool **)

let remind eligible missing =
  (&&) eligible ((<) 0 missing)

type research_status =
| Unassigned
| Assigned
| In_progress

(** val progress : bool -> bool -> research -> research_status **)

let progress active asked evidence =
  if (&&) active asked
  then (match evidence with
        | Nothing_yet -> Assigned
        | Working -> In_progress
        | Ready -> Unassigned
        | Called_off -> Unassigned)
  else Unassigned

(** val may_read_brief : bool -> bool -> bool -> bool -> bool -> bool **)

let may_read_brief operator newsroom host guest busy =
  (||) ((||) ((||) operator newsroom) host) ((&&) guest (negb busy))

(** val include_guest : bool -> bool -> bool -> bool **)

let include_guest excluded busy repeated =
  negb ((||) ((||) excluded busy) repeated)
