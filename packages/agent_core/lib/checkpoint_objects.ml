let ( let* ) = Result.bind
let ( let+ ) result f = Result.map f result

(* ── Digests and the hash chain ─────────────────────────── *)

type digest = string
type chain = string

let sha256_hex ?off ?len text =
  Agent_core_sha256.to_hex (Agent_core_sha256.digest_string ?off ?len text)
;;

let is_lowercase_hex_64 text =
  String.length text = 64
  && String.for_all
       (function
         | '0' .. '9' | 'a' .. 'f' -> true
         | _ -> false)
       text
;;

let digest_of_hex text =
  if is_lowercase_hex_64 text
  then Ok text
  else Error (Printf.sprintf "not 64 lowercase hex characters: %S" text)
;;

let digest_of_bytes bytes = sha256_hex bytes
let chain_of_hex = digest_of_hex
let chain_start = sha256_hex "masc.rfc-0476.chain.v1"
let chain_step chain digest = sha256_hex (chain ^ digest)

(* The content digest names what a checkpoint holds, whatever turns its
   messages are split into: the header as the head writes it and the chain
   over every message. *)
let content_tag = "masc.rfc-0476.content.v1\n"

let content_digest_of ~header_bytes ~chain =
  sha256_hex (String.concat "" [ content_tag; header_bytes; "\n"; chain ])
;;

(* ── Head ───────────────────────────────────────────────── *)

type turn =
  { bundle : digest
  ; messages : int
  ; chain : chain
  }

(* The last turn segment, the messages the segments up to it hold and the
   chain over them. *)
type segment_ref =
  { segment : digest
  ; segment_messages : int
  ; segment_chain : chain
  }

type history =
  { segment : segment_ref option
  ; turns : turn list
  ; open_messages : digest list
  }

type segment =
  { previous : digest option
  ; segment_turns : turn list
  }

type header =
  { session_id : string
  ; turn_count : int
  ; created_at : float
  }

type header_objects =
  { system_prompt : digest
  ; tools : digest
  }

type head =
  { header : header
  ; header_json : Yojson.Safe.t
  ; header_objects : header_objects
  ; history : history
  }

(* Closed turns a head names itself; with this many, the oldest of them
   become one segment. *)
let turns_per_segment = 64

let message_count history =
  (match history.segment with
   | None -> 0
   | Some segment -> segment.segment_messages)
  + List.fold_left (fun total (turn : turn) -> total + turn.messages) 0 history.turns
  + List.length history.open_messages
;;

let head_objects head =
  [ head.header_objects.system_prompt; head.header_objects.tools ]
  @ (match head.history.segment with
     | None -> []
     | Some segment -> [ segment.segment ])
  @ List.map (fun (turn : turn) -> turn.bundle) head.history.turns
  @ head.history.open_messages
;;

let segment_objects segment =
  Option.to_list segment.previous @ List.map (fun (turn : turn) -> turn.bundle) segment.segment_turns
;;

let head_format = "masc.checkpoint.head"

(* The two header fields a head keeps as objects: large, and the same from
   one save to the next. *)
let system_prompt_field = "system_prompt"
let tools_field = "tools"
let is_object_field (name, (_ : Yojson.Safe.t)) =
  String.equal name system_prompt_field || String.equal name tools_field
;;

(* The header as a head writes it, every field but the messages and the two
   object fields, with an empty message list; and those two fields' values. *)
let split_header ~before_messages ~after_messages =
  let fields = before_messages @ after_messages in
  match List.assoc_opt system_prompt_field fields, List.assoc_opt tools_field fields with
  | Some system_prompt, Some tools ->
    let keep field = not (is_object_field field) in
    Ok
      ( `Assoc
          (List.filter keep before_messages
           @ ((Checkpoint_codec.messages_field, `List []) :: List.filter keep after_messages))
      , system_prompt
      , tools )
  | None, (Some _ | None) | Some _, None ->
    Error
      (Error.Serialization
         (JsonParseError { detail = "checkpoint header has no system_prompt or tools field" }))
;;

let header_objects_json header_objects =
  `Assoc
    [ system_prompt_field, `String header_objects.system_prompt
    ; tools_field, `String header_objects.tools
    ]
;;

let content_header_bytes ~header_json ~header_objects =
  Yojson.Safe.to_string
    (`Assoc [ "checkpoint", header_json; "header_objects", header_objects_json header_objects ])
;;

(* The chain where the closed turns of [segment] and [turns] end. *)
let closed_chain (segment : segment_ref option) turns =
  match List.rev turns, segment with
  | (last : turn) :: _, (Some _ | None) -> last.chain
  | [], Some segment -> segment.segment_chain
  | [], None -> chain_start
;;

let history_chain history =
  List.fold_left chain_step (closed_chain history.segment history.turns) history.open_messages
;;

let head_content_digest head =
  content_digest_of
    ~header_bytes:
      (content_header_bytes ~header_json:head.header_json ~header_objects:head.header_objects)
    ~chain:(history_chain head.history)
;;

let turn_to_json (turn : turn) =
  `Assoc
    [ "bundle", `String turn.bundle
    ; "messages", `Int turn.messages
    ; "chain", `String turn.chain
    ]
;;

let history_to_json history =
  `Assoc
    [ ( "segment"
      , match history.segment with
        | None -> `Null
        | Some segment ->
          `Assoc
            [ "segment", `String segment.segment
            ; "messages", `Int segment.segment_messages
            ; "chain", `String segment.segment_chain
            ] )
    ; "turns", `List (List.map turn_to_json history.turns)
    ; "open", `List (List.map (fun digest -> `String digest) history.open_messages)
    ]
;;

let segment_bytes segment =
  Yojson.Safe.to_string
    (`Assoc
       [ ( "previous"
         , match segment.previous with
           | None -> `Null
           | Some digest -> `String digest )
       ; "turns", `List (List.map turn_to_json segment.segment_turns)
       ])
;;

let head_json head =
  `Assoc
    [ "format", `String head_format
    ; "checkpoint", head.header_json
    ; "header_objects", header_objects_json head.header_objects
    ; "history", history_to_json head.history
    ]
;;

(* ── Message entries ────────────────────────────────────── *)

(* Whether the held value and the value decoded from its stored bytes have
   the same encoding. A load holds that decoded value itself. *)
type decoded_encoding = Same_as_held | Unproven

type encoded_source =
  { identity : Types.message Weak.t
  ; readback : decoded_encoding option Atomic.t
  }

(* What one message is written as: the bytes the checkpoint codec writes for
   it, their digest, and the message those bytes decode to. *)
type entry =
  { bytes : string
  ; digest : digest
  ; decoded : Types.message
  ; original : encoded_source option
  }

(* The entry of each message this process encoded and still holds. A
   message's entry is a function of its value, so one table serves every
   checkpoint, save and digest: whichever caller reaches a message first
   encodes it, and no caller encodes that message again. Before, a memo
   passed from call to call held the entries, and a call with a new memo
   encoded and decoded the whole history again: 335-454 ms and 105 MB for the
   digest of 5,000 messages (11 MB of text) that the process had already
   encoded (2026-11-10).

   A message is found by identity, as in [Checkpoint_codec]'s memo: value
   equality takes [0.0] and [-0.0] for one key and the bytes are durable. An
   entry is found under the message it was encoded from.

   A table holds one message per value hash: [equal] answers true, so a
   second message of that hash takes the cell of the first, and [found]
   checks which message the cell is for. With [equal = (==)] every physical
   copy of a value kept a cell on one chain, and stdlib's lookup reads the
   key of each cell it passes, which marks that key during a major cycle
   ([caml_ephe_get_key]): one lookup of the live message per cycle kept
   every dropped copy and its bytes (2026-11-10, 20 dropped copies of 2,000
   messages stayed through 8 major cycles). Two live messages of one hash
   (the same text twice in a history, or one history held as two copies and
   both digested) take the cell from each other and are encoded at each
   turn, as before this table. In five stored Keeper histories (11,478
   messages, 2026-11-10) 291 messages shared their hash with another one,
   0.33-2.53% of each history's bytes, and every one of them with a message
   of the same value: a tool call or result hashes its call id, so these
   are repeated messages of text alone.

   Keys are weak: a cell goes when its message does, at the table's next
   resize. The message a cell is for is reachable from the cell's data,
   which an ephemeron does not count as a reason to keep the key.

   A load does not fill these tables: its entries are the bytes on disk,
   which no encoder of this process checked. They stay in the load's memo,
   and a save through another memo encodes the loaded records once.

   Saves and digests run on pool domains. The tables are split by hash into
   [stripe_count] stripes with a lock each, so a resize holds its lock for a
   64th of the cells (one table of 1,000,000 cells held it 270 ms). Under a
   lock is one lookup or one insert, never an encode. *)
type known =
  { for_message : Types.message
  ; entry : entry
  }

module Known = Ephemeron.K1.Make (struct
    type t = Types.message

    let equal (_ : t) (_ : t) = true
    let hash = Types.Message_value.hash
  end)

type stripe =
  { lock : Stdlib.Mutex.t
  ; by_message : known Known.t
  }

let stripe_count = 64

let stripes =
  Array.init stripe_count (fun _ ->
    { lock = Stdlib.Mutex.create ()
    ; by_message = Known.create 64
    })
;;

(* [Known] places a cell by the low bits of the hash, so the stripe is
   chosen by other bits: cells of one stripe then still spread over its
   buckets. *)
let stripe_hash_shift = 12

let stripe_of message =
  stripes.((Types.Message_value.hash message lsr stripe_hash_shift) land (stripe_count - 1))
;;

let found table message =
  match Known.find_opt table message with
  | Some { for_message; entry } when for_message == message -> Some entry
  | Some _ | None -> None
;;

(* Under the stripe's lock. *)
let known_in stripe message = found stripe.by_message message

let known_entry message =
  let stripe = stripe_of message in
  Stdlib.Mutex.protect stripe.lock (fun () -> known_in stripe message)
;;

(* [entry] for [message], unless another domain bound one while this one was
   encoding: then that one, so a message has one entry. *)
let keep_encoded message (entry : entry) =
  let stripe = stripe_of message in
  Stdlib.Mutex.protect stripe.lock (fun () ->
    match known_in stripe message with
    | Some kept -> kept
    | None ->
      Known.replace stripe.by_message message { for_message = message; entry };
      entry)
;;

(* ── The memo ───────────────────────────────────────────── *)

(* The entries of the last plan or load, by position, and [chains.(i)], the
   chain over the first [i]. Only their written values are held strongly:
   original records can contain large fields the writer deliberately drops.
   Each encoded entry remembers its original identity weakly, so another
   save of a source still held by its caller reuses the same prefix. *)
type last =
  { last_entries : entry array
  ; last_chains : chain array
  }

type memo = { mutable last : last option }

let create_memo () = { last = None }

(* Only a save needs this comparison with the actual decode. Racing plans
   can compute the same result. The cache retains no source JSON. *)
let check_readback entry source_json =
  match entry.original with
  | Some source when Option.is_none (Atomic.get source.readback) ->
    let checked =
      if Checkpoint_codec.same_printed_json (source_json ()) (Checkpoint_codec.message_to_json entry.decoded)
      then Same_as_held
      else Unproven
    in
    Atomic.set source.readback (Some checked)
  | Some _ | None -> ()
;;

let decoded_encoding_of_entry entry =
  match entry.original with
  | None -> Same_as_held
  | Some source -> Option.value (Atomic.get source.readback) ~default:Unproven
;;

let encoded_entry ?(for_save = false) message =
  match known_entry message with
  | Some entry ->
    if for_save then check_readback entry (fun () -> Checkpoint_codec.message_to_json message);
    Ok entry
  | None ->
    let json = Checkpoint_codec.message_to_json message in
    let* { Checkpoint_codec.bytes; decoded } =
      Checkpoint_codec.validated_message_encoding_of_json json
    in
    let identity = Weak.create 1 in
    Weak.set identity 0 (Some message);
    let entry =
      keep_encoded message
        { bytes; digest = digest_of_bytes bytes; decoded
        ; original = Some { identity; readback = Atomic.make None } }
    in
    if for_save then check_readback entry (fun () -> json);
    Ok entry
;;

(* ── Bundles ────────────────────────────────────────────── *)

(* One line of JSON naming each message's digest and length, then each
   message's bytes on a line of its own. Compact JSON has no raw newline, so the
   file reads as JSON lines; a reader checks each slice against the header
   without encoding anything again. *)
let bundle_bytes_of_objects (objects : (digest * string) list) =
  let header =
    `Assoc
      [ ( "messages"
        , `List
            (List.map
               (fun (digest, bytes) ->
                  `Assoc [ "sha256", `String digest; "bytes", `Int (String.length bytes) ])
               objects) )
      ]
  in
  String.concat "\n" (Yojson.Safe.to_string header :: List.map snd objects) ^ "\n"
;;

let bundle_bytes entries =
  bundle_bytes_of_objects (List.map (fun entry -> entry.digest, entry.bytes) entries)
;;

(* ── Saving ─────────────────────────────────────────────── *)

type boundary =
  | Turn_continues
  | Turn_closes
  | Turn_closes_before of { open_from : int }

(* What a load or a save knows about the head it read or wrote: that head's
   content digest, and the messages the caller holds for it, one per
   position. The messages are held weakly. A proof keeps no message alive,
   so it costs a word per message, not the history it names. A message a
   caller no longer holds cannot begin a checkpoint the caller saves, so a
   cleared cell only ends the proven prefix there. *)
type proof_encoding =
  | Encoded_by_this_build
  | Stored_bytes

(* Where a tail starts: the closed messages before it and the chain through
   them. A whole history starts at message 0 and [chain_start]. *)
type tail_base =
  { base_messages : int
  ; base_chain : chain
  }

let whole = { base_messages = 0; base_chain = chain_start }

(* The proof's messages are the head's from [proof_base] on: the caller
   holds a tail of the history, or the whole of it from [whole]. *)
type proof =
  { proof_content : digest
  ; proof_chain : chain  (** over every message the proven head holds *)
  ; proof_encoding : proof_encoding
  ; decoded_encoding : decoded_encoding
  ; proof_base : tail_base
  ; proof_messages : Types.message Weak.t
  ; proof_history : history
      (** The proven head's: where its closed turns end and their chains, so
          a chain before the base can be read without the head. *)
  }

let proof_of ~content ~chain ~history ~encoding ~decoded_encoding ~base (messages : Types.message array) =
  let held = Weak.create (Array.length messages) in
  Array.iteri (fun index message -> Weak.set held index (Some message)) messages;
  { proof_content = content
  ; proof_chain = chain
  ; proof_history = history
  ; proof_encoding = encoding
  ; decoded_encoding
  ; proof_base = base
  ; proof_messages = held
  }
;;

let proof_encoding proof = proof.proof_encoding

let proof_base proof = proof.proof_base

let proof_message_count proof = proof.proof_base.base_messages + Weak.length proof.proof_messages

type plan =
  { objects : (digest * string) list
  ; head_bytes : string
  ; head : head
  ; content : digest
  ; written : proof
  }


module Digest_set = Set.Make (String)

(* How many of [messages] begin as [last] did: the same value at each
   position, or the value [last] decoded there. *)
let shared_prefix last (messages : Types.message array) =
  match last with
  | None -> 0
  | Some last ->
    let limit = min (Array.length last.last_entries) (Array.length messages) in
    let rec count index =
      if index < limit
         && (let entry = last.last_entries.(index) in
             (entry.decoded == messages.(index) && decoded_encoding_of_entry entry = Same_as_held)
             || match entry.original with
                | None -> false
                | Some original ->
                  match Weak.get original.identity 0 with
                  | None -> false
                  | Some message -> message == messages.(index))
      then count (index + 1)
      else index
    in
    count 0
;;

(* Every message's entry and the chain over each prefix: the shared prefix
   from [memo.last], the rest from the entries this process holds or encoded,
   and hashed. *)
let entries_and_chains ?(for_save = false) memo (messages : Types.message array) =
  let length = Array.length messages in
  let shared = shared_prefix memo.last messages in
  let chains = Array.make (length + 1) chain_start in
  let entries =
    match memo.last with
    | Some last when shared > 0 ->
      Array.blit last.last_chains 0 chains 0 (shared + 1);
      Array.sub last.last_entries 0 shared
    | Some _ | None -> [||]
  in
  let rec encode rev_entries index =
    if index = length
    then Ok (Array.append entries (Array.of_list (List.rev rev_entries)))
    else
      let* entry = encoded_entry ~for_save messages.(index) in
      chains.(index + 1) <- chain_step chains.(index) entry.digest;
      encode (entry :: rev_entries) (index + 1)
  in
  let* entries = encode [] shared in
  Ok (entries, chains)
;;

(* The longest run of [previous] turns whose chain values the new messages
   reproduce at the same positions; a match there is a match of every message
   before it. A kept turn whose bundle is [absent] gets its bundle back from
   those messages, as an object to write. Answers the kept turns, those
   objects and how many messages the kept turns hold. *)
let kept_turns ~absent ~from (entries : entry array) (chains : chain array) previous_turns =
  let length = Array.length entries in
  let rec keep rev_kept rev_objects covered = function
    | [] -> List.rev rev_kept, List.rev rev_objects, covered
    | turn :: turns ->
      let through = covered + turn.messages in
      if through <= length && String.equal chains.(through) turn.chain
      then
        if Digest_set.mem turn.bundle absent
        then (
          let bytes = bundle_bytes (Array.to_list (Array.sub entries covered turn.messages)) in
          let bundle = digest_of_bytes bytes in
          keep ({ turn with bundle } :: rev_kept) ((bundle, bytes) :: rev_objects) through turns)
        else keep (turn :: rev_kept) rev_objects through turns
      else List.rev rev_kept, List.rev rev_objects, covered
  in
  keep [] [] from previous_turns
;;

(* The open message objects to write: each digest once, and none the
   previous head's open messages already name. *)
let unwritten_open_objects ~previous_open (objects : (digest * string) list) =
  let rec collect written rev_objects = function
    | [] -> List.rev rev_objects
    | ((digest, _) as written_object) :: rest ->
      if Digest_set.mem digest written
      then collect written rev_objects rest
      else collect (Digest_set.add digest written) (written_object :: rev_objects) rest
  in
  collect (Digest_set.of_list previous_open) [] objects
;;

(* The closed turns, open messages and objects to write when [entries]
   follow [kept], whose turns hold the first [covered] of them; [chains.(i)]
   is the chain through the entries before [i]. The entries after the kept
   turns and before [upto] close as one bundle; the rest stay open, and an
   open message [previous_open] names is not written again. *)
let close_entries ~kept ~covered ~previous_open (entries : entry array) (chains : chain array) boundary =
  let length = Array.length entries in
  let close_before upto =
    let closing = Array.to_list (Array.sub entries covered (upto - covered)) in
    let open_entries = Array.to_list (Array.sub entries upto (length - upto)) in
    let closed, bundle_written =
      match closing with
      | [] -> kept, []
      | _ :: _ ->
        let bytes = bundle_bytes closing in
        let bundle = digest_of_bytes bytes in
        ( kept @ [ { bundle; messages = List.length closing; chain = chains.(upto) } ]
        , [ bundle, bytes ] )
    in
    ( closed
    , List.map (fun entry -> entry.digest) open_entries
    , bundle_written
      @ unwritten_open_objects ~previous_open
          (List.map (fun entry -> entry.digest, entry.bytes) open_entries) )
  in
  match boundary with
  | Turn_closes -> close_before length
  | Turn_closes_before { open_from } -> close_before (Int.max covered (Int.min open_from length))
  | Turn_continues -> close_before covered
;;

(* What a proof of [entries] is over: this build's bytes only when this
   build encoded every entry, and the held messages only when each entry
   decodes to the message it holds. *)
let encodings_of (entries : entry array) =
  ( (if Array.for_all (fun entry -> Option.is_some entry.original) entries
     then Encoded_by_this_build
     else Stored_bytes)
  , if Array.for_all (fun entry -> decoded_encoding_of_entry entry = Same_as_held) entries
    then Same_as_held
    else Unproven )
;;

(* After a plan, the memo holds its entries and chain values for the next
   plan's shared prefix. *)
let remember_plan memo (entries : entry array) chains =
  memo.last <- Some { last_entries = entries; last_chains = chains }
;;

let rec take n = function
  | [] -> []
  | turn :: rest -> if n = 0 then [] else turn :: take (n - 1) rest
;;

let rec drop n = function
  | [] -> []
  | _ :: rest as turns -> if n = 0 then turns else drop (n - 1) rest
;;

(* While [turns_per_segment] closed turns are left, the oldest of them become
   a segment naming the one before it. *)
let rec pack segment turns rev_objects =
  if List.length turns < turns_per_segment
  then segment, turns, List.rev rev_objects
  else (
    let packed = take turns_per_segment turns in
    let bytes =
      segment_bytes
        { previous = Option.map (fun (segment : segment_ref) -> segment.segment) segment
        ; segment_turns = packed
        }
    in
    let digest = digest_of_bytes bytes in
    let before, chain =
      match segment with
      | None -> 0, chain_start
      | Some segment -> segment.segment_messages, segment.segment_chain
    in
    let segment =
      { segment = digest
      ; segment_messages =
          List.fold_left (fun total (turn : turn) -> total + turn.messages) before packed
      ; segment_chain = List.fold_left (fun (_ : chain) (turn : turn) -> turn.chain) chain packed
      }
    in
    pack (Some segment) (drop turns_per_segment turns) ((digest, bytes) :: rev_objects))
;;

let object_of_json json =
  let bytes = Yojson.Safe.to_string json in
  digest_of_bytes bytes, bytes
;;

let plan_save memo ?previous ?(absent = []) boundary (cp : Checkpoint_types.t) =
  let* (before_messages, after_messages), decoded_header =
    Checkpoint_codec.validated_fields_around_messages cp
  in
  let* header_json, system_prompt_json, tools_json =
    split_header ~before_messages ~after_messages
  in
  let messages = Array.of_list cp.messages in
  let* entries, chains = entries_and_chains ~for_save:true memo messages in
  let absent = Digest_set.of_list absent in
  let present digest = not (Digest_set.mem digest absent) in
  let ((system_prompt, _) as system_prompt_object) = object_of_json system_prompt_json in
  let ((tools, _) as tools_object) = object_of_json tools_json in
  let header_objects = { system_prompt; tools } in
  (* A header object the previous head names, and the store holds, stays. *)
  let header_writes =
    List.filter_map
      (fun (((digest, _) as written), named) ->
         match previous with
         | Some previous when String.equal (named previous.header_objects) digest && present digest ->
           None
         | Some _ | None -> Some written)
      [ system_prompt_object, (fun objects -> objects.system_prompt)
      ; tools_object, (fun objects -> objects.tools)
      ]
  in
  let length = Array.length entries in
  (* The previous segments stay when the chain where they end is the new
     messages' there; the turns after them can stay only then. *)
  let kept_segment, from, previous_turns, previous_open =
    match previous with
    | None -> None, 0, [], []
    | Some previous ->
      let previous_open = List.filter present previous.history.open_messages in
      (match previous.history.segment with
       | None -> None, 0, previous.history.turns, previous_open
       | Some segment
         when present segment.segment
              && segment.segment_messages <= length
              && String.equal chains.(segment.segment_messages) segment.segment_chain ->
         Some segment, segment.segment_messages, previous.history.turns, previous_open
       | Some _ -> None, 0, [], previous_open)
  in
  let kept, restored, covered = kept_turns ~absent ~from entries chains previous_turns in
  let closed, open_messages, written =
    close_entries ~kept ~covered ~previous_open entries chains boundary
  in
  let segment, turns, segments = pack kept_segment closed [] in
  remember_plan memo entries chains;
  let head =
    { header =
        { session_id = decoded_header.session_id
        ; turn_count = decoded_header.turn_count
        ; created_at = decoded_header.created_at
        }
    ; header_json
    ; header_objects
    ; history = { segment; turns; open_messages }
    }
  in
  let content =
    content_digest_of
      ~header_bytes:(content_header_bytes ~header_json ~header_objects)
      ~chain:chains.(length)
  in
  (* The shared prefix can carry bytes from a load, even after an append. *)
  let encoding, decoded_encoding = encodings_of entries in
  Ok
    { objects = header_writes @ restored @ segments @ written
    ; head_bytes = Yojson.Safe.to_string (head_json head)
    ; head
    ; content
    ; written =
        proof_of ~content ~chain:chains.(length) ~history:head.history ~encoding ~decoded_encoding
          ~base:whole messages
    }
;;

let content_digest memo (cp : Checkpoint_types.t) =
  let* (before_messages, after_messages), _decoded_header =
    Checkpoint_codec.validated_fields_around_messages cp
  in
  let* header_json, system_prompt_json, tools_json =
    split_header ~before_messages ~after_messages
  in
  let messages = Array.of_list cp.messages in
  let* (_ : entry array), chains = entries_and_chains memo messages in
  let header_objects =
    { system_prompt = fst (object_of_json system_prompt_json); tools = fst (object_of_json tools_json) }
  in
  Ok
    (content_digest_of
       ~header_bytes:(content_header_bytes ~header_json ~header_objects)
       ~chain:chains.(Array.length messages))
;;

(* [from] stepped by [messages] as this build encodes them, each entry as
   {!entries_and_chains} gets it with a fresh memo. *)
let chain_of_messages ?(from = chain_start) (messages : Types.message list) =
  let rec step chain = function
    | [] -> Ok chain
    | message :: messages ->
      let* entry = encoded_entry message in
      step (chain_step chain entry.digest) messages
  in
  step from messages
;;

(* ── Loading ────────────────────────────────────────────── *)

type load_error =
  | Head_invalid of string
  | Checkpoint_invalid of Error.t
  | Object_missing of digest
  | Object_unreadable of
      { digest : digest
      ; detail : string
      }
  | Object_digest_mismatch of
      { expected : digest
      ; actual : digest
      }
  | Bundle_invalid of
      { bundle : digest
      ; detail : string
      }
  | Turn_mismatch of
      { bundle : digest
      ; detail : string
      }
  | Message_invalid of
      { digest : digest
      ; detail : string
      }
  | Segment_invalid of
      { segment : digest
      ; detail : string
      }
  | Header_object_invalid of
      { digest : digest
      ; detail : string
      }

let load_error_to_string = function
  | Head_invalid detail -> "checkpoint head is invalid: " ^ detail
  | Checkpoint_invalid error -> "checkpoint head is invalid: " ^ Error.to_string error
  | Object_missing digest -> "checkpoint object is missing: " ^ digest
  | Object_unreadable { digest; detail } ->
    Printf.sprintf "checkpoint object %s could not be read: %s" digest detail
  | Object_digest_mismatch { expected; actual } ->
    Printf.sprintf "checkpoint object %s holds bytes with digest %s" expected actual
  | Bundle_invalid { bundle; detail } ->
    Printf.sprintf "checkpoint bundle %s is invalid: %s" bundle detail
  | Turn_mismatch { bundle; detail } ->
    Printf.sprintf "checkpoint bundle %s does not match its turn: %s" bundle detail
  | Message_invalid { digest; detail } ->
    Printf.sprintf "checkpoint message %s is invalid: %s" digest detail
  | Segment_invalid { segment; detail } ->
    Printf.sprintf "checkpoint turn segment %s is invalid: %s" segment detail
  | Header_object_invalid { digest; detail } ->
    Printf.sprintf "checkpoint header object %s is invalid: %s" digest detail
;;

(* Exactly the listed fields, each once, in any order. *)
let exact_fields ~what expected fields =
  let names = List.map fst fields in
  let sorted = List.sort String.compare names in
  if List.equal String.equal sorted (List.sort String.compare expected)
  then Ok ()
  else
    Error
      (Printf.sprintf "%s fields are [%s], expected [%s]" what (String.concat "," names)
         (String.concat "," expected))
;;

let string_field ~what fields name =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some _ | None -> Error (Printf.sprintf "%s.%s must be a string" what name)
;;

let int_field ~what fields name =
  match List.assoc_opt name fields with
  | Some (`Int value) -> Ok value
  | Some _ | None -> Error (Printf.sprintf "%s.%s must be an integer" what name)
;;

let list_field ~what fields name =
  match List.assoc_opt name fields with
  | Some (`List values) -> Ok values
  | Some _ | None -> Error (Printf.sprintf "%s.%s must be an array" what name)
;;

let map_result f values =
  let rec go rev = function
    | [] -> Ok (List.rev rev)
    | value :: rest ->
      let* mapped = f value in
      go (mapped :: rev) rest
  in
  go [] values
;;

let turn_of_json = function
  | `Assoc fields ->
    let what = "turn" in
    let* () = exact_fields ~what [ "bundle"; "messages"; "chain" ] fields in
    let* bundle = Result.bind (string_field ~what fields "bundle") digest_of_hex in
    let* messages = int_field ~what fields "messages" in
    let* chain = Result.bind (string_field ~what fields "chain") chain_of_hex in
    if messages < 1
    then Error "turn.messages must be at least 1"
    else Ok { bundle; messages; chain }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "turn must be an object"
;;

let open_of_json ~what fields =
  Result.bind
    (list_field ~what fields "open")
    (map_result (function
       | `String digest -> digest_of_hex digest
       | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
         Error (what ^ ".open holds a value that is not a digest")))
;;

let segment_ref_of_json = function
  | `Null -> Ok None
  | `Assoc fields ->
    let what = "history.segment" in
    let* () = exact_fields ~what [ "segment"; "messages"; "chain" ] fields in
    let* segment = Result.bind (string_field ~what fields "segment") digest_of_hex in
    let* segment_messages = int_field ~what fields "messages" in
    let* segment_chain = Result.bind (string_field ~what fields "chain") chain_of_hex in
    if segment_messages < turns_per_segment
    then Error "history.segment holds fewer messages than one segment has turns"
    else Ok (Some { segment; segment_messages; segment_chain })
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "history.segment must be null or an object"
;;

(* A head names fewer closed turns than a segment holds: a save packs the
   rest into segments. *)
let history_of_json = function
  | `Assoc fields ->
    let what = "history" in
    let* () = exact_fields ~what [ "segment"; "turns"; "open" ] fields in
    let* segment =
      match List.assoc_opt "segment" fields with
      | Some segment -> segment_ref_of_json segment
      | None -> Error "history.segment is missing"
    in
    let* turns = Result.bind (list_field ~what fields "turns") (map_result turn_of_json) in
    let* open_messages = open_of_json ~what fields in
    if List.length turns >= turns_per_segment
    then Error (Printf.sprintf "history.turns holds %d turns, a segment's worth or more" (List.length turns))
    else (
      (* Each part was checked as nonnegative above. Check the sum without
         overflowing before [message_count] is used to answer from the head. *)
      let add_count total count =
        if count > max_int - total
        then Error "history message count exceeds the integer range"
        else Ok (total + count)
      in
      let initial =
        match segment with
        | None -> 0
        | Some segment -> segment.segment_messages
      in
      let* closed =
        List.fold_left
          (fun sum (turn : turn) ->
             let* total = sum in
             add_count total turn.messages)
          (Ok initial) turns
      in
      let* (_ : int) = add_count closed (List.length open_messages) in
      Ok { segment; turns; open_messages })
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "history must be an object"
;;

let header_objects_of_json = function
  | `Assoc fields ->
    let what = "head.header_objects" in
    let* () = exact_fields ~what [ system_prompt_field; tools_field ] fields in
    let* system_prompt = Result.bind (string_field ~what fields system_prompt_field) digest_of_hex in
    let* tools = Result.bind (string_field ~what fields tools_field) digest_of_hex in
    Ok { system_prompt; tools }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "head.header_objects must be an object"
;;

let segment_of_string ~digest bytes =
  let invalid detail = Error (Segment_invalid { segment = digest; detail }) in
  match Yojson.Safe.from_string bytes with
  | exception Yojson.Json_error detail -> invalid ("not JSON: " ^ detail)
  | `Assoc fields ->
    let what = "segment" in
    (match
       let* () = exact_fields ~what [ "previous"; "turns" ] fields in
       let* previous =
         match List.assoc_opt "previous" fields with
         | None -> Error "segment.previous is missing"
         | Some `Null -> Ok None
         | Some (`String previous) -> Result.map Option.some (digest_of_hex previous)
         | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
           Error "segment.previous must be null or a digest"
       in
       let* segment_turns = Result.bind (list_field ~what fields "turns") (map_result turn_of_json) in
       if List.length segment_turns <> turns_per_segment
       then
         Error
           (Printf.sprintf "segment holds %d turns, not %d" (List.length segment_turns)
              turns_per_segment)
       else Ok { previous; segment_turns }
     with
     | Ok segment -> Ok segment
     | Error detail -> invalid detail)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    invalid "segment must be an object"
;;

(* The [checkpoint_version] a document names: a head's in its checkpoint
   field, any other document's at its top. It is read before the head's
   shape, so the hard cut and a later binary's head (another field, another
   format) read as their version, not as damage. *)
let named_version fields json =
  match List.mem_assoc "format" fields, List.assoc_opt "checkpoint" fields with
  | true, Some checkpoint -> Checkpoint_codec.checkpoint_json_version checkpoint
  | true, None | false, (Some _ | None) -> Checkpoint_codec.checkpoint_json_version json
;;

(* The full checkpoint header: the head's fields with the two object fields
   put back. The decoder reads fields by name. *)
let full_header_json ~header_fields ~system_prompt ~tools =
  `Assoc (header_fields @ [ system_prompt_field, system_prompt; tools_field, tools ])
;;

let head_of_fields fields =
  let invalid detail = Error (Head_invalid detail) in
  let what = "head" in
  match exact_fields ~what [ "format"; "checkpoint"; "header_objects"; "history" ] fields with
  | Error detail -> invalid detail
  | Ok () ->
    (match
       ( string_field ~what fields "format"
       , List.assoc_opt "checkpoint" fields
       , List.assoc_opt "header_objects" fields
       , List.assoc_opt "history" fields )
     with
     | Error detail, _, _, _ -> invalid detail
     | Ok format, _, _, _ when not (String.equal format head_format) ->
       invalid (Printf.sprintf "head.format is %S, expected %S" format head_format)
     | Ok _, None, _, _ | Ok _, _, None, _ | Ok _, _, _, None -> invalid "a head field is missing"
     | Ok _, Some header_json, Some objects_json, Some history_json ->
       (match header_json with
        | `Assoc header_fields when List.exists is_object_field header_fields ->
          invalid "head.checkpoint holds a field the head keeps as an object"
        | `Assoc header_fields ->
          (* The object fields' values are not here; placeholders let the
             codec check every other field. *)
          (match
             ( Checkpoint_codec.of_json
                 (full_header_json ~header_fields ~system_prompt:`Null ~tools:(`List []))
             , header_objects_of_json objects_json
             , history_of_json history_json )
           with
           | Error error, _, _ -> Error (Checkpoint_invalid error)
           | Ok _, Error detail, _ | Ok _, Ok _, Error detail -> invalid detail
           | Ok checkpoint, Ok header_objects, Ok history ->
             (match checkpoint.messages with
              | [] ->
                Ok
                  { header =
                      { session_id = checkpoint.session_id
                      ; turn_count = checkpoint.turn_count
                      ; created_at = checkpoint.created_at
                      }
                  ; header_json
                  ; header_objects
                  ; history
                  }
              | _ :: _ -> invalid "head.checkpoint.messages must be empty"))
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
          invalid "head.checkpoint must be an object"))
;;

let head_of_string text =
  let invalid detail = Error (Head_invalid detail) in
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> invalid ("not JSON: " ^ detail)
  | `Assoc fields as json ->
    (match named_version fields json with
     | Ok got when got <> Checkpoint_types.checkpoint_version ->
       Error
         (Checkpoint_invalid
            (Error.Serialization
               (VersionMismatch { expected = Checkpoint_types.checkpoint_version; got })))
     | Ok _ | Error _ ->
       if List.mem_assoc "format" fields
       then head_of_fields fields
       else
         invalid
           (Printf.sprintf "document fields are [%s], not a head"
              (String.concat "," (List.map fst fields))))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    invalid "head must be an object"
;;

let read_checked ~read_object digest =
  match read_object digest with
  | Error detail -> Error (Object_unreadable { digest; detail })
  | Ok None -> Error (Object_missing digest)
  | Ok (Some bytes) ->
    let actual = digest_of_bytes bytes in
    if String.equal actual digest
    then Ok bytes
    else Error (Object_digest_mismatch { expected = digest; actual })
;;

let decode_message ~digest bytes =
  Checkpoint_codec.decode_written_bytes ~decode:Checkpoint_codec.message_of_json bytes
  |> Result.map_error (fun error -> Message_invalid { digest; detail = Error.to_string error })
;;

let bundle_header_entry = function
  | `Assoc fields ->
    let what = "bundle message" in
    let* () = exact_fields ~what [ "sha256"; "bytes" ] fields in
    let* digest = Result.bind (string_field ~what fields "sha256") digest_of_hex in
    let* length = int_field ~what fields "bytes" in
    if length < 0 then Error "bundle message bytes must not be negative" else Ok (digest, length)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "bundle message must be an object"
;;

(* The bundle's messages as entries, every slice checked against the header,
   each message decoded from its own bytes. *)
let bundle_entries_with ~decode_slice ~bundle bytes =
  let invalid detail = Bundle_invalid { bundle; detail } in
  match String.index_opt bytes '\n' with
  | None -> Error (invalid "no header line")
  | Some newline ->
    let* header =
      match Yojson.Safe.from_string (String.sub bytes 0 newline) with
      | exception Yojson.Json_error detail -> Error (invalid ("header is not JSON: " ^ detail))
      | `Assoc fields ->
        Result.map_error invalid
          (let* () = exact_fields ~what:"bundle" [ "messages" ] fields in
           Result.bind (list_field ~what:"bundle" fields "messages") (map_result bundle_header_entry))
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        Error (invalid "header must be an object")
    in
    let rec slices offset rev = function
      | [] ->
        if offset = String.length bytes
        then Ok (List.rev rev)
        else Error (invalid "bytes follow the last listed message")
      | (digest, length) :: rest ->
        (* [length] comes from the bundle header. Compare against the
           remaining bytes before adding it to [offset]: a large valid JSON
           integer can otherwise overflow and make the index negative. *)
        if length >= String.length bytes - offset
        then Error (invalid "a listed message runs past the end of the bundle")
        else if not (Char.equal bytes.[offset + length] '\n')
        then Error (invalid (Printf.sprintf "the message at byte %d does not end its line" offset))
        else (
          let actual = sha256_hex ~off:offset ~len:length bytes in
          if not (String.equal actual digest)
          then Error (invalid (Printf.sprintf "message at byte %d has digest %s, header names %s" offset actual digest))
          else (
            let* entry = decode_slice ~digest bytes ~off:offset ~len:length in
            slices (offset + length + 1) (entry :: rev) rest))
    in
    slices (newline + 1) [] header
;;

let bundle_entries ~bundle bytes =
  bundle_entries_with ~bundle bytes ~decode_slice:(fun ~digest bytes ~off ~len ->
    let bytes = String.sub bytes off len in
    let+ decoded = decode_message ~digest bytes in
    { bytes; digest; decoded; original = None })
;;

let bundle_messages ~bundle bytes =
  bundle_entries_with ~bundle bytes ~decode_slice:(fun ~digest bytes ~off ~len ->
    let+ decoded =
      Checkpoint_codec.decode_written_slice ~decode:Checkpoint_codec.message_of_json bytes ~off ~len
      |> Result.map_error (fun error -> Message_invalid { digest; detail = Error.to_string error })
    in
    digest, decoded)
;;

let load_bundle ~read_object bundle =
  let* bytes = read_checked ~read_object bundle in
  let+ messages = bundle_messages ~bundle bytes in
  List.map snd messages
;;

let header_object ~read_object digest =
  let* bytes = read_checked ~read_object digest in
  match Yojson.Safe.from_string bytes with
  | exception Yojson.Json_error detail ->
    Error (Header_object_invalid { digest; detail = "not JSON: " ^ detail })
  | json -> Ok json
;;

let decode_header ~system_prompt ~tools head =
  match head.header_json with
  | `Assoc header_fields ->
    Checkpoint_codec.of_json (full_header_json ~header_fields ~system_prompt ~tools)
    |> Result.map_error (fun error -> Checkpoint_invalid error)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error (Head_invalid "head.checkpoint must be an object")
;;

let validate_header ~read_object head =
  let* system_prompt = header_object ~read_object head.header_objects.system_prompt in
  let* tools = header_object ~read_object head.header_objects.tools in
  let+ _header = decode_header ~system_prompt ~tools head in
  ()
;;

let system_prompt ~read_object head =
  let digest = head.header_objects.system_prompt in
  let* json = header_object ~read_object digest in
  match json with
  | `Null -> Ok None
  | `String prompt -> Ok (Some prompt)
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    Error (Header_object_invalid { digest; detail = "a system prompt is a string or null" })
;;

let find_last ~read_object head find =
  let first_found = function
    | Some _ as found -> fun (_ : unit -> ('a option, load_error) result) -> Ok found
    | None -> fun next -> next ()
  in
  let rec in_open = function
    | [] -> Ok None
    | digest :: older ->
      let* bytes = read_checked ~read_object digest in
      let* message = decode_message ~digest bytes in
      first_found (find message) (fun () -> in_open older)
  in
  let rec in_turns = function
    | [] -> Ok None
    | (turn : turn) :: older ->
      let* bytes = read_checked ~read_object turn.bundle in
      let* entries = bundle_entries ~bundle:turn.bundle bytes in
      let held = List.length entries in
      if held <> turn.messages
      then
        Error
          (Turn_mismatch
             { bundle = turn.bundle
             ; detail = Printf.sprintf "it holds %d messages, the turn names %d" held turn.messages
             })
      else
        first_found
          (List.find_map (fun (entry : entry) -> find entry.decoded) (List.rev entries))
          (fun () -> in_turns older)
  in
  let rec in_segments = function
    | None -> Ok None
    | Some digest ->
      let* bytes = read_checked ~read_object digest in
      let* segment = segment_of_string ~digest bytes in
      let* found = in_turns (List.rev segment.segment_turns) in
      first_found found (fun () -> in_segments segment.previous)
  in
  let* found = in_open (List.rev head.history.open_messages) in
  first_found found (fun () ->
    let* found = in_turns (List.rev head.history.turns) in
    first_found found (fun () ->
      in_segments (Option.map (fun (segment : segment_ref) -> segment.segment) head.history.segment)))
;;

let load_with ~decode_open ~decode_bundle ~entry_digest ~finish_loaded ~read_object head =
  let* system_prompt = header_object ~read_object head.header_objects.system_prompt in
  let* tools = header_object ~read_object head.header_objects.tools in
  (* The segments' turns, oldest first, read from the last segment back. *)
  let rec segment_turns later = function
    | None -> Ok later
    | Some digest ->
      let* bytes = read_checked ~read_object digest in
      let* segment = segment_of_string ~digest bytes in
      segment_turns (segment.segment_turns @ later) segment.previous
  in
  let* older_turns =
    segment_turns [] (Option.map (fun (segment : segment_ref) -> segment.segment) head.history.segment)
  in
  (* Each message's entry with the chain through it, newest first: the turns'
     values come from checking them against the head, the open messages'
     from stepping on. *)
  let rec load_turns chain count rev_loaded = function
    | [] -> Ok (chain, count, rev_loaded)
    | (turn : turn) :: turns ->
      let* bytes = read_checked ~read_object turn.bundle in
      let* entries = decode_bundle ~bundle:turn.bundle bytes in
      let held = List.length entries in
      if held <> turn.messages
      then
        Error
          (Turn_mismatch
             { bundle = turn.bundle
             ; detail = Printf.sprintf "it holds %d messages, the turn names %d" held turn.messages
             })
      else (
        let chain, rev_loaded =
          List.fold_left
            (fun (chain, rev_loaded) entry ->
               let chain = chain_step chain (entry_digest entry) in
               chain, (entry, chain) :: rev_loaded)
            (chain, rev_loaded) entries
        in
        if not (String.equal chain turn.chain)
        then Error (Turn_mismatch { bundle = turn.bundle; detail = "its messages give another chain" })
        else load_turns chain (count + held) rev_loaded turns)
  in
  let* chain, count, rev_loaded = load_turns chain_start 0 [] older_turns in
  let* () =
    match head.history.segment with
    | None -> Ok ()
    | Some segment ->
      if count = segment.segment_messages && String.equal chain segment.segment_chain
      then Ok ()
      else
        Error
          (Segment_invalid
             { segment = segment.segment
             ; detail = "its turns give another message count or chain than the head names"
             })
  in
  let* chain, (_ : int), rev_loaded = load_turns chain count rev_loaded head.history.turns in
  let* (_ : chain), rev_loaded =
    List.fold_left
      (fun acc digest ->
         let* chain, rev_loaded = acc in
         let* bytes = read_checked ~read_object digest in
         let* entry = decode_open ~digest bytes in
         let chain = chain_step chain digest in
         Ok (chain, (entry, chain) :: rev_loaded))
      (Ok (chain, rev_loaded))
      head.history.open_messages
  in
  let* header = decode_header ~system_prompt ~tools head in
  let messages = finish_loaded rev_loaded in
  Ok { header with messages }
;;

let load memo ~read_object head =
  load_with ~read_object head ~decode_bundle:bundle_entries
    ~decode_open:(fun ~digest bytes ->
      let+ decoded = decode_message ~digest bytes in
      { bytes; digest; decoded; original = None })
    ~entry_digest:(fun (entry : entry) -> entry.digest)
    ~finish_loaded:(fun rev_loaded ->
      let loaded = Array.of_list (List.rev rev_loaded) in
      let entries = Array.map fst loaded in
      let chains = Array.make (Array.length loaded + 1) chain_start in
      Array.iteri (fun index (_, chain) -> chains.(index + 1) <- chain) loaded;
      let messages = Array.map (fun (entry : entry) -> entry.decoded) entries in
      memo.last <- Some { last_entries = entries; last_chains = chains };
      Array.to_list messages)
;;

let load_read_only ~read_object head =
  load_with ~read_object head ~decode_bundle:bundle_messages
    ~decode_open:(fun ~digest bytes -> let+ message = decode_message ~digest bytes in digest, message)
    ~entry_digest:fst ~finish_loaded:(List.rev_map (fun ((_, message), _) -> message))
;;

(* The load checked every message against the chain the head names, so the
   head's content digest names what it returns. *)
let load_proven ~read_object head =
  let+ checkpoint = load_read_only ~read_object head in
  checkpoint,
  proof_of ~content:(head_content_digest head) ~chain:(history_chain head.history) ~history:head.history
    ~encoding:Stored_bytes ~decoded_encoding:Same_as_held ~base:whole (Array.of_list checkpoint.messages)
;;

(* ── Reading the tail ─────────────────────────────────────── *)

(* Turns taken from a newest-first list, whose newest ends at [end_], while
   the boundary reached is still past [from]. [Reached] stops at the first
   boundary at or before [from], which may be [end_] itself with nothing
   taken; [Passed] ran out of turns first. [taken] is oldest first; [older]
   is what is left, newest first. *)
type taken =
  | Reached of
      { start : int
      ; taken : turn list
      ; older : turn list
      }
  | Passed of
      { start : int
      ; taken : turn list
      }

let rec take_back ~from ~end_ taken older =
  if end_ <= from
  then Reached { start = end_; taken; older }
  else (
    match older with
    | [] -> Passed { start = end_; taken }
    | (turn : turn) :: older -> take_back ~from ~end_:(end_ - turn.messages) (turn :: taken) older)
;;

let segment_holds (segment : segment) =
  List.fold_left (fun total (turn : turn) -> total + turn.messages) 0 segment.segment_turns
;;

let first_segment_ends ~digest ~held ~end_ =
  Segment_invalid
    { segment = digest
    ; detail = Printf.sprintf "the first segment holds %d messages, the head ends it at %d" held end_
    }
;;

(* The chain where the segment [digest] ends: the chain a turn starting right
   after it starts from. That segment and every one before it are read, and
   their turns must hold [end_] messages, so the first begins at message 0. *)
let chain_after_segments ~read_object ~end_ digest =
  let rec back ~end_ digest =
    let* bytes = read_checked ~read_object digest in
    let* segment = segment_of_string ~digest bytes in
    let held = segment_holds segment in
    let* () =
      match segment.previous with
      | Some previous ->
        let+ (_ : chain) = back ~end_:(end_ - held) previous in
        ()
      | None when held = end_ -> Ok ()
      | None -> Error (first_segment_ends ~digest ~held ~end_)
    in
    match List.rev segment.segment_turns with
    | (last : turn) :: (_ : turn list) -> Ok last.chain
    | [] -> Error (Segment_invalid { segment = digest; detail = "it holds no turns" })
  in
  back ~end_ digest
;;

(* The chain where the segments a head names end, read back to the first:
   they must hold the messages the head counts in them and end at the chain
   it names. *)
let chain_after_named_segments ~read_object (segment : segment_ref) =
  let* chain = chain_after_segments ~read_object ~end_:segment.segment_messages segment.segment in
  if String.equal chain segment.segment_chain
  then Ok chain
  else
    Error
      (Segment_invalid
         { segment = segment.segment; detail = "its turns end at another chain than the head names" })
;;

(* The closed turns around a boundary: the base; the segment and the closed
   turns before it, oldest first, the turns ending at the base's chain; and
   the closed turns after it, oldest first, those taken from segments, with
   the head's segment they end at, then those taken from the head. *)
type tail_turns =
  { base : tail_base
  ; before_segment : segment_ref option
  ; before_turns : turn list
  ; segment_turns : (turn list * segment_ref) option
  ; head_turns : turn list
  }

(* The head's turns are taken first, then each segment back from the last
   until the boundary. Every segment the head names is read, and their turns
   must hold the messages the head counts in them, so the base is the number
   of messages the head and its segments name before the boundary; the
   bundles before the boundary are not read. *)
let tail_turns ~read_object ~from (history : history) =
  let closed = message_count history - List.length history.open_messages in
  let around ~start ~before_segment ~older ~after =
    let before_turns = List.rev older in
    { base = { base_messages = start; base_chain = closed_chain before_segment before_turns }
    ; before_segment
    ; before_turns
    ; segment_turns = None
    ; head_turns = after
    }
  in
  let from_first after =
    { base = { base_messages = 0; base_chain = chain_start }
    ; before_segment = None
    ; before_turns = []
    ; segment_turns = None
    ; head_turns = after
    }
  in
  (* The boundary in the segment [digest] or one before it; [after] holds
     the turns of the segments after it, which end at [end_]. *)
  let rec in_segments ~end_ after digest =
    let* bytes = read_checked ~read_object digest in
    let* segment = segment_of_string ~digest bytes in
    let held = segment_holds segment in
    let begins = end_ - held in
    let* () =
      match segment.previous with
      | Some (_ : digest) -> Ok ()
      | None when begins = 0 -> Ok ()
      | None -> Error (first_segment_ends ~digest ~held ~end_)
    in
    match take_back ~from ~end_ [] (List.rev segment.segment_turns), segment.previous with
    | Reached { start; taken; older }, None ->
      Ok (around ~start ~before_segment:None ~older ~after:(taken @ after))
    | Reached { start; taken; older }, Some previous ->
      let+ segment_chain = chain_after_segments ~read_object ~end_:begins previous in
      around ~start
        ~before_segment:(Some { segment = previous; segment_messages = begins; segment_chain })
        ~older ~after:(taken @ after)
    | Passed { start = (_ : int); taken }, None -> Ok (from_first (taken @ after))
    | Passed { start; taken }, Some previous -> in_segments ~end_:start (taken @ after) previous
  in
  match take_back ~from ~end_:closed [] (List.rev history.turns), history.segment with
  | Reached { start; taken; older }, None ->
    Ok (around ~start ~before_segment:None ~older ~after:taken)
  | Reached { start; taken; older }, (Some segment as before_segment) ->
    let+ (_ : chain) = chain_after_named_segments ~read_object segment in
    around ~start ~before_segment ~older ~after:taken
  | Passed { start = (_ : int); taken = head_turns }, None -> Ok (from_first head_turns)
  | Passed { start; taken = head_turns }, Some (last : segment_ref) ->
    let+ found = in_segments ~end_:start [] last.segment in
    { found with segment_turns = Some (found.head_turns, last); head_turns }
;;

(* [turns] read in order from [chain], each bundle checked against its turn's
   count and chain; the messages go onto [rev_messages], newest first. *)
let rec step_turns ~read_object (chain, rev_messages) = function
  | [] -> Ok (chain, rev_messages)
  | (turn : turn) :: turns ->
    let* bytes = read_checked ~read_object turn.bundle in
    let* entries = bundle_messages ~bundle:turn.bundle bytes in
    let held = List.length entries in
    if held <> turn.messages
    then
      Error
        (Turn_mismatch
           { bundle = turn.bundle
           ; detail = Printf.sprintf "it holds %d messages, the turn names %d" held turn.messages
           })
    else (
      let chain, rev_messages =
        List.fold_left
          (fun (chain, rev_messages) (digest, message) -> chain_step chain digest, message :: rev_messages)
          (chain, rev_messages) entries
      in
      if String.equal chain turn.chain
      then step_turns ~read_object (chain, rev_messages) turns
      else Error (Turn_mismatch { bundle = turn.bundle; detail = "its messages give another chain" }))
;;

(* The base and the messages from it: every closed turn from the latest turn
   boundary at or before [from], then the open messages. Each object read is
   checked against its digest, each bundle against its turn's count, and the
   chain is stepped from the base through every closed message and compared
   with each turn's chain and with the segment chain the head names, as
   {!load_with} does from the first message. Every segment is read for its
   turns' counts; the bundles before the base are not read, so nothing here
   proves they are stored, and the chain at the base is the word of the head
   and its segments for them. *)
let load_tail ~read_object ~from head =
  let* { base; before_segment = (_ : segment_ref option); before_turns = (_ : turn list); segment_turns; head_turns } =
    tail_turns ~read_object ~from head.history
  in
  let* system_prompt = header_object ~read_object head.header_objects.system_prompt in
  let* tools = header_object ~read_object head.header_objects.tools in
  let* chain, rev_messages =
    match segment_turns with
    | None -> Ok (base.base_chain, [])
    | Some (turns, segment) ->
      let* chain, rev_messages = step_turns ~read_object (base.base_chain, []) turns in
      if String.equal chain segment.segment_chain
      then Ok (chain, rev_messages)
      else
        Error
          (Segment_invalid
             { segment = segment.segment; detail = "its turns give another chain than the head names" })
  in
  let* (_ : chain), rev_messages = step_turns ~read_object (chain, rev_messages) head_turns in
  let* open_messages =
    map_result
      (fun digest ->
         let* bytes = read_checked ~read_object digest in
         decode_message ~digest bytes)
      head.history.open_messages
  in
  let+ header = decode_header ~system_prompt ~tools head in
  let messages = List.rev_append rev_messages open_messages in
  ( { header with messages }
  , proof_of ~content:(head_content_digest head) ~chain:(history_chain head.history) ~history:head.history
      ~encoding:Stored_bytes ~decoded_encoding:Same_as_held ~base (Array.of_list messages) )
;;

(* ── Chains at a position ─────────────────────────────── *)

let head_chain head = message_count head.history, history_chain head.history

type chain_at_error =
  | Position_outside of
      { position : int
      ; messages : int
      }
  | Chain_unreadable of load_error

let chain_at_error_to_string = function
  | Position_outside { position; messages } ->
    Printf.sprintf "position %d is outside a head of %d messages" position messages
  | Chain_unreadable error -> load_error_to_string error
;;

(* The digests a bundle names for its messages, each slice checked against
   its digest; no message is decoded. *)
let bundle_digests ~bundle bytes =
  bundle_entries_with ~bundle bytes ~decode_slice:(fun ~digest (_ : string) ~off:_ ~len:_ -> Ok digest)
;;

let rec take_chain chain steps = function
  | digest :: digests when steps > 0 -> take_chain (chain_step chain digest) (steps - 1) digests
  | [] | _ :: _ -> chain
;;

(* Past the closed messages the head names every digest. Before them the
   latest turn boundary at or before [position] comes from the segments, and
   a position inside a turn steps its bundle's digests, the bundle checked
   against its turn's count and chain as {!load} checks it. *)
let chain_at ~read_object proof position =
  let history = proof.proof_history in
  let messages = message_count history in
  let closed = messages - List.length history.open_messages in
  if position < 0 || position > messages
  then Error (Position_outside { position; messages })
  else if position >= closed
  then
    Ok (take_chain (closed_chain history.segment history.turns) (position - closed) history.open_messages)
  else
    Result.map_error
      (fun error -> Chain_unreadable error)
      (let* { base; segment_turns; head_turns; _ } = tail_turns ~read_object ~from:position history in
       if base.base_messages = position
       then Ok base.base_chain
       else
         match (match segment_turns with Some (turns, _) -> turns | None -> []) @ head_turns with
         | [] ->
           Error (Head_invalid (Printf.sprintf "no closed turn holds message %d" position))
         | (turn : turn) :: (_ : turn list) ->
           let* bytes = read_checked ~read_object turn.bundle in
           let* digests = bundle_digests ~bundle:turn.bundle bytes in
           if List.length digests <> turn.messages
           then
             Error
               (Turn_mismatch
                  { bundle = turn.bundle
                  ; detail =
                      Printf.sprintf "it holds %d messages, the turn names %d" (List.length digests) turn.messages
                  })
           else if not (String.equal (List.fold_left chain_step base.base_chain digests) turn.chain)
           then Error (Turn_mismatch { bundle = turn.bundle; detail = "its messages give another chain than the turn names" })
           else Ok (take_chain base.base_chain (position - base.base_messages) digests))
;;

(* ── Closing the open turn ──────────────────────────────── *)

type closing =
  { closing_objects : (digest * string) list
  ; closing_head_bytes : string
  ; closing_head : head
  }

(* Open message objects with their bytes, in order, each checked against its
   digest. *)
let open_objects ~read_object digests =
  let+ rev_objects =
    List.fold_left
      (fun acc digest ->
         let* rev_objects = acc in
         let+ bytes = read_checked ~read_object digest in
         (digest, bytes) :: rev_objects)
      (Ok []) digests
  in
  List.rev rev_objects
;;

(* A bundle holds each message's written bytes, and an open message's object
   is those bytes, so the open turn closes from its objects alone. The chain
   through the messages stays, so the content digest does too. *)
let close_open_turn ~read_object head =
  match head.history.open_messages with
  | [] -> Ok None
  | open_messages ->
    let* objects = open_objects ~read_object open_messages in
    let bytes = bundle_bytes_of_objects objects in
    let bundle = digest_of_bytes bytes in
    let closed =
      { bundle; messages = List.length open_messages; chain = history_chain head.history }
    in
    let segment, turns, segments = pack head.history.segment (head.history.turns @ [ closed ]) [] in
    let head = { head with history = { segment; turns; open_messages = [] } } in
    Ok
      (Some
         { closing_objects = segments @ [ bundle, bytes ]
         ; closing_head_bytes = Yojson.Safe.to_string (head_json head)
         ; closing_head = head
         })
;;

(* ── Saving onto the stored head ────────────────────────── *)

type onto_refusal =
  | Onto_not_proven
  | Onto_not_at_base
  | Onto_objects_absent
  | Onto_rewrites_closed_turns of
      { diverges_at : int
      ; rewritable_from : int
      }

type onto_error =
  | Onto_refused of onto_refusal
  | Onto_unencodable of Error.t
  | Onto_unreadable of load_error

let onto_error_to_string = function
  | Onto_refused Onto_not_proven -> "the stored head is not the head the proof names"
  | Onto_refused Onto_not_at_base ->
    "the checkpoint does not begin with the first message of the tail the proof holds"
  | Onto_refused Onto_objects_absent -> "the stored head names an object the store does not hold"
  | Onto_refused (Onto_rewrites_closed_turns { diverges_at; rewritable_from }) ->
    Printf.sprintf
      "the messages leave the proven ones at %d, before %d, where the last closed turn the \
       head names begins"
      diverges_at rewritable_from
  | Onto_unencodable error -> Error.to_string error
  | Onto_unreadable error -> load_error_to_string error
;;

(* How many of [messages] are, position by position, the messages [proof]
   holds. *)
let proven_prefix proof (messages : Types.message array) =
  let limit = min (Weak.length proof.proof_messages) (Array.length messages) in
  let rec count index =
    if index < limit
       && (match Weak.get proof.proof_messages index with
           | Some message -> message == messages.(index)
           | None -> false)
    then count (index + 1)
    else index
  in
  count 0
;;

type digest_onto_error =
  | Digest_prefix_not_proven
  | Digest_proof_not_confirmed
  | Digest_unencodable of Error.t

let digest_onto_error_to_string = function
  | Digest_prefix_not_proven ->
    "the checkpoint's first messages are not every message the proof holds"
  | Digest_proof_not_confirmed ->
    "the proof's chain is over stored bytes this build has not confirmed it encodes"
  | Digest_unencodable error -> Error.to_string error
;;

(* The messages after every message [proof] holds, by identity, or [None]
   when [messages] does not begin with all of them. The walk stops at the
   first message that is not the proof's, so trying a proof that does not
   cover the checkpoint costs about one comparison. A tail's proof that
   holds no message cannot show that [messages] begin at its base. *)
let after_proven proof messages =
  let held = Weak.length proof.proof_messages in
  let rec walk index messages =
    if index = held
    then Some messages
    else
      match messages with
      | [] -> None
      | message :: rest ->
        (match Weak.get proof.proof_messages index with
         | Some proven when proven == message -> walk (index + 1) rest
         | Some _ | None -> None)
  in
  if held = 0 && proof.proof_base.base_messages > 0 then None else walk 0 messages
;;

let covers proof (cp : Checkpoint_types.t) = Option.is_some (after_proven proof cp.messages)

(* The content digest of a head with [cp]'s header whose history is [chain]
   stepped over [messages]: only those messages are encoded. *)
let digest_over ~chain messages (cp : Checkpoint_types.t) =
  let* (before_messages, after_messages), _decoded_header =
    Checkpoint_codec.validated_fields_around_messages cp
  in
  let* header_json, system_prompt_json, tools_json =
    split_header ~before_messages ~after_messages
  in
  let rec chain_over chain = function
    | [] -> Ok chain
    | message :: rest ->
      let* entry = encoded_entry message in
      chain_over (chain_step chain entry.digest) rest
  in
  let* chain = chain_over chain messages in
  let header_objects =
    { system_prompt = fst (object_of_json system_prompt_json)
    ; tools = fst (object_of_json tools_json)
    }
  in
  Ok (content_digest_of ~header_bytes:(content_header_bytes ~header_json ~header_objects) ~chain)
;;

(* The proof's chain covers its messages, so a checkpoint that begins with
   all of them continues that chain over the messages after them. Only those
   are encoded. A shorter proven prefix would need the chain at a position
   inside the proof, which the proof does not hold. *)
let digest_after_proven proof newer cp = digest_over ~chain:proof.proof_chain newer cp

let content_digest_onto proof (cp : Checkpoint_types.t) =
  match after_proven proof cp.messages, proof.proof_encoding with
  | None, (Encoded_by_this_build | Stored_bytes) -> Error Digest_prefix_not_proven
  | Some (_ : Types.message list), Stored_bytes -> Error Digest_proof_not_confirmed
  | Some newer, Encoded_by_this_build ->
    digest_after_proven proof newer cp |> Result.map_error (fun error -> Digest_unencodable error)
;;

(* Equal content digests mean equal chains, so the proven messages' stored
   digests are the digests this build gives them: a chain step hashes the
   chain before it with the message's digest. A checkpoint that does not
   begin with the proof's messages is digested as a whole history. *)
let confirm_proof proof (cp : Checkpoint_types.t) =
  let begins = after_proven proof cp.messages in
  let* full =
    match begins with
    | Some (_ : Types.message list) -> digest_over ~chain:proof.proof_base.base_chain cp.messages cp
    | None -> digest_over ~chain:chain_start cp.messages cp
  in
  let confirmed =
    match begins, proof.proof_encoding with
    | None, (Encoded_by_this_build | Stored_bytes) -> None
    | Some (_ : Types.message list), Encoded_by_this_build -> Some proof
    | Some newer, Stored_bytes ->
      (match digest_after_proven proof newer cp with
       | Ok onto when String.equal onto full -> Some { proof with proof_encoding = Encoded_by_this_build }
       | Ok (_ : digest) | Error (_ : Error.t) -> None)
  in
  Ok (full, confirmed)
;;

(* Equal heads name the same bytes. Only a source that also proves their
   decoded values re-encode to those bytes can certify a fresh load. *)
let with_encoding_of ~confirmed proof =
  match confirmed.proof_encoding, proof.proof_encoding with
  | Encoded_by_this_build, Stored_bytes
    when confirmed.decoded_encoding = Same_as_held
         && String.equal confirmed.proof_content proof.proof_content
         && confirmed.proof_base.base_messages <= proof.proof_base.base_messages ->
    { proof with proof_encoding = Encoded_by_this_build; decoded_encoding = Same_as_held }
  | (Encoded_by_this_build | Stored_bytes), (Encoded_by_this_build | Stored_bytes) -> proof
;;

(* A closed turn's messages as their digests and written bytes, read from
   its bundle. Each slice is checked against the bundle's header, and the
   slices against the turn's message count and its chain from [before].
   Nothing is decoded. *)
let turn_objects ~read_object ~before (turn : turn) =
  let* bytes = read_checked ~read_object turn.bundle in
  let* objects =
    bundle_entries_with ~bundle:turn.bundle bytes ~decode_slice:(fun ~digest bytes ~off ~len ->
      Ok (digest, String.sub bytes off len))
  in
  let held = List.length objects in
  if held <> turn.messages
  then
    Error
      (Turn_mismatch
         { bundle = turn.bundle
         ; detail = Printf.sprintf "it holds %d messages, the turn names %d" held turn.messages
         })
  else if
    not
      (String.equal
         (List.fold_left (fun chain (digest, _) -> chain_step chain digest) before objects)
         turn.chain)
  then Error (Turn_mismatch { bundle = turn.bundle; detail = "its messages give another chain" })
  else Ok objects
;;

(* Where a save onto a head starts to differ from it: after the head's
   closed turns, keeping the first of its open messages, or inside the last
   closed turn the head names itself, keeping the first [kept] of its
   messages and writing that turn again. *)
type onto_start =
  | After_closed_turns of digest list
  | Inside_last_turn of
      { earlier : turn list
      ; last : turn
      ; kept : int
      }

let find_onto_start (history : history) ~count ~proven =
  let closed_end = count - List.length history.open_messages in
  if proven >= closed_end
  then Ok (After_closed_turns (take (proven - closed_end) history.open_messages))
  else (
    match List.rev history.turns with
    | last :: earlier when proven >= closed_end - last.messages ->
      Ok
        (Inside_last_turn
           { earlier = List.rev earlier; last; kept = proven - (closed_end - last.messages) })
    | last :: (_ : turn list) ->
      Error
        (Onto_rewrites_closed_turns
           { diverges_at = proven; rewritable_from = closed_end - last.messages })
    | [] ->
      Error (Onto_rewrites_closed_turns { diverges_at = proven; rewritable_from = closed_end }))
;;

let plan_onto ~read_object ~onto ?(absent = []) proof boundary (cp : Checkpoint_types.t) =
  let refused refusal = Error (Onto_refused refusal) in
  let history = onto.history in
  let count = message_count history in
  if count <> proof_message_count proof
     || not (String.equal (head_content_digest onto) proof.proof_content)
  then refused Onto_not_proven
  else if not (List.is_empty absent)
  then refused Onto_objects_absent
  else (
    let messages = Array.of_list cp.messages in
    let length = Array.length messages in
    (* [proven] counts the checkpoint's messages, which start at the proof's
       base; the head's positions count from its first message. *)
    let proven = proven_prefix proof messages in
    let base = proof.proof_base.base_messages in
    match
      if base > 0 && proven = 0
      then Error Onto_not_at_base
      else find_onto_start history ~count ~proven:(base + proven)
    with
    | Error refusal -> refused refusal
    | Ok start ->
      let unencodable result = Result.map_error (fun error -> Onto_unencodable error) result in
      let unreadable result = Result.map_error (fun error -> Onto_unreadable error) result in
      let* (before_messages, after_messages), decoded_header =
        unencodable (Checkpoint_codec.validated_fields_around_messages cp)
      in
      let* header_json, system_prompt_json, tools_json =
        unencodable (split_header ~before_messages ~after_messages)
      in
      (* The closed turns kept as the head names them, the chain where they
         end, and the proven messages after them: their digests, and the
         objects this plan writes or bundles for them. An open message the
         head names is already stored, so a continuing turn writes nothing
         for it. *)
      let* kept_turns, kept_chain, carried_digests, carried_objects =
        match start, boundary with
        | After_closed_turns kept_open, Turn_continues ->
          Ok (history.turns, closed_chain history.segment history.turns, kept_open, [])
        | After_closed_turns kept_open, (Turn_closes | Turn_closes_before _) ->
          let+ objects = unreadable (open_objects ~read_object kept_open) in
          history.turns, closed_chain history.segment history.turns, kept_open, objects
        | Inside_last_turn { earlier; last; kept }, (Turn_continues | Turn_closes | Turn_closes_before _) ->
          let before = closed_chain history.segment earlier in
          let+ objects = unreadable (turn_objects ~read_object ~before last) in
          let objects = take kept objects in
          earlier, before, List.map fst objects, objects
      in
      let carried_chain = List.fold_left chain_step kept_chain carried_digests in
      let rec encode chain rev_entries index =
        if index = length
        then Ok (chain, List.rev rev_entries)
        else
          let* entry = unencodable (encoded_entry ~for_save:true messages.(index)) in
          encode (chain_step chain entry.digest) (entry :: rev_entries) (index + 1)
      in
      let* chain, entries = encode carried_chain [] proven in
      let new_objects = List.map (fun (entry : entry) -> entry.digest, entry.bytes) entries in
      let ((system_prompt, _) as system_prompt_object) = object_of_json system_prompt_json in
      let ((tools, _) as tools_object) = object_of_json tools_json in
      let header_objects = { system_prompt; tools } in
      let header_writes =
        List.filter_map
          (fun (((digest, _) as written), named) ->
             if String.equal (named onto.header_objects) digest then None else Some written)
          [ system_prompt_object, (fun (objects : header_objects) -> objects.system_prompt)
          ; tools_object, (fun (objects : header_objects) -> objects.tools)
          ]
      in
      let closed, open_messages, written =
        match boundary with
        | Turn_closes ->
          (match carried_objects @ new_objects with
           | [] -> kept_turns, [], []
           | closing ->
             let bytes = bundle_bytes_of_objects closing in
             let bundle = digest_of_bytes bytes in
             ( kept_turns @ [ { bundle; messages = List.length closing; chain } ]
             , []
             , [ bundle, bytes ] ))
        | Turn_closes_before { open_from } ->
          (* The carried messages start where the kept turns end. *)
          let objects = carried_objects @ new_objects in
          let kept_end = proven - List.length carried_digests in
          let closing_count =
            Int.max 0 (Int.min (open_from - kept_end) (List.length objects))
          in
          let closing = List.filteri (fun index _ -> index < closing_count) objects in
          let opening = List.filteri (fun index _ -> index >= closing_count) objects in
          let closed, bundle_written =
            match closing with
            | [] -> kept_turns, []
            | _ :: _ ->
              let bytes = bundle_bytes_of_objects closing in
              let bundle = digest_of_bytes bytes in
              let closing_chain =
                List.fold_left (fun chain (digest, _) -> chain_step chain digest) kept_chain closing
              in
              ( kept_turns @ [ { bundle; messages = closing_count; chain = closing_chain } ]
              , [ bundle, bytes ] )
          in
          ( closed
          , List.map fst opening
          , bundle_written
            @ unwritten_open_objects ~previous_open:history.open_messages opening )
        | Turn_continues ->
          ( kept_turns
          , carried_digests @ List.map fst new_objects
          , unwritten_open_objects ~previous_open:history.open_messages
              (carried_objects @ new_objects) )
      in
      let segment, turns, segments = pack history.segment closed [] in
      let head =
        { header =
            { session_id = decoded_header.session_id
            ; turn_count = decoded_header.turn_count
            ; created_at = decoded_header.created_at
            }
        ; header_json
        ; header_objects
        ; history = { segment; turns; open_messages }
        }
      in
      let content =
        content_digest_of ~header_bytes:(content_header_bytes ~header_json ~header_objects) ~chain
      in
      let decoded_encoding =
        if proof.decoded_encoding = Same_as_held
           && List.for_all (fun entry -> decoded_encoding_of_entry entry = Same_as_held) entries
        then Same_as_held
        else Unproven
      in
      Ok
        { objects = header_writes @ segments @ written
        ; head_bytes = Yojson.Safe.to_string (head_json head)
        ; head
        ; content
        ; written =
            proof_of ~content ~chain ~history:head.history ~encoding:proof.proof_encoding
              ~decoded_encoding ~base:proof.proof_base messages
        })
;;

(* ── Saving a tail after its base ───────────────────────── *)

type after_base_refusal =
  | Base_not_in_head
  | Base_objects_absent

type after_base_error =
  | After_base_refused of after_base_refusal
  | After_base_unencodable of Error.t
  | After_base_unreadable of load_error

let after_base_error_to_string = function
  | After_base_refused Base_not_in_head ->
    "the stored head has no closed turn ending at the base with the base's chain"
  | After_base_refused Base_objects_absent ->
    "the stored head names a segment or a turn before the base the store does not hold"
  | After_base_unencodable error -> Error.to_string error
  | After_base_unreadable error -> load_error_to_string error
;;

(* What a save after [base] keeps of [head]: the segment and the closed
   turns before the base, and the closed turns after it, oldest first, read
   as a tail from the base reads them. [None] when no closed turn of [head]
   ends at the base's message count with the base's chain. *)
type at_base =
  { kept_segment : segment_ref option
  ; kept : turn list
  ; after : turn list
  }

let at_base ~read_object ~(base : tail_base) head =
  let+ found = tail_turns ~read_object ~from:base.base_messages head.history in
  if found.base.base_messages = base.base_messages
     && String.equal found.base.base_chain base.base_chain
  then
    Some
      { kept_segment = found.before_segment
      ; kept = found.before_turns
      ; after =
          (match found.segment_turns with
           | Some (turns, (_ : segment_ref)) -> turns
           | None -> [])
          @ found.head_turns
      }
  else None
;;

let plan_after_base ~read_object ~onto ?(absent = []) ~(base : tail_base) boundary (cp : Checkpoint_types.t) =
  let refused refusal = Error (After_base_refused refusal) in
  let absent = Digest_set.of_list absent in
  let present digest = not (Digest_set.mem digest absent) in
  let segments_present =
    match onto.history.segment with
    | None -> true
    | Some segment -> present segment.segment
  in
  if not segments_present
  then refused Base_objects_absent
  else (
    match at_base ~read_object ~base onto with
    | Error error -> Error (After_base_unreadable error)
    | Ok None -> refused Base_not_in_head
    | Ok (Some { kept_segment; kept; after }) when List.for_all (fun (turn : turn) -> present turn.bundle) kept ->
      let unencodable result = Result.map_error (fun error -> After_base_unencodable error) result in
      let* (before_messages, after_messages), decoded_header =
        unencodable (Checkpoint_codec.validated_fields_around_messages cp)
      in
      let* header_json, system_prompt_json, tools_json =
        unencodable (split_header ~before_messages ~after_messages)
      in
      (* Positions count from the base: [chains.(i)] is the chain through the
         head's messages before the base and the first [i] of [cp]'s. *)
      let messages = Array.of_list cp.messages in
      let length = Array.length messages in
      let chains = Array.make (length + 1) base.base_chain in
      let rec encode rev_entries index =
        if index = length
        then Ok (Array.of_list (List.rev rev_entries))
        else
          let* entry = unencodable (encoded_entry ~for_save:true messages.(index)) in
          chains.(index + 1) <- chain_step chains.(index) entry.digest;
          encode (entry :: rev_entries) (index + 1)
      in
      let* entries = encode [] 0 in
      let ((system_prompt, _) as system_prompt_object) = object_of_json system_prompt_json in
      let ((tools, _) as tools_object) = object_of_json tools_json in
      let header_objects = { system_prompt; tools } in
      let header_writes =
        List.filter_map
          (fun (((digest, _) as written), named) ->
             if String.equal (named onto.header_objects) digest && present digest
             then None
             else Some written)
          [ system_prompt_object, (fun (objects : header_objects) -> objects.system_prompt)
          ; tools_object, (fun (objects : header_objects) -> objects.tools)
          ]
      in
      (* The head's turns after the base stay while [cp]'s messages
         reproduce their chains, as {!plan_save} keeps a previous head's. *)
      let kept_after, restored, covered = kept_turns ~absent ~from:0 entries chains after in
      let closed, open_messages, written =
        close_entries ~kept:(kept @ kept_after) ~covered
          ~previous_open:(List.filter present onto.history.open_messages)
          entries chains boundary
      in
      let segment, turns, segments = pack kept_segment closed [] in
      let head =
        { header =
            { session_id = decoded_header.session_id
            ; turn_count = decoded_header.turn_count
            ; created_at = decoded_header.created_at
            }
        ; header_json
        ; header_objects
        ; history = { segment; turns; open_messages }
        }
      in
      let content =
        content_digest_of
          ~header_bytes:(content_header_bytes ~header_json ~header_objects)
          ~chain:chains.(length)
      in
      let encoding, decoded_encoding = encodings_of entries in
      Ok
        { objects = header_writes @ restored @ segments @ written
        ; head_bytes = Yojson.Safe.to_string (head_json head)
        ; head
        ; content
        ; written =
            proof_of ~content ~chain:chains.(length) ~history:head.history ~encoding ~decoded_encoding
              ~base messages
        }
    | Ok (Some { kept_segment = (_ : segment_ref option); kept = (_ : turn list); after = (_ : turn list) }) ->
      refused Base_objects_absent)
;;
