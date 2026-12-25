open Result.Syntax
module Batch = Execution_batch_validation
module Event = Execution_event
module Frame = Execution_wal_frame
module Sha256 = Agent_core_sha256

type failure = Batch.failure

let corrupt ~offset detail = Error { Batch.offset; detail }

let fields ~offset ~context ~required payload =
  match Yojson.Safe.from_string payload with
  | json ->
    Execution_json.object_fields
      ~context:("execution " ^ context)
      ~required
      ~optional:[]
      json
    |> Result.map_error (fun detail -> { Batch.offset; detail })
  | exception Yojson.Json_error detail ->
    corrupt ~offset (context ^ " is invalid JSON: " ^ detail)
;;

let field ~offset fields read name =
  read name fields |> Result.map_error (fun detail -> { Batch.offset; detail })
;;

let events_digest ~offset fields =
  let* value = field ~offset fields Execution_json.string_field "events_sha256" in
  match Sha256.consistent_of_hex_opt value with
  | Some _ -> Ok value
  | None -> corrupt ~offset "invalid SHA-256 digest"
;;

let batch_begin_to_string (header : Batch.header) =
  Yojson.Safe.to_string
    (`Assoc
        [ "batch_id", `String header.batch_id
        ; "expected_next_seq", `Int header.expected_next_seq
        ; "count", `Int header.count
        ; "events_sha256", `String header.events_sha256
        ])
;;

let batch_begin_of_string ~offset payload =
  let* obj =
    fields
      ~offset
      ~context:"batch begin"
      ~required:[ "batch_id"; "expected_next_seq"; "count"; "events_sha256" ]
      payload
  in
  let* batch_id = field ~offset obj Execution_json.string_field "batch_id" in
  let trimmed = String.trim batch_id in
  if String.equal trimmed "" || not (String.equal batch_id trimmed)
  then corrupt ~offset "invalid batch identity"
  else
    let int_field = field ~offset obj Execution_json.int_field in
    let* expected_next_seq = int_field "expected_next_seq" in
    let* count = int_field "count" in
    let* events_sha256 = events_digest ~offset obj in
    if expected_next_seq <= 0
    then corrupt ~offset "batch sequence must be positive"
    else if count <= 0
    then corrupt ~offset "batch count must be positive"
    else (
      let header = { Batch.batch_id; expected_next_seq; count; events_sha256 } in
      if String.equal payload (batch_begin_to_string header)
      then Ok header
      else corrupt ~offset "batch begin bytes are not canonical")
;;

let footer_of_header (header : Batch.header) : Batch.footer =
  { batch_id = header.batch_id
  ; first_seq = header.expected_next_seq
  ; last_seq = header.expected_next_seq + (header.count - 1)
  ; count = header.count
  ; events_sha256 = header.events_sha256
  }
;;

let batch_commit_to_string (footer : Batch.footer) =
  Yojson.Safe.to_string
    (`Assoc
        [ "batch_id", `String footer.batch_id
        ; "first_seq", `Int footer.first_seq
        ; "last_seq", `Int footer.last_seq
        ; "count", `Int footer.count
        ; "events_sha256", `String footer.events_sha256
        ])
;;

let batch_commit_of_string ~offset payload =
  let* obj =
    fields
      ~offset
      ~context:"batch commit"
      ~required:[ "batch_id"; "first_seq"; "last_seq"; "count"; "events_sha256" ]
      payload
  in
  let* batch_id = field ~offset obj Execution_json.string_field "batch_id" in
  let int_field = field ~offset obj Execution_json.int_field in
  let* first_seq = int_field "first_seq" in
  let* last_seq = int_field "last_seq" in
  let* count = int_field "count" in
  let* events_sha256 = events_digest ~offset obj in
  let footer = { Batch.batch_id; first_seq; last_seq; count; events_sha256 } in
  if String.equal payload (batch_commit_to_string footer)
  then Ok footer
  else corrupt ~offset "batch commit bytes are not canonical"
;;

(* The index is immutable. No payload or file handle is retained. Both
   append and recovery record the identity of the same physical event. *)
module Index = struct
  module By_sequence = Map.Make (Int)

  type location =
    { seq : int
    ; frame_offset : int64
    ; payload_length : int
    ; next_offset : int64
    ; payload_digest : string
    }

  type t = location By_sequence.t

  let empty = By_sequence.empty
  let add t location = By_sequence.add location.seq location t
  let find t seq = By_sequence.find seq t
  let seq location = location.seq
  let offset location = location.frame_offset

  let location ~seq ~frame_offset ~next_offset ~payload_digest ~payload_length =
    { seq; frame_offset; payload_length; next_offset; payload_digest }
  ;;

  let matches location (frame : Frame.t) =
    frame.kind = Event_record
    && Int64.equal
         frame.payload_offset
         (Int64.add location.frame_offset (Int64.of_int Frame.header_size))
    && String.length frame.payload = location.payload_length
    && Int64.equal frame.next_offset location.next_offset
    && String.equal frame.payload_digest location.payload_digest
  ;;
end

type scan_mode =
  | Rebuild_durable_index
  | Read_only_events

type batch =
  { progress : Batch.in_progress
  ; header : Batch.header
  ; context : Sha256.ctx
  }

type phase =
  | Between_batches of int
  | In_batch of batch
  | Awaiting_footer of
      { progress : Batch.in_progress
      ; expected : Batch.footer
      ; digest : string
      }

type t =
  { correlation_id : Event.Correlation_id.t
  ; offset : int64
  ; phase : phase
  ; events_rev : Event.t list
  ; index : Index.t option
  }

type pending_event =
  { before : t
  ; frame : Frame.t
  ; batch : batch
  }

let start ~correlation_id ~first_offset ~committed_seq ~mode =
  let index =
    match mode with
    | Rebuild_durable_index -> Some Index.empty
    | Read_only_events -> None
  in
  { correlation_id
  ; offset = first_offset
  ; phase = Between_batches committed_seq
  ; events_rev = []
  ; index
  }
;;

let offset t = t.offset

type step =
  | Advanced of t
  | Decode of pending_event

let step t (frame : Frame.t) =
  let offset = t.offset in
  let advance phase = Advanced { t with phase; offset = frame.next_offset } in
  match t.phase with
  | Between_batches committed_seq ->
    (match frame.kind with
     | Batch_begin ->
       let* header = batch_begin_of_string ~offset frame.payload in
       let+ progress =
         Batch.start ~offset ~committed_seq ~correlation_id:t.correlation_id header
       in
       advance (In_batch { progress; header; context = Sha256.empty })
     | Metadata | Event_record | Batch_commit ->
       corrupt ~offset "expected a batch begin frame")
  | In_batch batch ->
    (match frame.kind with
     | Event_record -> Ok (Decode { before = t; frame; batch })
     | Metadata | Batch_begin | Batch_commit ->
       corrupt ~offset "batch contains a non-event frame")
  | Awaiting_footer { progress; expected; digest } ->
    (match frame.kind with
     | Batch_commit ->
       (* Bound both strings from the earlier header before re-encoding.
          The hex reader can accept whitespace between digits. Only a
          byte-exact footer can skip parsing, and both paths still check
          the digest of the actual events in [Batch.finish]. *)
       let* footer =
         if String.length frame.payload <= Sys.io_buffer_size
            && String.length expected.batch_id <= String.length frame.payload
            && String.length expected.events_sha256 = String.length digest
            && String.equal frame.payload (batch_commit_to_string expected)
         then Ok expected
         else batch_commit_of_string ~offset frame.payload
       in
       let+ validated = Batch.finish progress ~offset ~digest footer in
       advance (Between_batches (Batch.last_seq validated))
     | Metadata | Batch_begin | Event_record ->
       corrupt ~offset "batch is missing its commit frame")
;;

let payload pending = pending.frame.payload

let accept { before; frame; batch } event =
  let+ progress = Batch.accept_event batch.progress ~offset:before.offset event in
  let finish digest =
    Awaiting_footer { progress; expected = footer_of_header batch.header; digest }
  in
  let phase =
    if batch.header.count = 1
    then finish (Frame.single_payload_digest frame.payload)
    else (
      let context = Frame.feed_payload_digest batch.context frame.payload in
      if Batch.remaining progress = 0
      then finish (Frame.finish_payload_digest context)
      else In_batch { batch with progress; context })
  in
  let index =
    match before.index with
    | None -> None
    | Some index ->
      let location =
        Index.location
          ~seq:(Event.seq event)
          ~frame_offset:before.offset
          ~next_offset:frame.next_offset
          ~payload_digest:frame.payload_digest
          ~payload_length:(String.length frame.payload)
      in
      Some (Index.add index location)
  in
  { before with
    offset = frame.next_offset
  ; phase
  ; events_rev = event :: before.events_rev
  ; index
  }
;;

let decode_window first ~following ~check ~decode =
  let start = first.frame.next_offset in
  let length = String.length following in
  let limit = Int64.add start (Int64.of_int length) in
  let rec consume pending =
    check ();
    match decode (payload pending) with
    | Error detail -> corrupt ~offset:pending.before.offset detail
    | Ok event ->
      check ();
      let* t = accept pending event in
      next t
  and next t =
    check ();
    let offset = t.offset in
    let pos = Int64.to_int (Int64.sub offset start) in
    if length - pos < Frame.header_size
    then Ok t
    else (
      let bytes = String.sub following pos Frame.header_size in
      let fail detail = { Batch.offset; detail } in
      let* header = Frame.decode_header ~offset ~limit bytes |> Result.map_error fail in
      match header with
      | None -> Ok t
      | Some header ->
        let payload = String.sub following (pos + Frame.header_size) header.payload_length in
        let* frame = Frame.verify header payload |> Result.map_error fail in
        let* action = step t frame in
        (match action with
         | Advanced t -> next t
         | Decode pending -> consume pending))
  in
  consume first
;;

type boundary =
  | End_of_store
  | Incomplete_frame

let finish t boundary =
  let offset = t.offset in
  match t.phase, boundary with
  | Between_batches seq, End_of_store ->
    Ok (seq, Option.value t.index ~default:Index.empty, t.events_rev)
  | Between_batches _, Incomplete_frame ->
    corrupt ~offset "committed batch begin frame is incomplete"
  | In_batch _, (End_of_store | Incomplete_frame) ->
    corrupt ~offset "committed event frame is incomplete"
  | Awaiting_footer _, (End_of_store | Incomplete_frame) ->
    corrupt ~offset "committed batch commit frame is incomplete"
;;
