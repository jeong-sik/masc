
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val app : 'a1 list -> 'a1 list -> 'a1 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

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

val last_of : 'a1 list -> 'a1 option

val pages_of :
  ('a1 -> 'a1 -> bool) -> 'a1 -> (('a1, 'a2, 'a3) asked_for * ('a2, 'a3, 'a4)
  came) list -> ('a2, 'a3) page list

val refused_of :
  ('a1 -> 'a1 -> bool) -> 'a1 -> (('a1, 'a2, 'a3) asked_for * ('a2, 'a3, 'a4)
  came) list -> 'a2 list

val unfinished :
  (('a1, 'a2, 'a3) asked_for * ('a2, 'a3, 'a4) came) list -> 'a4 option

val is_that_file :
  ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> 'a1 -> 'a3 -> (('a1, 'a2,
  'a3) asked_for * ('a2, 'a3, 'a4) came) -> bool

val was_asked_for :
  ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> 'a1 -> (('a1, 'a2, 'a3)
  asked_for * ('a2, 'a3, 'a4) came) list -> 'a3 -> bool

val named_by : ('a1, 'a2) page -> 'a2 list

val next_of :
  ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a5 -> 'a1) -> (('a1, 'a2,
  'a3) asked_for * ('a2, 'a3, 'a4) came) list -> 'a5 -> ('a5, 'a2, 'a3, 'a4)
  next option

val next_among :
  ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a5 -> 'a1) -> (('a1, 'a2,
  'a3) asked_for * ('a2, 'a3, 'a4) came) list -> 'a5 list -> ('a5, 'a2, 'a3,
  'a4) next option

val next_read :
  ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a5 -> 'a1) -> 'a5 list ->
  (('a1, 'a2, 'a3) asked_for * ('a2, 'a3, 'a4) came) list -> ('a5, 'a2, 'a3,
  'a4) next option

val look_back :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> 'a2 list -> bool ->
  (('a1, 'a2, 'a3) asked_for * ('a2, 'a3, 'a4) came) list -> 'a2 looked_back
