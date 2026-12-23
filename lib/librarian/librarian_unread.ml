module Digest = Agent_core.Checkpoint_objects
module Cursor = Librarian_cursor
module Laws = Librarian_reader_laws
module Log = Keeper_turn_log
module Store = Keeper_turn_log_store
module Scan = Private_jsonl_scan

type record =
  | Checkpoint of
      { slices : Log.slice list
      ; internal : Librarian_unit.range
      }
  | Official_files of
      { history : Librarian_unit.range
      ; internal : Librarian_unit.range
      }
  | Every_record of
      { slices : Log.slice list
      ; history : Librarian_unit.range
      ; internal : Librarian_unit.range
      }

type segment =
  { record : record
  ; chat : Librarian_unit.range
  ; external_rows : Librarian_unit.range
  }

type source =
  | Turn of
      { turn : int
      ; outcome : Log.outcome
      ; opened : Librarian_read_unit.opened_line
      ; unattributed : segment
      ; own : segment
      }
  | Announced_reset of
      { cause : Log.announced
      ; segment : segment
      }

type span =
  { line : int
  ; past_line : int
  ; at : float
  ; from : Log.mark
  ; through : Log.mark
  ; next : Log.mark
  ; source : source
  ; resume : Librarian_unit.item_name option
  }

type unreadable =
  | Undecodable of Store.undecodable
  | Out_of_order of Log.order_error

type stop =
  | Log_end
  | Limit_reached
  | Unannounced_reset of
      { line : int
      ; past_line : int
      ; before : Log.mark
      ; after : Log.mark
      }
  | Unreadable_line of
      { offset : int
      ; past_line : int
      ; from : Log.mark
      ; sha : Agent_core.Checkpoint_objects.digest
      ; reason : unreadable
      }

type reading =
  { spans : span list
  ; stop : stop
  ; bytes : int
  }

type read_error =
  | Fault of Librarian_unit.input_fault
  | Unread of { detail : string }

type until =
  | To_end
  | First_with_items of int

let non_empty ({ from; until } : Librarian_unit.range) = until > from

let takes_a_message slices = List.exists (fun ({ take; _ } : Log.slice) -> take > 0) slices

let record_has_items = function
  | Checkpoint { slices; internal } -> takes_a_message slices || non_empty internal
  | Official_files { history; internal } -> non_empty history || non_empty internal
  | Every_record { slices; history; internal } ->
    takes_a_message slices || non_empty history || non_empty internal
;;

let segment_has_items { record; chat; external_rows } =
  record_has_items record || non_empty chat || non_empty external_rows
;;

let has_items span =
  match span.source with
  | Turn { unattributed; own; _ } -> segment_has_items unattributed || segment_has_items own
  | Announced_reset { segment; _ } -> segment_has_items segment
;;

(* What a history clear closes is the end of its conversation. A recovering
   purge drops what follows a break and the conversation goes on. *)
let clears span =
  match span.source with
  | Announced_reset { cause = Cleared; _ } -> true
  | Announced_reset { cause = Recovered; _ } | Turn _ -> false
;;

let conversation_of spans = Librarian_delivery_laws.conversation_of has_items clears spans

(* A partial position orders an item within one specific partition of
   the stores. If replay can no longer split the turn, a later store's
   items can move ahead of the position and silently disappear. Bind
   the coordinates, not the available content: missing stores remain
   reportable as missing. This encoding is part of the persisted cursor. *)
let partition (span : span) (name : Librarian_unit.item_name) =
  let range ({ from; until } : Librarian_unit.range) =
    `List [ `Int from; `Int until ]
  in
  let slices xs = `List (List.map Keeper_turn_log_codec.slice_to_json xs) in
  let segment { chat; external_rows; record } =
    let entries =
      match record with
      | Checkpoint { slices = xs; internal } -> [ slices xs; `Null; range internal ]
      | Official_files { history; internal } -> [ `Null; range history; range internal ]
      | Every_record { slices = xs; history; internal } ->
        [ slices xs; range history; range internal ]
    in
    `List (range chat :: range external_rows :: entries)
  in
  let parts =
    match span.source with
    | Turn { turn; unattributed; own; _ } -> [ `Int turn; segment unattributed; segment own ]
    | Announced_reset { segment = reset; _ } -> [ segment reset ]
  in
  let mark = Keeper_turn_log_codec.mark_to_json in
  `List
    [ `String "turn-partition-v1"; `Int span.line; `Int span.past_line
    ; `String (Librarian_log_codec.store_token name.store); `Int name.at
    ; mark span.from; mark span.through; mark span.next; `List parts ]
  |> Yojson.Safe.to_string
  |> Digest.digest_of_bytes
;;

let reach ~passed span (within : Librarian_log.within) : Librarian_read_result.reach =
  let whole, within =
    match within with
    | Whole -> true, Librarian_log.Whole
    | Item name | Bound_item (name, _) -> false, Bound_item (name, partition span name)
  in
  let turn_log_offset, covered =
    Laws.advance span.line span.past_line span.from span.next whole
  in
  let conversation =
    (* A unit read partway has not reached the clear that closed it. *)
    Librarian_delivery_laws.conversation_of
      (fun (unit_, (_ : bool)) -> has_items unit_)
      (fun (unit_, read_whole) -> read_whole && clears unit_)
      (List.map (fun unit_ -> unit_, true) passed @ [ span, whole ])
  in
  { line = span.line; within; covered; turn_log_offset; conversation }
;;

let has_unread = function
  | Error (Fault _ | Unread _) -> true
  | Ok { spans; stop; _ } ->
    let blocked =
      match stop with
      | Log_end | Limit_reached -> false
      | Unannounced_reset _ | Unreadable_line _ -> true
    in
    Librarian_delivery_laws.pending has_items blocked spans
;;

(* {1 What a unit holds} *)

(* Every store's range from where the unit starts to where it ends. *)
type ranges =
  { history : Librarian_unit.range
  ; internal : Librarian_unit.range
  ; chat : Librarian_unit.range
  ; external_rows : Librarian_unit.range
  }

let ranges ~(from : Log.mark) ~(through : Log.mark) =
  let same_session = String.equal from.session through.session in
  let official start until : Librarian_unit.range =
    { from = (if same_session then start else 0); until }
  in
  { history = official from.history_bytes through.history_bytes
  ; internal = official from.internal_bytes through.internal_bytes
  ; chat = { from = from.chat_bytes; until = through.chat_bytes }
  ; external_rows = { from = from.external_rows; until = through.external_rows }
  }
;;

(* §5.3: one turn's segment is read from its checkpoint when a slice takes
   a message, with the internal file's replies the checkpoint does not
   replay, and from the official-client files when none does. *)
let one_turn ~slices ({ history; internal; chat; external_rows } : ranges) =
  { record =
      (if takes_a_message slices
       then Checkpoint { slices; internal }
       else Official_files { history; internal })
  ; chat
  ; external_rows
  }
;;

(* §5.3: a stretch that can hold several turns is read from every record. *)
let stretch ~slices ({ history; internal; chat; external_rows } : ranges) =
  { record = Every_record { slices; history; internal }; chat; external_rows }
;;

let whole ~from ~through slices = stretch ~slices (ranges ~from ~through)

(* One store's range cut at [at], kept inside it. *)
let cut ({ from; until } : Librarian_unit.range) at : Librarian_unit.range * Librarian_unit.range =
  let at = Laws.cut from until at in
  { from; until = at }, { from = at; until }
;;

(* Where a turn's stores are cut between what no turn claims and what the
   turn closed (§5.3). *)
type split =
  | At_baseline of Log.mark
  | Not_split
  (* A [Reset] followed the turn's [Opened], or reading went past a line of
     the turn without reading it (§5.4). The turn claims nothing: every range
     and every slice of its [Closed] is unattributed. *)

let checked_past ~first slices =
  let project ({ skip; take; _ } : Log.slice) =
    if skip < 0 || take < 0 then None else Some (skip, take)
  in
  if first < 0 then None else Librarian_width_laws.checked_past project max_int first slices
;;

(* An older item has no partition. A repaired opening can change the
   order just as a damaged one can. Inspect every declared range before
   an owned checkpoint can hide the official history file. *)
let legacy_position ~from ~through ~reset_since ~unattributed ~own
    (name : Librarian_unit.item_name) =
  let all = ranges ~from ~through in
  let file store (r : Librarian_unit.range) =
    if non_empty r
    then Some (Librarian_unit.equal_store name.store store && r.from <= name.at && name.at < r.until)
    else None
  in
  let first = from.closed_messages in
  let past =
    Option.bind (checked_past ~first unattributed) (fun first -> checked_past ~first own)
  in
  match past with
  | None -> false
  | Some past ->
    let checkpoint =
      if first = past then None
      else Some (Librarian_unit.equal_store name.store Agent_core && first <= name.at && name.at < past)
    in
    Laws.legacy_turn reset_since
      (List.filter_map Fun.id
         [ file Chat all.chat; file External all.external_rows; checkpoint
         ; file History all.history; file Internal all.internal ])
;;

let turn_segments ~from ~(through : Log.mark) ~split ~unattributed ~own =
  let all = ranges ~from ~through in
  let end_of (range : Librarian_unit.range) = range.until in
  let trusted = match split with Not_split -> false | At_baseline _ -> true in
  let unattributed, own = Laws.attribute trusted unattributed own in
  let history_at, internal_at, chat_at, external_at =
    match split with
    | Not_split -> end_of all.history, end_of all.internal, end_of all.chat, end_of all.external_rows
    | At_baseline (baseline : Log.mark) ->
      let same_session = String.equal baseline.session through.session in
      let official range value = if same_session then value else end_of range in
      ( official all.history baseline.history_bytes
      , official all.internal baseline.internal_bytes
      , baseline.chat_bytes
      , baseline.external_rows )
  in
  let history_before, history_after = cut all.history history_at in
  let internal_before, internal_after = cut all.internal internal_at in
  let chat_before, chat_after = cut all.chat chat_at in
  let external_before, external_after = cut all.external_rows external_at in
  ( stretch ~slices:unattributed
      { history = history_before
      ; internal = internal_before
      ; chat = chat_before
      ; external_rows = external_before
      }
  , one_turn ~slices:own
      { history = history_after
      ; internal = internal_after
      ; chat = chat_after
      ; external_rows = external_after
      } )
;;

(* {1 Where reading stands among the lines} *)

(* What reading has of an open turn's lines before its [Closed] (§5.4). *)
type turn_start = (Librarian_read_unit.opened, Log.mark) Laws.opening

type open_turn =
  { offset : int (** Byte offset of the [Opened] line. *)
  ; opening : turn_start
  }

(* {!Log.position} with what the open turn's [Opened] said. *)
type known =
  | Not_started
  | Between_turns
  | In_turn of
      { turn : open_turn
      ; reset_since : bool
      }

type place =
  | Resumed
  (* Reading started past the first line and has read no [Opened] or
     [Closed] yet, so whether a turn is open is not known. A [Reset] is in
     order either way. *)
  | Known of known

let position : known -> Log.position = function
  | Not_started -> Nothing_written
  | Between_turns -> Between_turns
  | In_turn { turn; reset_since } -> Turn_open { opened = turn.offset; reset_since }
;;

(* Where a line the order accepted leaves reading. *)
let known_after known ~at : Log.line -> known = function
  | Log_started _ | Closed _ -> Between_turns
  | Opened { runtime; task; stimuli; baseline; _ } ->
    In_turn
      { turn = { offset = at; opening = Seen ({ runtime; task; stimuli }, baseline) }
      ; reset_since = false
      }
  | Reset _ ->
    (match known with
     | In_turn { turn; reset_since = (_ : bool) } -> In_turn { turn; reset_since = true }
     | Not_started | Between_turns -> Between_turns)
;;

(* Where a line that reading went past without reading it leaves reading.
   What the line said is not known. *)
let known_after_passed : known -> known = function
  | In_turn { turn; reset_since } ->
    In_turn { turn = { turn with opening = Laws.passed turn.opening }; reset_since }
  | (Not_started | Between_turns) as known -> known
;;

(* What a turn's [Closed] takes from the lines before it: what its [Opened]
   said, and where its stores are cut. *)
let opened_and_split ({ opening; offset = (_ : int) } : open_turn) ~reset_since
  : Librarian_read_unit.opened_line * split
  =
  match Laws.split opening reset_since with
  | Some opened, Some baseline -> Opened_read opened, At_baseline baseline
  | Some opened, None -> Opened_read opened, Not_split
  | None, _ -> Opened_passed, Not_split
;;

type walk =
  { place : place
  ; cursor : Cursor.t
  ; observed_length : int
  ; from : Log.mark (** Where the next unit starts. *)
  ; spans : span list (** Newest first. *)
  ; with_items : int
  ; bytes : int
  }

let read_failed error = Error (Unread { detail = Scan.error_to_string error })

(* How reading a turn's lines again from its [Opened] ended. *)
type replayed =
  | Replayed of
      { known : known
      ; bytes : int
      }
  | No_opened
  (* The [Closed] names a line that reads and is not an [Opened], or no line
     at all: that [Closed] is out of order. *)

type replaying =
  | Before_opened
  | Replaying of known

(* The lines of the turn whose [Opened] is at [turn], up to its [Closed] at
   [closed]: they say what the turn's [Opened] held and whether a [Reset]
   followed it.

   Reading stands at [start], past [turn]. A line before [start] that does
   not decode, or that the order refuses, is one reading already went past,
   and it is passed here too: the [Closed] is read without what that line
   said (§5.4). So no line before [start] stops a read.

   The lines from [start] to [closed] were read before this turn's lines
   are read again, each as an announced [Reset], which is in order anywhere.
   One of them that does not read now is a file that changed between the
   two reads. *)
let replay ~check ~reader ~start ~turn ~closed ~past_closed ~expected_row =
  let ended state bytes =
    match state with
    | Before_opened -> No_opened
    | Replaying known -> Replayed { known; bytes }
  in
  let not_read state ~at bytes : (_, (replayed, read_error) result) Scan.step =
    if not (Laws.earlier at start)
    then Stop (read_failed Scan.Moved)
    else (
      match state with
      | Before_opened ->
        Continue
          (Replaying (In_turn { turn = { offset = at; opening = Absent }; reset_since = false }), bytes)
      | Replaying known -> Continue (Replaying (known_after_passed known), bytes))
  in
  let read (state, bytes) ({ at; past; row; line } : Store.scanned)
    : (_, (replayed, read_error) result) Scan.step
    =
    check ();
    match Laws.replay_boundary at closed (Int.equal at closed && String.equal row expected_row) with
    | Found_close -> Stop (Ok (ended state bytes))
    | Moved -> Stop (read_failed Scan.Moved)
    | More ->
      let bytes = bytes + (past - at) in
      match line, state with
      | Error (_ : Store.undecodable), (Before_opened | Replaying _) -> not_read state ~at bytes
      | Ok (Opened _ as opened), Before_opened ->
        Continue (Replaying (known_after Not_started ~at opened), bytes)
      | Ok (Log_started _ | Closed _ | Reset _), Before_opened -> Stop (Ok No_opened)
      | Ok line, Replaying known ->
        (match Log.step (position known) ~offset:at line with
         | Ok (_ : Log.position) -> Continue (Replaying (known_after known ~at line), bytes)
         | Error (_ : Log.order_error) -> not_read state ~at bytes)
  in
  check ();
  match Store.scan_from reader ~from:turn ~require_row:true ~init:(Before_opened, 0) ~f:read with
  | Ok (Stopped (Ok No_opened)) | Error (Not_a_row_start _) ->
    (* A bad reference is skippable only if the referencing Closed is
       still there. A truncation between the two scans is a failed read. *)
    check ();
    (match Store.confirm_row reader ~at:closed ~past:past_closed ~matches:(String.equal expected_row) with
     | Ok () -> Ok No_opened
     | Error error -> read_failed error)
  | Ok (Stopped (Ok (Replayed _ as replayed))) -> Ok replayed
  | Ok (Stopped (Error error)) -> Error error
  | Ok (Reached_end ((_ : replaying), (_ : int))) -> read_failed Scan.Moved
  | Error (Scan_failed error) -> read_failed error
;;

let stopped walk stop = Scan.Stop (Ok (walk, stop))

let resume_at walk ~line = Laws.resume walk.cursor.through line

(* [row] is the line at [at] without its line break, and [past] is just past
   that line break. *)
let refused walk ~at ~past ~row reason =
  stopped walk
    (Unreadable_line
       { offset = at
       ; past_line = past
       ; from = walk.from
       ; sha = Agent_core.Checkpoint_objects.digest_of_bytes row
       ; reason
       })
;;

let lost_position walk =
  Scan.Stop (Error (Fault (Position_lost { offset = walk.cursor.offset; length = walk.observed_length })))
;;

let add_span ~until ~intact walk span =
  let same (a : Digest.digest) (b : Digest.digest) = String.equal (a :> string) (b :> string) in
  let compatible =
    match span.resume with
    | None -> true
    | Some name ->
      name.at >= 0 && name.at < max_int
      && Laws.same_partition same walk.cursor.partition (partition span name) intact
  in
  if not compatible then lost_position walk
  else (
    let items = has_items span in
    let with_items = if items then walk.with_items + 1 else walk.with_items in
    let walk = { walk with spans = span :: walk.spans; from = span.next; with_items } in
    (* A question shows one conversation: the units after a clear are the
       next question's. *)
    if Librarian_delivery_laws.ends_range (with_items > 0) (clears span)
    then stopped walk Limit_reached
    else (
      match until with
      | First_with_items count when items && with_items >= count -> stopped walk Limit_reached
      | To_end | First_with_items _ -> Scan.Continue walk))
;;

let on_reset ~until walk ~at ~past ~written ~(cause : Log.reset_cause) ~before ~after ~closed_before =
  match cause with
  | Unannounced -> stopped walk (Unannounced_reset { line = at; past_line = past; before; after })
  | Announced cause ->
    let resume = resume_at walk ~line:at in
    let intact =
      match walk.cursor.partition, resume with
      | None, Some name ->
        legacy_position ~from:walk.from ~through:before ~reset_since:true
          ~unattributed:closed_before ~own:[] name
      | Some _, _ | None, None -> false
    in
    add_span ~until ~intact walk
      { line = at
      ; past_line = past
      ; at = written
      ; from = walk.from
      ; through = before
      ; next = after
      ; source = Announced_reset { cause; segment = whole ~from:walk.from ~through:before closed_before }
      ; resume
      }
;;

let on_known ~until walk known ~at ~past ~row (line : Log.line) =
  match Log.step (position known) ~offset:at line with
  | Error error -> refused walk ~at ~past ~row (Out_of_order error)
  | Ok (_ : Log.position) ->
    let walk = { walk with place = Known (known_after known ~at line) } in
    (match line with
     | Log_started { mark; id = (_ : Log.Log_id.t); at = (_ : float) } ->
       Scan.Continue { walk with from = mark }
     | Opened _ -> Scan.Continue walk
     | Reset { cause; before; after; closed_before; at = written } ->
       on_reset ~until walk ~at ~past ~written ~cause ~before ~after ~closed_before
     | Closed { turn; at = closed_at; outcome; after; unattributed; own } ->
       (match known with
        | In_turn { turn = open_turn; reset_since } ->
          let opened, split = opened_and_split open_turn ~reset_since in
          let intact =
            match walk.cursor.partition, resume_at walk ~line:at with
            | None, Some name ->
              legacy_position ~from:walk.from ~through:after ~reset_since ~unattributed ~own name
            | Some _, _ | None, None -> false
          in
          let unattributed, own =
            turn_segments ~from:walk.from ~through:after ~split ~unattributed ~own
          in
          add_span ~until ~intact walk
            { line = at
            ; past_line = past
            ; at = closed_at
            ; from = walk.from
            ; through = after
            ; next = after
            ; source = Turn { turn; outcome; opened; unattributed; own }
            ; resume = resume_at walk ~line:at
            }
        (* The order refuses a [Closed] with no open turn before here. *)
        | Not_started | Between_turns ->
          refused walk ~at ~past ~row (Out_of_order Closed_without_open)))
;;

let on_line ~check ~reader ~until ~start walk ~at ~past ~row (line : Log.line) =
  match walk.place, line with
  | Known known, (Log_started _ | Opened _ | Closed _ | Reset _) ->
    on_known ~until walk known ~at ~past ~row line
  | Resumed, Reset { cause; before; after; closed_before; at = written } ->
    on_reset ~until walk ~at ~past ~written ~cause ~before ~after ~closed_before
  | Resumed, (Log_started _ | Opened _) -> on_known ~until walk Between_turns ~at ~past ~row line
  | Resumed, Closed { turn; _ } ->
    if not (Laws.earlier turn start)
    then on_known ~until walk Between_turns ~at ~past ~row line
    else (
      match replay ~check ~reader ~start ~turn ~closed:at ~past_closed:past ~expected_row:row with
      | Error error -> Scan.Stop (Error error)
      | Ok No_opened -> refused walk ~at ~past ~row (Out_of_order Closed_without_open)
      | Ok (Replayed { known; bytes }) ->
        on_known ~until { walk with bytes = walk.bytes + bytes } known ~at ~past ~row line)
;;

let checked_reader (cursor : Cursor.t) first =
  let expected = cursor.file in
  let replaced observed = Error (Fault (Turn_log_replaced { expected; observed })) in
  match (first : (Store.reader option, Store.read_error) result) with
  | Ok (Some reader) ->
    let observed = Some reader.start.id in
    (match Laws.check_cursor Log.Log_id.equal expected observed cursor.through cursor.offset with
     | Wrong_file -> replaced observed
     | Lost -> Error (Fault (Position_lost { offset = cursor.offset; length = reader.length }))
     | Read_rows -> Ok reader)
  | Ok None | Error (Row_undecodable _ | Log_start_missing) -> replaced None
  | Error (Read_failed { path; detail }) -> read_failed (Scan.Read_failed { path; detail })
  | Error Moved_while_reading -> read_failed Scan.Moved
;;

let read_cursor ~check first ~until (cursor : Cursor.t) =
  let start = cursor.offset in
  match checked_reader cursor first with
  | Error error -> Error error
  | Ok reader ->
    let init =
      { place = (if Int.equal start 0 then Known Not_started else Resumed)
      ; cursor
      ; observed_length = reader.length
      ; from = cursor.covered
      ; spans = []
      ; with_items = 0
      ; bytes = 0
      }
    in
    let reading walk stop = Ok { spans = List.rev walk.spans; stop; bytes = walk.bytes } in
    check ();
    (match
       Store.scan_from reader ~from:start ~require_row:(Laws.needs_row cursor.through) ~init
         ~f:(fun walk ({ at; past; row; line } : Store.scanned) ->
           check ();
           let walk = { walk with bytes = walk.bytes + (past - at) } in
           match line with
           | Error reason -> refused walk ~at ~past ~row (Undecodable reason)
           | Ok line ->
             let unit_line =
               match line with
               | Closed _ | Reset { cause = Announced _; _ } -> true
               | Log_started _ | Opened _ | Reset { cause = Unannounced; _ } -> false
             in
             if not unit_line && Option.is_some (resume_at walk ~line:at)
             then lost_position walk
             else on_line ~check ~reader ~until ~start walk ~at ~past ~row line)
     with
     | Ok (Reached_end walk) -> reading walk Log_end
     | Ok (Stopped (Ok (walk, stop))) -> reading walk stop
     | Ok (Stopped (Error (Fault (Position_lost _) as error))) ->
       (* The partition test can run in a later window. Do not report
          an earlier size if the log changed between the two reads. *)
       check ();
       (match Store.read_for_scan reader.path with
        | Ok (Some final)
          when String.equal reader.prefix final.prefix && Int.equal reader.length final.length ->
          Error error
        | Ok _ | Error _ -> read_failed Scan.Moved)
     | Ok (Stopped (Error (Fault (Line_unreadable _ | Content_unreadable _ | Turn_log_replaced _)
                            | Unread _ as error))) -> Error error
     | Error (Not_a_row_start { from; length }) -> Error (Fault (Position_lost { offset = from; length }))
     | Error (Scan_failed error) -> read_failed error)
;;

let read_from ~check first ~until tail = read_cursor ~check first ~until (Cursor.of_tail tail)

let can_resume_with_check ~check reader cursor =
  match read_cursor ~check (Ok (Some reader)) ~until:(First_with_items 1) cursor with
  | Ok { spans = { resume = Some _; _ } :: _; _ } -> true
  | Ok _ | Error _ -> false
;;

let can_resume = can_resume_with_check ~check:Fun.id

let read_with_check ~check ~turns_path ~until tail =
  check ();
  read_from ~check (Store.read_for_scan turns_path) ~until tail
;;

let read = read_with_check ~check:Fun.id

module Delivery = Librarian_delivery_laws

type interruption =
  { path : string
  ; tail : Librarian_log.line
  ; reason : Log.Log_id.t Delivery.diagnosis
  }

type refusal =
  | No_restart
  | Unavailable

let diagnose path first tail =
  let found reason = Ok { path; tail; reason } in
  match read_from ~check:Fun.id first ~until:(First_with_items 1) tail with
  | Error (Unread _) -> Error Unavailable
  | Error (Fault (Turn_log_replaced { observed = Some id; _ })) -> found (Different id)
  | Error (Fault (Position_lost { offset; length })) -> found (Lost_position (offset, length))
  | Error (Fault (Turn_log_replaced { observed = None; _ } | Line_unreadable _ | Content_unreadable _))
  | Ok _ -> Error No_restart
;;

let interruption ~turns_path tail =
  diagnose turns_path (Store.read_for_scan turns_path) tail
;;

let seal (reader : Store.reader) offset length again =
  match Store.read_for_scan reader.path with
  | Error _ | Ok None -> Error Unavailable
  | Ok (Some last) ->
    let same_prefix = String.equal reader.prefix last.prefix in
    if Delivery.seal_position offset length again.reason same_prefix last.length
    then Ok (Librarian_log.Position_lost { offset; length }, last.start)
    else Error Unavailable
;;

let restart { path; tail; reason } ~observed =
  let cursor = Cursor.of_tail tail in
  match Store.read_for_scan path with
  | Error (Read_failed _ | Moved_while_reading) -> Error Unavailable
  | Error (Row_undecodable _ | Log_start_missing) | Ok None -> Error No_restart
  | Ok (Some reader) ->
    let start = reader.start in
    (match Delivery.recover Log.Log_id.equal cursor.file cursor.offset observed start.id
             reader.length reason with
     | Begin_file (from, to_) -> Ok (Librarian_log.Turn_log_replaced { from; to_ }, start)
     | Begin_again (offset, length) ->
       (* A restore can put the original row or partition back without
          changing the length. Check the position again before recording it. *)
       (match diagnose path (Ok (Some reader)) tail with
        | Ok again -> seal reader offset length again
        | Error refusal -> Error refusal)
     | Check_again -> Error Unavailable
     | Refuse -> Error No_restart)
;;

(* Only a partial commit depends on a unit's original partition.
   Re-use the same opening replay as an ordinary read, without
   fetching the contents of any slice. *)
let sweep_start (reader : Store.reader) tail =
  let start = Laws.Collector.start Log.Log_id.equal reader.start.id in
  match tail with
  | None -> start None false
  | Some last ->
    let cursor = Cursor.of_tail last in
    let intact =
      not (Laws.needs_row cursor.through)
      || can_resume reader cursor
    in
    start (Some ((cursor.file, cursor.offset), cursor.through)) intact
;;
