
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

type comparison =
| Eq
| Lt
| Gt

val add : int -> int -> int

module Pos :
 sig
  val succ : int -> int

  val add : int -> int -> int

  val add_carry : int -> int -> int

  val pred_double : int -> int

  type mask =
  | IsNul
  | IsPos of int
  | IsNeg

  val succ_double_mask : mask -> mask

  val double_mask : mask -> mask

  val double_pred_mask : int -> mask

  val sub_mask : int -> int -> mask

  val sub_mask_carry : int -> int -> mask

  val mul : int -> int -> int

  val compare_cont : comparison -> int -> int -> comparison

  val compare : int -> int -> comparison

  val eqb : int -> int -> bool

  val iter_op : ('a1 -> 'a1 -> 'a1) -> int -> 'a1 -> 'a1

  val to_nat : int -> int

  val of_succ_nat : int -> int
 end

module Coq_Pos :
 sig
  val succ : int -> int

  val add : int -> int -> int

  val add_carry : int -> int -> int

  val mul : int -> int -> int
 end

module N :
 sig
  val succ_double : int -> int

  val double : int -> int

  val sub : int -> int -> int

  val compare : int -> int -> comparison

  val leb : int -> int -> bool

  val pos_div_eucl : int -> int -> int * int

  val add : int -> int -> int

  val mul : int -> int -> int

  val eqb : int -> int -> bool

  val ltb : int -> int -> bool

  val min : int -> int -> int

  val max : int -> int -> int

  val div_eucl : int -> int -> int * int

  val div : int -> int -> int

  val modulo : int -> int -> int

  val to_nat : int -> int

  val of_nat : int -> int
 end

module Z :
 sig
  val double : int -> int

  val succ_double : int -> int

  val pred_double : int -> int

  val pos_sub : int -> int -> int

  val add : int -> int -> int

  val opp : int -> int

  val sub : int -> int -> int

  val mul : int -> int -> int

  val compare : int -> int -> comparison

  val leb : int -> int -> bool

  val ltb : int -> int -> bool

  val max : int -> int -> int

  val min : int -> int -> int

  val of_N : int -> int

  val to_N : int -> int
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val seq : int -> int -> int list

val rev_append : 'a1 list -> 'a1 list -> 'a1 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type table =
| Sdta
| Pdta
| Smpl
| Shdr
| Inst
| Ibag
| Igen
| Imod
| Phdr
| Pbag
| Pgen
| Pmod

type refusal =
| Not_a_font
| Too_large
| Cut_short
| Lacks of table
| Breaks of table
| Compressed

type 'a answer =
| Takes of 'a
| Refuses of refusal

val and_then : 'a1 answer -> ('a1 -> 'a2 answer) -> 'a2 answer

val or_refuse : refusal -> 'a1 option -> 'a1 answer

type span = { from : int; till : int }

type header = { begins : int; ends : int; turns_from : int; turns_at : 
                int; speed : int; root : int; tuning : int; kind : int }

type mover = { source : int; target : int; amount : int; scaled_by : 
               int; transform : int }

type zone = { settings : (int * int) list; movers : mover list }

type zones = { for_all : zone list; single : (int * zone) list }

type preset = { bank : int; program : int; parts : zones }

type font = { sound_at : int; sound_size : int; headers : header list;
              instruments : zones list; presets : preset list }

val byte_size : int

val word_size : int

val half_word : int

val half_byte : int

val signed : int -> int

val signed_byte : int -> int

val too_large : int

val most_upper : int

val riff : int * int

val sfbk : int * int

val list_name : int * int

val sdta : int * int

val pdta : int * int

val smpl : int * int

val shdr : int * int

val inst : int * int

val ibag : int * int

val igen : int * int

val imod : int * int

val phdr : int * int

val pbag : int * int

val pgen : int * int

val pmod : int * int

val written : table -> int * int

val start_fine : int

val end_fine : int

val turn_from_fine : int

val turn_at_fine : int

val start_coarse : int

val end_coarse : int

val names_instrument : int

val key_range : int

val velocity_range : int

val turn_from_coarse : int

val turn_at_coarse : int

val names_recording : int

val turning : int

val names_class : int

val fixed_root : int

val all_settings : int

val setting_numbers : int list

val unsaid : (int * int) list

val limits : (int * (int * int)) list

val instrument_only : int list

val always_there : mover list

val entry : 'a1 list -> int -> 'a1 option

val look : int -> (int * 'a1) list -> 'a1 option

val collect : (int -> 'a1 option) -> int -> int -> 'a1 list -> 'a1 list option

val each : (int -> 'a1 option) -> int -> int -> 'a1 list option

val said : int -> (int * int) list -> int option

val word : (int -> int option) -> int -> int option

val number : (int -> int option) -> int -> int option

val is_named : (int -> int option) -> (int * int) -> int -> bool

val find_chunk :
  (int -> int option) -> int -> (int -> bool) -> int -> int -> span option

val find_in : (int -> int option) -> (int -> bool) -> span -> span option

val chunk : (int -> int option) -> table -> span -> span answer

val chapter : (int -> int option) -> table -> span -> span answer

val record_at : int -> span -> int -> int option

val count : int -> span -> int

val header_length : int

val instrument_length : int

val preset_length : int

val name_length : int

val header_at : (int -> int option) -> span -> int -> header option

val setting_at : (int -> int option) -> span -> int -> (int * int) option

val mover_at : (int -> int option) -> span -> int -> mover option

val zone_at :
  (int -> int option) -> span -> span -> span -> int -> zone option

val zones_of : int -> zone list -> zones

val zones_at :
  (int -> int option) -> span -> span -> span -> int -> int -> int -> int ->
  zones option

val instrument_at :
  (int -> int option) -> span -> span -> span -> span -> int -> int -> zones
  option

val preset_at :
  (int -> int option) -> span -> span -> span -> span -> int -> int -> preset
  option

val is_compressed : header -> bool

val all_of : table -> (int -> 'a1 option) -> int -> 'a1 list answer

val read : (int -> int option) -> int -> font answer

type turns =
| Never
| Always of int * int
| While_held of int * int

type recording = { first : int; last : int; around : turns; rate : int;
                   root_key : int; root_tuning : int; ending : int;
                   values : int list; moves : mover list; keys : (int * int);
                   velocities : (int * int) }

val within : int -> int -> int

val unsaid_is : int -> int

val value : (int * int) list -> (int * int) list -> int -> int

val same_place : mover -> mover -> bool

val put : (int -> int -> int) -> mover -> mover list -> mover list

val replaced : int -> int -> int

val added : int -> int -> int

val put_all : (int -> int -> int) -> mover list -> mover list -> mover list

val all_movers : mover list -> mover list -> mover list

val with_all : zone list -> zone -> zone

val offset : zone -> int -> int

val moved : int -> zone -> int -> int -> int

val range : int -> zone -> int * int

val both : (int * int) -> (int * int) -> int * int

val holds : (int * int) -> int -> bool

val is_some : (int * int) -> bool

val shortest_turn : int

val named_place : int -> header -> int -> int -> int

val kept_inside : int -> header -> int -> int

val turns_of : int -> header -> zone -> turns

val first_of : int -> turns -> int

val recording_of : int -> header -> zone -> zone -> recording list

val recordings : font -> preset -> recording list

val gets : int -> int -> recording -> bool

val numbered : int -> recording list -> (int * recording) list

val struck : (int * recording) list -> int -> int -> (int * recording) list

val drums : int

val is_called : int -> int -> preset -> bool

val preset_for : font -> int -> int -> preset option
