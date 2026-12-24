
let __ = let rec f _ = Obj.repr f in Obj.repr f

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

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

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

type ('source, 'place, 'file) asked_for =
| A_page_of of 'source * 'place
| A_file_of of 'source * 'file
| A_piece

type ('place, 'file, 'rest) came =
| A_whole_page of 'place * bool * 'file list
| A_whole_file
| A_refusal
| Only_pieces of 'rest

type ('place, 'file) page = ('place * bool) * 'file list

type ('grant, 'place, 'file, 'rest) next =
| The_rest of 'rest
| The_first_page of 'grant
| The_page_after of 'grant * 'place
| The_file of 'grant * 'file

type 'place looked_back =
| Start_after of 'place
| Look_further of 'place list

(** val last_of : 'a1 list -> 'a1 option **)

let rec last_of = function
| [] -> None
| first :: rest ->
  (match last_of rest with
   | Some later -> Some later
   | None -> Some first)

(** val pages_of :
    ('a1 -> 'a1 -> bool) -> 'a1 -> (('a1, 'a2, 'a3) asked_for * ('a2, 'a3,
    'a4) came) list -> ('a2, 'a3) page list **)

let pages_of same_source =
  let rec pages_of0 whose = function
  | [] -> []
  | p :: later ->
    let (a, c) = p in
    (match a with
     | A_page_of (its, _) ->
       (match c with
        | A_whole_page (stopped, ended, names) ->
          if same_source its whose
          then ((stopped, ended), names) :: (pages_of0 whose later)
          else pages_of0 whose later
        | A_whole_file -> pages_of0 whose later
        | A_refusal -> pages_of0 whose later
        | Only_pieces _ -> pages_of0 whose later)
     | A_file_of (_, _) ->
       (match c with
        | A_whole_page (_, _, _) -> pages_of0 whose later
        | A_whole_file -> pages_of0 whose later
        | A_refusal -> pages_of0 whose later
        | Only_pieces _ -> pages_of0 whose later)
     | A_piece ->
       (match c with
        | A_whole_page (_, _, _) -> pages_of0 whose later
        | A_whole_file -> pages_of0 whose later
        | A_refusal -> pages_of0 whose later
        | Only_pieces _ -> pages_of0 whose later))
  in pages_of0

(** val refused_of :
    ('a1 -> 'a1 -> bool) -> 'a1 -> (('a1, 'a2, 'a3) asked_for * ('a2, 'a3,
    'a4) came) list -> 'a2 list **)

let refused_of same_source =
  let rec refused_of0 whose = function
  | [] -> []
  | p :: later ->
    let (a, c) = p in
    (match a with
     | A_page_of (its, from) ->
       (match c with
        | A_whole_page (_, _, _) -> refused_of0 whose later
        | A_whole_file -> refused_of0 whose later
        | A_refusal ->
          if same_source its whose
          then from :: (refused_of0 whose later)
          else refused_of0 whose later
        | Only_pieces _ -> refused_of0 whose later)
     | A_file_of (_, _) ->
       (match c with
        | A_whole_page (_, _, _) -> refused_of0 whose later
        | A_whole_file -> refused_of0 whose later
        | A_refusal -> refused_of0 whose later
        | Only_pieces _ -> refused_of0 whose later)
     | A_piece ->
       (match c with
        | A_whole_page (_, _, _) -> refused_of0 whose later
        | A_whole_file -> refused_of0 whose later
        | A_refusal -> refused_of0 whose later
        | Only_pieces _ -> refused_of0 whose later))
  in refused_of0

(** val unfinished :
    (('a1, 'a2, 'a3) asked_for * ('a2, 'a3, 'a4) came) list -> 'a4 option **)

let unfinished reads =
  let rec unfinished0 = function
  | [] -> None
  | p :: later ->
    let (_, c) = p in
    (match c with
     | A_whole_page (_, _, _) -> unfinished0 later
     | A_whole_file -> unfinished0 later
     | A_refusal -> unfinished0 later
     | Only_pieces which -> Some which)
  in unfinished0 reads

(** val is_that_file :
    ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> 'a1 -> 'a3 -> (('a1, 'a2,
    'a3) asked_for * ('a2, 'a3, 'a4) came) -> bool **)

let is_that_file same_source same_file whose which one =
  match fst one with
  | A_page_of (_, _) -> false
  | A_file_of (its, this) ->
    (&&) (same_source its whose) (same_file this which)
  | A_piece -> false

(** val was_asked_for :
    ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> 'a1 -> (('a1, 'a2, 'a3)
    asked_for * ('a2, 'a3, 'a4) came) list -> 'a3 -> bool **)

let was_asked_for same_source same_file whose reads which =
  existsb (is_that_file same_source same_file whose which) reads

(** val named_by : ('a1, 'a2) page -> 'a2 list **)

let named_by =
  snd

(** val next_of :
    ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a5 -> 'a1) -> (('a1,
    'a2, 'a3) asked_for * ('a2, 'a3, 'a4) came) list -> 'a5 -> ('a5, 'a2,
    'a3, 'a4) next option **)

let next_of same_source same_file name_of reads one =
  match last_of (pages_of same_source (name_of one) reads) with
  | Some p ->
    let (p0, _) = p in
    let (stopped, ended) = p0 in
    if ended
    then (match find (fun which ->
                  negb
                    (was_asked_for same_source same_file (name_of one) reads
                      which))
                  (flat_map named_by
                    (pages_of same_source (name_of one) reads)) with
          | Some which -> Some (The_file (one, which))
          | None -> None)
    else Some (The_page_after (one, stopped))
  | None -> Some (The_first_page one)

(** val next_among :
    ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a5 -> 'a1) -> (('a1,
    'a2, 'a3) asked_for * ('a2, 'a3, 'a4) came) list -> 'a5 list -> ('a5,
    'a2, 'a3, 'a4) next option **)

let next_among same_source same_file name_of reads granted =
  let rec next_among0 _ name_of0 reads0 = function
  | [] -> None
  | one :: others ->
    (match next_of same_source same_file name_of0 reads0 one with
     | Some found -> Some found
     | None -> next_among0 __ name_of0 reads0 others)
  in next_among0 __ name_of reads granted

(** val next_read :
    ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a5 -> 'a1) -> 'a5 list
    -> (('a1, 'a2, 'a3) asked_for * ('a2, 'a3, 'a4) came) list -> ('a5, 'a2,
    'a3, 'a4) next option **)

let next_read same_source same_file name_of granted reads =
  match unfinished reads with
  | Some which -> Some (The_rest which)
  | None -> next_among same_source same_file name_of reads granted

(** val look_back :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> 'a2 list -> bool
    -> (('a1, 'a2, 'a3) asked_for * ('a2, 'a3, 'a4) came) list -> 'a2
    looked_back **)

let look_back same_source same_place whose refused counts reads =
  match if counts then last_of (pages_of same_source whose reads) else None with
  | Some p ->
    let (p0, _) = p in
    let (stopped, _) = p0 in
    if existsb (same_place stopped) refused
    then Look_further (app (refused_of same_source whose reads) refused)
    else Start_after stopped
  | None -> Look_further (app (refused_of same_source whose reads) refused)
