
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val length : 'a1 list -> int **)

let length x =
  let rec length0 = function
  | [] -> 0
  | _ :: l' -> Stdlib.Int.succ (length0 l')
  in length0 x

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

(** val asks : bool -> int -> int -> bool **)

let asks changed due now =
  (||) changed ((<=) due now)

(** val rest : int -> int -> int -> int -> int **)

let rest shortest longest due now =
  Stdlib.Int.max shortest
    (Stdlib.Int.min longest
      ((fun a b -> if a <= b then 0 else a - b) due now))

type 'item call =
| Present of 'item list
| Review of 'item list
| Silent

(** val presenter_hears : 'a1 list -> 'a1 call list **)

let presenter_hears fresh = match fresh with
| [] -> []
| _ :: _ -> (Present fresh) :: []

(** val desk_reviews : 'a1 list -> 'a1 call list **)

let desk_reviews items = match items with
| [] -> []
| _ :: _ -> (Review items) :: []

(** val desk_hears :
    bool option -> 'a1 list -> 'a1 list -> bool -> 'a1 call list **)

let desk_hears desk waiting fresh silent =
  match desk with
  | Some is_new ->
    app (desk_reviews (if is_new then waiting else fresh))
      (if silent then Silent :: [] else [])
  | None -> []

(** val tells :
    bool option -> 'a1 list -> 'a1 list -> bool -> 'a1 call list **)

let tells desk waiting fresh silent =
  app (presenter_hears fresh) (desk_hears desk waiting fresh silent)

type standing =
| Needs_owner
| Waits
| Goes
| Over
| Passes_on

(** val for_presenter : bool -> bool -> bool -> bool -> bool -> standing **)

let for_presenter readable enabled undecided anybody theirs =
  if readable
  then if (&&) enabled undecided
       then if anybody then if theirs then Goes else Passes_on else Waits
       else Over
  else Waits

type matter =
| News of bool
| Silence of bool * bool option

(** val still_so : matter -> bool **)

let still_so = function
| News undecided -> undecided
| Silence (today, _) -> today

(** val as_it_is_now : matter -> standing **)

let as_it_is_now = function
| News _ -> Goes
| Silence (_, checked) ->
  (match checked with
   | Some silent -> if silent then Goes else Over
   | None -> Waits)

(** val for_another : matter -> standing **)

let for_another = function
| News _ -> Passes_on
| Silence (_, _) -> Over

(** val for_editor : bool -> bool -> bool -> matter -> standing **)

let for_editor theirs readable taken m =
  if still_so m
  then if theirs
       then if readable
            then if taken then as_it_is_now m else for_another m
            else Waits
       else for_another m
  else Over

type assignment =
| Elsewhere
| Damaged
| Closed_channel
| Microphone of bool * bool * bool * bool * bool
| News_desk of bool * bool * bool * matter

(** val standing_of : bool -> assignment -> standing **)

let standing_of playing = function
| Elsewhere -> Needs_owner
| Damaged -> Waits
| Closed_channel -> Over
| Microphone (readable, enabled, undecided, anybody, theirs) ->
  if playing
  then for_presenter readable enabled undecided anybody theirs
  else Over
| News_desk (theirs, readable, taken, m) ->
  if playing then for_editor theirs readable taken m else Over

type 'job lookup = { lk_job : 'job; lk_until : int; lk_over : bool }

type 'job look =
| Has of 'job lookup
| Starts
| Busy

(** val read_again : int -> int -> int -> int **)

let read_again expires interval now =
  Stdlib.Int.min expires ((+) now interval)

(** val kept : int -> 'a1 lookup list -> 'a1 lookup list **)

let kept now pages =
  filter (fun page -> (<) now page.lk_until) pages

(** val running : 'a1 lookup list -> int **)

let running pages =
  length (filter (fun page -> negb page.lk_over) pages)

(** val looks : ('a1 -> bool) -> int -> 'a1 lookup list -> 'a1 look **)

let looks is_it most pages =
  match find (fun page -> is_it page.lk_job) pages with
  | Some page -> Has page
  | None -> if (<) (running pages) most then Starts else Busy

type reader =
| Counts_only
| Booth
| Editorial

(** val readership : bool -> bool -> bool -> bool -> reader **)

let readership operator current member presenting =
  if (||) operator ((&&) current member)
  then Editorial
  else if (&&) current presenting then Booth else Counts_only

(** val may_check : reader -> bool -> bool -> bool -> bool **)

let may_check who current enabled readable =
  match who with
  | Counts_only -> false
  | Booth -> (&&) ((&&) current enabled) readable
  | Editorial -> (&&) ((&&) current enabled) readable

(** val display_until : bool -> bool -> int -> int -> int option **)

let display_until same free stop expires =
  if (&&) same free then Some (Stdlib.Int.min stop expires) else None
