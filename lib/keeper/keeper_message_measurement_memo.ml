module Types = Agent_core.Types
module Table = Hashtbl.Make (Types.Message_value)
module Heap = Keeper_message_heap_words

(* [key] is the message the table holds as this entry's key, so a hit can
   tell whether that is the asked value itself or an equal copy. [last_walk]
   is the newest walk that asked for it. [heap_bytes] is what the entry
   reserved from its table's bound and from its budget. *)
type entry =
  { bytes : int
  ; heap_bytes : int
  ; mutable key : Types.message
  ; mutable last_walk : int
  }

type budget =
  { max_bytes : int
  ; reserved : int Atomic.t
  }

(* [retained_bytes] adds up the [heap_bytes] of its entries. [swept_walk] is
   the newest walk that swept the table for room. [peak_entries] is the most
   entries the table held, as of its last sweep, since it was last built. A
   released table keeps nothing: a walk opened before the release still
   answers, from its own measurer. *)
type table =
  { lock : Mutex.t
  ; entries : entry Table.t
  ; charged_to : budget
  ; mutable retained_bytes : int
  ; mutable walks : int
  ; mutable swept_walk : int
  ; mutable peak_entries : int
  ; mutable released : bool
  }

type encoder =
  { id : int
  ; make_measurer : unit -> Types.message -> int
  ; max_retained_bytes : int
  ; budget : budget
  }

let mib = 1024 * 1024
let per_keeper_retained_bytes = 64 * mib
let process_retained_bytes = 512 * mib

let budget ~max_bytes = { max_bytes; reserved = Atomic.make 0 }
let reserved_bytes budget = Atomic.get budget.reserved
let process_budget = budget ~max_bytes:process_retained_bytes

(* Tables of different Keepers reserve from one budget without a shared
   lock. A reservation that would pass [max_bytes] is refused; one that lost
   a race tries again against the new total. *)
let rec reserve budget bytes =
  let reserved = Atomic.get budget.reserved in
  reserved + bytes <= budget.max_bytes
  && (Atomic.compare_and_set budget.reserved reserved (reserved + bytes)
      || reserve budget bytes)
;;

let unreserve budget bytes = ignore (Atomic.fetch_and_add budget.reserved (-bytes) : int)

let next_encoder_id = Atomic.make 0

let encoder ~budget ~max_retained_bytes make_measurer =
  { id = Atomic.fetch_and_add next_encoder_id 1; make_measurer; max_retained_bytes; budget }
;;

(* --- What an entry holds --------------------------------------------- *)

(* The blocks an entry adds to its key: the entry record (four fields), the
   bucket cell [Hashtbl] links it with (key, data, next) and two slots of
   the bucket array. [Hashtbl] doubles the array once it holds more than two
   entries per slot and never shrinks it, so the array has fewer slots than
   the most entries the table held since it was last built. A sweep builds
   the table again once fewer than half that many are left
   ([drop_unasked]), so past its first [table_initial_slots] the array holds
   at most two slots per entry. *)
let slots_per_entry = 2
let entry_overhead_words = Heap.block_words 4 + Heap.block_words 3 + slots_per_entry

let entry_heap_bytes message =
  (Heap.message_words message + entry_overhead_words) * Heap.word_bytes
;;

(* --- Which messages a table keeps -------------------------------------- *)

(* [Message_value.equal] is [compare], which finds [0.0] and [-0.0] equal, and
   any two NaNs, while an encoder may print them apart: [-0.0] takes one byte
   more, and a NaN can show its sign. Any other float compares equal only to
   the float with the same bits. *)
let float_has_one_encoding value =
  match Float.classify_float value with
  | FP_zero | FP_nan -> false
  | FP_normal | FP_subnormal | FP_infinite -> true
;;

let rec json_has_one_encoding : Yojson.Safe.t -> bool = function
  | `Float value -> float_has_one_encoding value
  | `Null | `Bool _ | `Int _ | `Intlit _ | `String _ -> true
  | `List items -> List.for_all json_has_one_encoding items
  | `Assoc fields -> List.for_all field_has_one_encoding fields

and field_has_one_encoding (_, value) = json_has_one_encoding value

let rec content_has_one_encoding : Types.content_block -> bool = function
  | Types.Text _
  | Types.RedactedThinking _
  | Types.Thinking _
  | Types.ToolReference _
  | Types.Image _
  | Types.Document _
  | Types.Audio _ -> true
  | Types.ReasoningDetails { details; reasoning_content = _ } ->
    List.for_all
      (fun ({ Types.raw; text = _ } : Types.reasoning_detail) -> json_has_one_encoding raw)
      details
  | Types.ToolUse { input; id = _; name = _ } -> json_has_one_encoding input
  | Types.ToolResult { json; content_blocks; tool_use_id = _; content = _; outcome = _ } ->
    Option.fold ~none:true ~some:json_has_one_encoding json
    && Option.fold ~none:true ~some:(List.for_all content_has_one_encoding) content_blocks
;;

(* Floats live only in a message's JSON payloads. A table keeps a message
   only when every float in them has one encoding. A message equal to a key
   then holds the same floats, so a hit needs no check of its own and answers
   the bytes the asked message encodes to.

   A message that holds a zero or a NaN is still looked up. No key holds one,
   so the lookup misses; checking before the lookup would walk the payloads of
   every hit. *)
let has_one_encoding
      ({ Types.content; metadata; role = _; origin = _; name = _; tool_call_id = _ } : Types.message)
  =
  List.for_all content_has_one_encoding content && List.for_all field_has_one_encoding metadata
;;

(* --- Tables ----------------------------------------------------------- *)

(* A small first array: a table's own blocks are not charged, and each
   Keeper has one table per encoder. *)
let table_initial_slots = 16

(* One Keeper registration's tables, one per encoder id. The registry entry
   holds the owner, and every copy the registry makes of the entry holds the
   same one. A Keeper's walks follow each other, but each runs as a CPU-pool
   job that may land on any domain, so the owner and every table take a
   lock. No lock is held across a measurement or an Eio operation, and no
   lock is taken while another is held.

   A released owner keeps nothing from then on. A walk looks its owner up
   in the registry and then opens; when the release falls between the two,
   the walk would otherwise fill a table that nothing releases again. *)
type owner =
  { owner_lock : Mutex.t
  ; mutable tables : (int * table) list
  ; mutable released : bool
  }

let owner () = { owner_lock = Mutex.create (); tables = []; released = false }

let table_of owner encoder =
  Mutex.protect owner.owner_lock (fun () ->
    if owner.released
    then None
    else (
      match List.find_opt (fun (id, _) -> Int.equal id encoder.id) owner.tables with
      | Some (_, table) -> Some table
      | None ->
        let table =
          { lock = Mutex.create ()
          ; entries = Table.create table_initial_slots
          ; charged_to = encoder.budget
          ; retained_bytes = 0
          ; walks = 0
          ; swept_walk = 0
          ; peak_entries = 0
          ; released = false
          }
        in
        owner.tables <- (encoder.id, table) :: owner.tables;
        Some table))
;;

(* Entries that neither this walk nor the one before asked for: messages the
   Keeper's history no longer holds, or a part of it the last two walks did
   not reach. A later walk that reaches them measures them again.

   The sweep drops in place, which rehashes nothing. A walk of a history
   that moved on drops a few entries, and it keeps the bucket array, which
   the charges of the entries left still cover ([entry_overhead_words]).
   Once fewer than half the peak are left, the sweep builds the table again
   from them. That rehashes fewer entries than were dropped since the
   table was last built. *)
let drop_unasked table ~walk =
  table.peak_entries <- Int.max table.peak_entries (Table.length table.entries);
  Table.filter_map_inplace
    (fun (_ : Types.message) entry ->
       if entry.last_walk >= walk - 1
       then Some entry
       else (
         table.retained_bytes <- table.retained_bytes - entry.heap_bytes;
         unreserve table.charged_to entry.heap_bytes;
         None))
    table.entries;
  let kept = Table.length table.entries in
  if kept * slots_per_entry < table.peak_entries
  then (
    let entries =
      Table.fold (fun message entry entries -> (message, entry) :: entries) table.entries []
    in
    Table.reset table.entries;
    List.iter (fun (message, entry) -> Table.add table.entries message entry) entries;
    table.peak_entries <- kept)
;;

(* Called with the table locked. Another walk of the same Keeper may have
   kept the message since this walk looked; it then holds the one entry and
   the one reservation. The registry may also have released the table.

   The entry needs room in the table's bound and in the budget. Without it
   the table drops what the last two walks did not ask for, at most once a
   walk: an entry only ever gains walks, so after this walk's sweep every
   entry left was asked for by this walk or the one before, and a second
   sweep would scan the whole table to drop nothing. Still without room, the
   message is not kept. A table makes room only from its own entries, so a
   full budget leaves other Keepers' tables as they are. *)
let admit (table : table) ~max_retained_bytes ~walk message ~bytes ~heap_bytes =
  if not table.released
  then (
    match Table.find_opt table.entries message with
    | Some entry -> entry.last_walk <- Int.max entry.last_walk walk
    | None ->
      let reserve_room () =
        table.retained_bytes + heap_bytes <= max_retained_bytes
        && reserve table.charged_to heap_bytes
      in
      let reserved =
        if reserve_room ()
        then true
        else if table.swept_walk < walk
        then (
          table.swept_walk <- walk;
          drop_unasked table ~walk;
          reserve_room ())
        else false
      in
      if reserved
      then (
        Table.add table.entries message { bytes; heap_bytes; key = message; last_walk = walk };
        table.retained_bytes <- table.retained_bytes + heap_bytes))
;;

let table_measurer table encoder =
  let walk =
    Mutex.protect table.lock (fun () ->
      table.walks <- table.walks + 1;
      table.walks)
  in
  let measure = encoder.make_measurer () in
  fun message ->
    let kept =
      Mutex.protect table.lock (fun () ->
        match Table.find_opt table.entries message with
        | None -> None
        | Some entry ->
          entry.last_walk <- Int.max entry.last_walk walk;
          if entry.key != message
          then (
            (* The key an earlier run decoded holds that run's copy of the
               message. Taking this walk's value lets the copy go, and the
               entry's reservation bounds any equal copy. *)
            Table.replace table.entries message entry;
            entry.key <- message);
          Some entry.bytes)
    in
    match kept with
    | Some bytes -> bytes
    | None ->
      let bytes = measure message in
      if has_one_encoding message
      then (
        let heap_bytes = entry_heap_bytes message in
        Mutex.protect table.lock (fun () ->
          admit table ~max_retained_bytes:encoder.max_retained_bytes ~walk message ~bytes
            ~heap_bytes));
      bytes
;;

(* A walk of no registered Keeper, or of a released owner, keeps nothing,
   so nothing outlives a registration unowned. *)
let measurer owner encoder =
  match Option.bind owner (fun owner -> table_of owner encoder) with
  | None -> encoder.make_measurer ()
  | Some table -> table_measurer table encoder
;;

(* A walk opened before the release holds its table and keeps answering
   from its own measurer; the emptied table keeps nothing more. *)
let release owner =
  let released =
    Mutex.protect owner.owner_lock (fun () ->
      owner.released <- true;
      let tables = owner.tables in
      owner.tables <- [];
      tables)
  in
  List.iter
    (fun ((_ : int), table) ->
       Mutex.protect table.lock (fun () ->
         table.released <- true;
         unreserve table.charged_to table.retained_bytes;
         table.retained_bytes <- 0;
         Table.reset table.entries))
    released
;;
