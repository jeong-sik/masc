
val negb : bool -> bool

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type 'i details = { de_artist : string; de_title : string; de_seconds : 
                    int; de_channel : string option; de_tags : string list;
                    de_isrc : 'i option; de_album : string option;
                    de_year : int option; de_file : string option }

val newer : 'a1 option -> 'a1 option -> 'a1 option

val updated : bool -> 'a1 details -> 'a1 details -> 'a1 details

type source =
| Apple_music
| Spotify
| Youtube
| Soundcloud
| Vault
| Local

val same_source : source -> source -> bool

val is_file : source -> bool

type take = { tk_id : string; tk_source : source; tk_seconds : int;
              tk_pin : string option }

val named : string list -> take -> bool

val lasts : int -> take -> bool

val declared : take -> take list list -> take list

val linked : string list -> source list -> take list -> take list

val others : string list -> take -> take list list -> take list -> take list

val playable : string list -> (take -> bool) -> take -> bool

val with_source : source list -> take -> source list

val gather : (take -> bool) -> source list -> take list -> source list

val settled : take list -> take list list -> take list list

val own_ready : bool -> (take -> bool) -> take -> bool

val automatic :
  bool -> string list -> (take -> bool) -> take -> take list list -> take
  list -> source list

type outcome =
| Linked
| Alone
| Unanswered

val rests : outcome -> int

val ask_again : int -> outcome -> int -> bool

val looked_for : ('a1 -> bool) -> 'a1 list -> 'a1 list

type rank =
| Whole
| Every_word
| Words of int

val found_words : bool list -> int

val word_rank : bool list -> rank option

val rank_of : bool -> bool list -> rank option

val before : rank -> rank -> bool
