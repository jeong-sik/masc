module Types = Agent_core.Types
module Table = Hashtbl.Make (Types.Message_value)

(* [key] is the message the table holds as this entry's key, so a hit can
   tell whether that is the asked value itself or an equal copy. [last_walk]
   is the newest walk that asked for it. *)
type entry =
  { bytes : int
  ; mutable key : Types.message
  ; mutable last_walk : int
  }

(* [swept_walk] is the newest walk that swept the table for room. A released
   table keeps nothing: a walk opened before the release still answers, from
   its own measurer. *)
type table =
  { lock : Mutex.t
  ; entries : entry Table.t
  ; mutable retained_bytes : int
  ; mutable walks : int
  ; mutable swept_walk : int
  ; mutable released : bool
  }

type encoder =
  { id : int
  ; make_measurer : unit -> Types.message -> int
  ; max_retained_bytes : int
  }

let per_keeper_retained_bytes = 64 * 1024 * 1024

let next_encoder_id = Atomic.make 0

let encoder ~max_retained_bytes make_measurer =
  { id = Atomic.fetch_and_add next_encoder_id 1; make_measurer; max_retained_bytes }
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
          ; entries = Table.create 1024
          ; retained_bytes = 0
          ; walks = 0
          ; swept_walk = 0
          ; released = false
          }
        in
        owner.tables <- (encoder.id, table) :: owner.tables;
        Some table))
;;

(* Entries that neither this walk nor the one before asked for: messages the
   Keeper's history no longer holds, or a part of it the last two walks did
   not reach. A later walk that reaches them measures them again. *)
let drop_unasked table ~walk =
  Table.filter_map_inplace
    (fun (_ : Types.message) entry ->
       if entry.last_walk >= walk - 1
       then Some entry
       else (
         table.retained_bytes <- table.retained_bytes - entry.bytes;
         None))
    table.entries
;;

(* Called with the table locked. Another walk of the same Keeper may have
   kept the message since this walk looked, or the registry may have released
   the table.

   A walk sweeps at most once. An entry only ever gains walks, so after this
   walk's sweep every entry left was asked for by this walk or the one before,
   and a second sweep would scan the whole table to drop nothing. Without the
   guard, a history larger than the bound would scan the table once per
   message the walk could not keep. *)
let admit (table : table) ~max_retained_bytes ~walk message bytes =
  if not table.released
  then (
    match Table.find_opt table.entries message with
    | Some entry -> entry.last_walk <- Int.max entry.last_walk walk
    | None ->
      if table.retained_bytes + bytes > max_retained_bytes && table.swept_walk < walk
      then (
        table.swept_walk <- walk;
        drop_unasked table ~walk);
      if table.retained_bytes + bytes <= max_retained_bytes
      then (
        Table.add table.entries message { bytes; key = message; last_walk = walk };
        table.retained_bytes <- table.retained_bytes + bytes))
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
               message. Taking this walk's value lets the copy go. *)
            Table.replace table.entries message entry;
            entry.key <- message);
          Some entry.bytes)
    in
    match kept with
    | Some bytes -> bytes
    | None ->
      let bytes = measure message in
      if has_one_encoding message
      then
        Mutex.protect table.lock (fun () ->
          admit table ~max_retained_bytes:encoder.max_retained_bytes ~walk message bytes);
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
         table.retained_bytes <- 0;
         Table.reset table.entries))
    released
;;
