module Laws = Librarian_delivery_laws
module Log = Keeper_turn_log_store
module Digest = Agent_core.Checkpoint_objects

let ( let* ) = Result.bind

type range =
  { before : Librarian_unread.span list
  ; head : Librarian_unread.span
  ; after : Librarian_unread.span list
  }

type no_head = (Keeper_turn_log.mark, Digest.digest) Laws.stop

let barrier : Librarian_unread.stop -> no_head = function
  | Log_end | Limit_reached -> Exhausted
  | Unannounced_reset { line; past_line; before; after } -> Unknown (line, past_line, before, after)
  | Unreadable_line { offset; past_line; from; sha; reason = (_ : Librarian_unread.unreadable) } ->
    Bad (offset, past_line, from, sha)
;;

type units_error =
  | No_head of
      { stop : no_head
      ; conversation : Laws.conversation
      }
  | Turn_log_fault of Librarian_unit.input_fault
  | Turn_log_unread of { detail : string }

let units ~turns_path ~(width : Librarian_width.width) tail =
  let until : Librarian_unread.until =
    match width with
    | All -> To_end
    | Units count -> First_with_items (count :> int)
    | Items (_ : Librarian_width.count) -> First_with_items 1
  in
  match Librarian_unread.read ~turns_path ~until tail with
  | Error (Fault fault) -> Error (Turn_log_fault fault)
  | Error (Unread { detail }) -> Error (Turn_log_unread { detail })
  | Ok { spans; stop; bytes = (_ : int) } ->
    let no_head stop =
      Error (No_head { stop; conversation = Librarian_unread.conversation_of spans })
    in
    (match Laws.dispatch Librarian_unread.has_items spans (barrier stop) with
     | Question (before, head, after) -> Ok { before; head; after }
     | Finished -> no_head Exhausted
     | Record_gap (line, past, before, after) -> no_head (Unknown (line, past, before, after))
     | Require_operator (line, past, from, sha) -> no_head (Bad (line, past, from, sha)))
;;

type line =
  { path : string
  ; id : Keeper_turn_log.Log_id.t
  ; at : int
  ; past : int
  ; from : Keeper_turn_log.mark
  ; sha : Digest.digest
  ; tail : Laws.tail_read
  }

type refusal =
  | Wrong_line
  | Writer_blocked
  | Read_failed

(* Only the append path knows whether this fault prevents all future
   writes. A later Closed may already have put the row behind its scan. *)
let writer_tail path : Laws.tail_read =
  match Log.read_tail path with
  | Ok (Written { rows_end; _ }) -> Ends_at rows_end
  | Error (Row_undecodable { offset; reason = (_ : Log.undecodable) }) -> Rejected_at offset
  | Error (Read_failed _ | Moved_while_reading) -> Cannot_read
  | Ok Nothing_written | Error Log_start_missing -> No_log
;;

let probe_line ~turns_path ~offset cursor =
  match units ~turns_path ~width:Librarian_width.head_item cursor with
  | Error (Turn_log_unread _) -> Error Read_failed
  | Error (No_head { stop = Bad (at, past, from, sha); _ }) when Laws.same_line offset at past ->
    let id =
      match cursor with
      | Started { turn_log; _ } | Committed { turn_log; _ } -> turn_log
    in
    let tail = writer_tail turns_path in
    (match Laws.tail_check at past tail with
     | Revalidate -> Ok { path = turns_path; id; at; past; from; sha; tail }
     | Repair -> Error Writer_blocked
     | Wrong_line -> Error Wrong_line
     | Retry -> Error Read_failed)
  | Error (No_head { stop = Exhausted | Unknown _ | Bad _; _ } | Turn_log_fault _) | Ok _ ->
    Error Wrong_line
;;

let confirm_line { path; id; at; past; from; sha; tail } =
  match Log.read_for_scan path with
  | Error (Read_failed _ | Moved_while_reading) -> Error Read_failed
  | Error (Row_undecodable _ | Log_start_missing) | Ok None -> Error Wrong_line
  | Ok (Some reader) ->
    let same_id = Keeper_turn_log.Log_id.equal reader.start.id id in
    let matches row = String.equal (Digest.digest_of_bytes row :> string) (sha :> string) in
    let* rows_end =
      match Private_jsonl_scan.confirm_row_end path ~prefix:reader.prefix ~at ~past ~matches with
      | Ok rows_end -> Ok (Some rows_end)
      | Error Moved -> Ok None
      | Error (Read_failed _) -> Error Read_failed
    in
    if Laws.confirm_window tail same_id rows_end
    then
      let reach : Librarian_read_result.reach =
        (* Nobody can read whether the line was a history clear's. *)
        { line = at; within = Whole; covered = from; turn_log_offset = past; conversation = Ended }
      in
      Ok (Librarian_log.Line_unreadable { offset = at; sha }, reach)
    else Error Wrong_line
;;

type contents =
  { units : Librarian_read_unit.t list
  ; reach : Librarian_read_result.reach
  ; trace : string
  ; offered : Librarian_width.offered
  }

type contents_error =
  | Content_unreadable of { span : Librarian_unread.span }
  | Content_unread of { detail : string }

(* The content reader reads one span, so the line it names is [span]'s. *)
let read_content stores (span : Librarian_unread.span) ~take =
  match Librarian_unit_content.read stores span ~take with
  | Ok content -> Ok (span, content)
  | Error (Unreadable { line = (_ : int) }) -> Error (Content_unreadable { span })
  | Error (Unread { detail }) -> Error (Content_unread { detail })
;;

let rec read_whole stores reads = function
  | [] -> Ok (List.rev reads)
  | span :: rest ->
    let* read = read_content stores span ~take:Rest_of_unit in
    read_whole stores (read :: reads) rest
;;

let item_count ({ kind; _ } : Librarian_read_unit.t) =
  match kind with
  | Turn { unattributed; own; _ } -> List.length unattributed + List.length own
  | Reset { items; _ } -> List.length items
;;

let contents stores ~(width : Librarian_width.width) { before; head; after } =
  let head_take : Librarian_unit_content.take =
    match width with
    | Items count -> First_items count
    | All | Units (_ : Librarian_width.count) -> Rest_of_unit
  in
  let* before = read_whole stores [] before in
  let* head_read = read_content stores head ~take:head_take in
  (* A bad unit cannot become the head for retry or operator action if
     every question about an earlier unit also fails on it. No bytes of
     a failed unit contribute to the offered range or move its cursor. *)
  let after =
    Librarian_delivery_laws.successful_after
      (fun span ->
         match Librarian_unit_content.read stores span ~take:Rest_of_unit with
         | Ok content -> Some content
         | Error (Unreadable _ | Unread _) -> None)
      after
  in
  let ((last : Librarian_unread.span), (ended : Librarian_unit_content.read)), passed =
    match List.rev after with
    | last :: earlier -> last, before @ (head_read :: List.rev earlier)
    | [] -> head_read, before
  in
  let with_items =
    List.filter
      (fun ((span : Librarian_unread.span), (_ : Librarian_unit_content.read)) ->
         Librarian_unread.has_items span)
      after
  in
  let offered : Librarian_width.offered =
    { units = 1 + List.length with_items; head_items = item_count (snd head_read).unit }
  in
  let reads = before @ (head_read :: after) in
  Ok
    { units =
        List.map
          (fun ((_ : Librarian_unread.span), (read : Librarian_unit_content.read)) -> read.unit)
          reads
    ; reach = Librarian_unread.reach ~passed:(List.map fst passed) last ended.ends
    ; trace = last.through.trace
    ; offered
    }
;;
