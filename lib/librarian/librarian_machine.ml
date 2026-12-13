module Store = Librarian_store
module Direct = Librarian_direct
module Lane = Librarian_memory_lane
module Read_result = Librarian_read_result
module Room_result = Librarian_room_result
module Last = Librarian_last
module Bottom = Librarian_bottom
module Bottom_laws = Librarian_bottom_laws
module Advance = Librarian_progress_laws.Advance

type place =
  { memory_dir : string
  ; turns_dir : string
  ; keeper_id : string
  }

type declared =
  { value : Lane.t
  ; resolved : Runtime_exact_output_registry.resolved_lane
  }

type asked =
  | Read of Read_result.asked
  | Room of Room_result.asked

module Questions = Librarian_question_laws
module Withdrawal = Questions.Withdrawal

module Ticket = struct
  (* No mutable content is exposed or updated. The mailbox and its
     fiber retain a unique allocation for as long as either needs it. *)
  type t = (int * Pending_molt_lattice.t) ref

  let issue_molt ~after batch =
    ref (Questions.number Int.max_int (Int.max 0 after), batch)
  ;;

  let issue ~after = issue_molt ~after Pending_molt_lattice.bottom
  let number (t : t) = fst !t
  let batch (t : t) = snd !t
  let same (a : t) (b : t) = a == b
end

type turn_version =
  { file : File_version_cache.version
  ; changed_at : float
  }

type asking =
  { ask : Ticket.t
  ; since : float
  ; lane : declared
  ; removed_rev : (string * int) list
  ; asked : asked
  ; checking_empty : turn_version Librarian_progress_laws.Advance.attempt
  ; bottom : Librarian_bottom.t
  }

type state =
  | Idle of
      { store : Store.t
      ; seen_turns : turn_version option
      }
  | Asking of
      { store : Store.t
      ; asking : asking
      }
  | Resting of Store.t
  | Refused_at_bottom of Store.t
  | Stopped of Store.stop

type t =
  { state : state
  ; lane : declared option
  ; last_ask : int
  ; narrowing : Librarian_width.t
  ; bottom : Librarian_bottom.t
  ; stopped_at : Store.tip option
  ; last_read : Last.read option
  ; last_room : Last.room option
  ; read_alone : bool
  ; pending_molt : Pending_molt_lattice.t
  ; pending_molt_categories :
      (Librarian_lifecycle.molt_trigger option * Keeper_memory_os_types.category list) option
  }

let is_public_board_post (post_id : Board_types.Post_id.t) =
  if String.equal (Board_dispatch.backend_name ()) "uninitialized"
  then false
  else (
    match
      Board_dispatch.read_post
        ~reader:Masc_board_handlers.Board_access.Anonymous
        ~post_id:(Board_types.Post_id.to_string post_id)
    with
    | Ok post ->
      (match post.visibility with
       | Board_types.Public -> true
       | Board_types.Unlisted | Board_types.Internal | Board_types.Direct -> false)
    | Error _ -> false)
;;

let strip_trailing_slashes path =
  let rec loop len =
    if len > 1 && path.[len - 1] = '/' then loop (len - 1) else len
  in
  let len = loop (String.length path) in
  if len = String.length path then path else String.sub path 0 len
;;

let base_path_of_masc_subdir dir =
  let rec walk current =
    let cleaned = strip_trailing_slashes current in
    if String.equal (Filename.basename cleaned) ".masc"
    then Some (Filename.dirname cleaned)
    else (
      let parent = Filename.dirname cleaned in
      if String.equal parent cleaned then None else walk parent)
  in
  walk dir
;;

let secret_redaction_of_place (place : place) =
  (* The workspace owns the Keeper even if its configured memory directory
     resolves outside the workspace. The turn log lives under its runtime root. *)
  let workspace =
    match base_path_of_masc_subdir place.turns_dir with
    | Some _ as found -> found
    | None -> base_path_of_masc_subdir place.memory_dir
  in
  match workspace with
  | Some base_path ->
    Keeper_secret_redaction.snapshot ~base_path ~keeper_name:place.keeper_id
  | None -> Keeper_secret_redaction.empty
;;

let stop_machine t stop =
  let stopped_at =
    match t.state with
    | Idle { store; _ } | Asking { store; _ } | Resting store | Refused_at_bottom store ->
      Some (Store.tip store)
    | Stopped _ -> t.stopped_at
  in
  { t with state = Stopped stop; stopped_at; pending_molt_categories = None }
;;

let distinct_categories_of_facts (facts : Keeper_memory_os_types.fact list) =
  let seen = Hashtbl.create 8 in
  List.fold_left
    (fun acc (fact : Keeper_memory_os_types.fact) ->
       let key = Keeper_memory_os_types.category_to_string fact.category in
       if not (Keeper_memory_os_types.is_ordinary fact) || Hashtbl.mem seen key
       then acc
       else (
         Hashtbl.add seen key ();
         fact.category :: acc))
    []
    facts
  |> List.rev
;;

let category_has_facts store cat =
  let target = Keeper_memory_os_types.category_to_string cat in
  List.exists
    (fun (fact : Keeper_memory_os_types.fact) ->
       Keeper_memory_os_types.is_ordinary fact
       && String.equal (Keeper_memory_os_types.category_to_string fact.category) target)
    (Store.memory store).facts
;;

let boot { memory_dir; turns_dir; keeper_id } ~at =
  Store.boot ~memory_dir ~turns_dir ~keeper_id ~at
;;

let turns_path { turns_dir; keeper_id; memory_dir = (_ : string) } =
  Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir:turns_dir ~keeper_id
;;

(* One metadata observation, including replacement at equal length.
   Only the locked turn-log scan may authorize a read or a cursor move. *)
let turn_version place =
  let path = turns_path place in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Unix.lstat path with
    | stats ->
      if stats.st_kind = S_REG && stats.st_nlink = 1
      then Some { file = File_version_cache.version_of_stats stats; changed_at = stats.st_ctime }
      else None
    | exception Unix.Unix_error _ -> None)
;;

let same_turn_version a b =
  File_version_cache.same_version a.file b.file && Float.equal a.changed_at b.changed_at
;;

let molt_trace = function
  | Librarian_lifecycle.Compaction_epoch_advanced { epoch_id } ->
    Printf.sprintf "compaction-epoch-%d" epoch_id
  | Librarian_lifecycle.Memory_growth_molt_requested { current_bytes; threshold_bytes } ->
    Printf.sprintf "memory-growth-molt-%d-of-%d" current_bytes threshold_bytes
;;

let start_molt t ~at store ~(declared : declared) trigger =
  (* The label may name only the epoch. Carry the whole batch until
     dispatch, including growth created by the commit that issued it. *)
  let ask = Ticket.issue_molt ~after:t.last_ask t.pending_molt in
  let asking : asking =
    { ask
    ; since = at
    ; lane = declared
    ; removed_rev = []
    ; asked =
        Room
          { trace = molt_trace trigger
          ; molt_trigger = Some trigger
          ; category_filter = None
          }
    ; checking_empty = Initial
    ; bottom = t.bottom
    }
  in
  { t with
    state = Asking { store; asking }
  ; last_ask = Ticket.number ask
  ; pending_molt = Pending_molt_lattice.bottom
  ; pending_molt_categories = None
  }
;;

let start_chunked_room t ~at store ~(declared : declared) ~molt_trigger ~trace ~category ~rest =
  let ask = Ticket.issue ~after:t.last_ask in
  let cat_token = Keeper_memory_os_types.category_to_string category in
  let chunk_trace =
    match molt_trigger with
    | Some trigger -> Printf.sprintf "%s-cat-%s" (molt_trace trigger) cat_token
    | None -> Printf.sprintf "%s-cat-%s" trace cat_token
  in
  let asking : asking =
    { ask
    ; since = at
    ; lane = declared
    ; removed_rev = []
    ; asked = Room { trace = chunk_trace; molt_trigger; category_filter = Some category }
    ; checking_empty = Initial
    ; bottom = t.bottom
    }
  in
  let pending_molt_categories =
    match rest with
    | [] -> None
    | _ :: _ -> Some (molt_trigger, rest)
  in
  { t with state = Asking { store; asking }; last_ask = Ticket.number ask; pending_molt_categories }
;;

let source_payload (place : place) =
  Keeper_memory_source_current.read_budget_lines
    ~keepers_dir:place.memory_dir ~keeper_id:place.keeper_id
;;

let growth_molt_trigger place ~before_facts ~after_facts =
  (* Charge the same source observation to both sides of this commit.
     A concurrent change to just the source cannot turn a shrink into
     ordinary growth. If that file cannot be measured the ordinary bytes
     still establish a lower bound, and a held request stays outstanding. *)
  let source_lines =
    match source_payload place with
    | Ok lines -> lines
    | Error detail ->
      Log.Keeper.warn ~keeper_name:place.keeper_id
        "source memory unavailable for growth check, measuring ordinary bytes: %s" detail;
      []
  in
  let previous_bytes =
    Keeper_memory_os_render.facts_payload_bytes ~ordinary_facts:before_facts ~source_lines
  in
  match
    Keeper_memory_os_render.evaluate_facts_budget
      ~origin:Writer_commit ~keeper_id:place.keeper_id
      ~previous_bytes ~ordinary_facts:after_facts ~source_lines
  with
  | Keeper_memory_os_render.Within_threshold _ -> None
  | Keeper_memory_os_render.Molt_recommended budget
  | Keeper_memory_os_render.Backstop_exceeded { budget; _ } ->
    Some
      (Librarian_lifecycle.Memory_growth_molt_requested
         { current_bytes = budget.total_bytes
         ; threshold_bytes = budget.maximum_bytes
         })
;;

(* Held molt requests join in a semilattice (#54391 review): a growth request
   never displaces a held compaction, and a later epoch keeps the larger id.
   The writer's coalescing mailbox merges with the same join. *)
let latch_pending_molt = Pending_molt_lattice.latch

let growth_still_needed place store ({ threshold_bytes; _ } : Pending_molt_lattice.growth) =
  let measured =
    Result.map
      (fun source_lines ->
        Keeper_memory_os_render.facts_payload_bytes
          ~ordinary_facts:(Store.memory store).facts ~source_lines)
      (source_payload place)
  in
  Keeper_memory_budget_laws.Payload.retained threshold_bytes (Result.to_option measured)
;;

(* §9.2 "the next ask". Sample the file version before reading the turn log: read after,
   a turn appended in between would count as seen, and with its hint missed
   no pulse would find it. *)
let ask ?after_empty place t ~at store ~asked =
  let seen_turns = turn_version place in
  let idle = { t with state = Idle { store; seen_turns } } in
  match t.lane with
  | None -> idle
  | Some declared ->
    let reading =
      Librarian_unread.read ~turns_path:(turns_path place) ~until:(First_with_items 1)
        (Store.tail store)
    in
    match
      Advance.confirm same_turn_version after_empty seen_turns
        (Librarian_unread.has_unread reading) (fun () -> turn_version place)
    with
    | Caught_up -> idle
    | Rest -> { t with state = Resting store; last_read = Some (Last.Ask_failed Read_failed) }
    | Ask checking_empty ->
      let ask = Ticket.issue ~after:t.last_ask in
      { t with
        state =
          Asking
            { store
            ; asking =
                { ask
                ; since = at
                ; lane = declared
                ; removed_rev = []
                ; asked = Read asked
                ; checking_empty
                ; bottom = t.bottom
                }
            }
      ; last_ask = Ticket.number ask
      }
;;

(* §7.4 「자리 내기」: asked once, right after an item read alone was
   committed, under the lane value that item was asked with. It reads no
   turn log, so it is asked whatever is unread. *)
let ask_room t ~at store ~(declared : declared) ~trace =
  let ask = Ticket.issue ~after:t.last_ask in
  { t with
    state =
      Asking
        { store
        ; asking =
            { ask
            ; since = at
            ; lane = declared
            ; removed_rev = []
            ; asked = Room { trace; molt_trigger = None; category_filter = None }
            ; checking_empty = Initial
            ; bottom = t.bottom
            }
        }
  ; last_ask = Ticket.number ask
  }
;;

(* The width memory says how wide; the head item alone is asked only from
   the bottom's verdict. If a chunked per-category molt pass is in progress,
   drain its remaining non-empty categories first; otherwise dispatch any
   latched structural molt request before resuming normal turn reading. *)
let schedule_full place t ~at store ~fallback =
  match
    Pending_molt_lattice.schedule ~needed:(growth_still_needed place store) t.lane t.pending_molt
  with
  | Launch (declared, trigger) -> start_molt t ~at store ~declared trigger
  | Hold pending_molt -> fallback { t with pending_molt }
;;

let schedule place t ~at store ~fallback =
  let after_chunks t = schedule_full place t ~at store ~fallback in
  match t.pending_molt_categories, t.lane with
  | Some (molt_trigger, cats), Some declared ->
    (match Advance.take (category_has_facts store) cats with
     | Some (category, rest) ->
       start_chunked_room t ~at store ~declared ~molt_trigger ~trace:"chunked-room" ~category ~rest
     | None -> after_chunks { t with pending_molt_categories = None })
  | (Some _ | None), None | None, Some _ -> after_chunks t
;;

let next_ask ?after_empty place t ~at store =
  schedule place t ~at store ~fallback:(fun held ->
    ask ?after_empty place held ~at store ~asked:(Read_range (Librarian_width.next held.narrowing)))
;;

(* A pending structural request that arrived during the read has the
   same right to run as one arriving just after the reader parked.
   Lapsed growth alone must leave the writer parked. *)
let after_reply place ~at t =
  match t.state with
  | Idle { store; seen_turns = _ } | Resting store | Refused_at_bottom store ->
    (* A cut can remove the head between an input refusal and the
       immediate probe for that item alone, leaving an idle reader. *)
    if Option.is_none t.lane || Pending_molt_lattice.is_bottom t.pending_molt
    then t
    else schedule place t ~at store ~fallback:Fun.id
  | Asking _ | Stopped _ -> t
;;

let stopped_with_pending ~lane ~last_ask ~pending_molt stop =
  { state = Stopped stop
  ; lane
  ; last_ask
  ; narrowing = Librarian_width.empty
  ; bottom = Librarian_bottom.empty
  ; stopped_at = None
  ; last_read = None
  ; last_room = None
  ; read_alone = false
  ; pending_molt
  ; pending_molt_categories = None
  }
;;

let stopped ~lane ~last_ask stop =
  stopped_with_pending ~lane ~last_ask ~pending_molt:Pending_molt_lattice.bottom stop
;;

let booted_with_pending place ~at ~lane ~last_ask ~pending_molt (opened : (Store.t, Store.stop) result) =
  match opened with
  | Error stop -> stopped_with_pending ~lane ~last_ask ~pending_molt stop
  | Ok store ->
    next_ask place
      { state = Idle { store; seen_turns = None }
      ; lane
      ; last_ask
      ; narrowing = Librarian_width.empty
      ; bottom = Librarian_bottom.empty
      ; stopped_at = None
      ; last_read = None
      ; last_room = None
      ; read_alone = false
      ; pending_molt
      ; pending_molt_categories = None
      }
      ~at store
;;

let booted place ~at ~lane ~last_ask opened =
  booted_with_pending place ~at ~lane ~last_ask ~pending_molt:Pending_molt_lattice.bottom opened
;;

type ended =
  | Read_ended of
      { asked : Read_result.asked
      ; result : Read_result.t
      }
  | Room_ended of Room_result.t

type event =
  | Turn_closed
  | Pulse
  | Ask_ended of
      { ask : Ticket.t
      ; result : ended
      }
  | Declaration_changed of declared option
  | Molts_requested of Pending_molt_lattice.t

(* The answer of an ask that is not the current one is dropped; only one
   that carried an answer is counted. *)
let late place t (result : ended) =
  let answered =
    match result with
    | Read_ended { result = Answered _; asked = (_ : Read_result.asked) }
    | Room_ended (Room_answered _) -> true
    | Read_ended
        { result =
            ( Nothing_to_ask | No_answer _ | Nothing_readable _ | Span_unknown _
            | Memory_diverged _ | Snapshot_fault _ | Input_fault _ | Ask_failed _ )
        ; asked = (_ : Read_result.asked)
        }
    | Room_ended
        ( Room_not_answered _ | Room_memory_diverged _ | Room_snapshot_fault _
        | Room_failed _ ) -> false
  in
  if answered
  then
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string LibrarianLateAnswers)
      ~labels:[ "keeper", place.keeper_id ]
      ();
  t
;;

(* §9.2 "a failed commit". Effects that make no snapshot mean the plan and
   the snapshot codec disagree. The store is as it was, and asking again at
   once would ask the same question, so the writer rests until a pulse.
   [after] goes on from the store a commit left. *)
let settled t store ~after (committed : Store.committed) =
  match committed with
  | Committed { store; line = (_ : Librarian_log.commit) } -> after store
  | Recovery_required evidence ->
    stop_machine t (Librarian_registry_laws.recovery_stop Store.Store_unwritable evidence)
  | Stopped stop -> stop_machine t stop
  | Not_a_snapshot (_ : Librarian_envelope.refusal) -> { t with state = Resting store }
;;

(* A commit that moved reading: [narrowing] is what the writer remembers
   once the commit is on disk, and the head item's size facts are about an
   item already passed (§7.4 「읽은 자리가 움직였다」). *)
let moved t ~narrowing how =
  let last_read =
    Librarian_progress_laws.Head.last Last.Committed
      (fun (silent, basis, slots) -> Last.Lane { one_item = true; silent; basis; slots })
      how
  in
  { t with narrowing; bottom = Librarian_bottom.empty; last_read }
;;

(* A skip changes no snapshot, so it ends with its line on disk or with no
   line, and no line stops the store (§9.2 「건너뛰기 규칙」). [how] determines what
   the line sets once it is on disk, as for a commit. *)
let after_skip place t ~at ~narrowing ~how : (Store.skipped, Store.stop) result -> t = function
  | Ok { store; line = (_ : Librarian_log.commit) } ->
    next_ask place (moved t ~narrowing how) ~at store
  | Error stop -> stop_machine t stop
;;

let issued_slots (asking : asking) =
  let lane = asking.lane.value in
  lane.http @ lane.cli
;;

let issued_outcomes asking slots =
  Bottom_laws.select Lane.equal_slot_key (issued_slots asking) slots
;;

(* §7.3 「Refused_by_lane, Silent_lane」 and §7.4: only the slots the lane
   declares now are read. Above the bottom, a refusal from one of them
   narrows by what the question carried and asks again at once (§7.6). At
   the bottom the refusals for size are learnt first, whatever the result
   saw, and then folded over the slots declared now, only while the
   snapshot the question was made against is the one now. Every slot sized
   for the input: the item with Memory gives way to the item alone, and the
   item alone is skipped. Every slot sized and not all for the input:
   [Refused_at_bottom]. Otherwise, and with no refusal above the bottom, the
   writer rests, unless none of them is in the result and the lane value
   moved while the ask was out: asking again uses the new value and does not
   repeat. A refusal narrows what the writer holds now: after a declaration
   that changed only slots, the ask is still out and what it holds is
   empty. *)
let no_answer place t ~at store (asking : asking) ~asked (question : Read_result.question) slots =
  let slots = issued_outcomes asking slots in
  let declared_now =
    match t.lane with
    | None -> []
    | Some declared -> declared.value.http @ declared.value.cli
  in
  let still_declared = Bottom_laws.select Lane.equal_slot_key declared_now slots in
  let module Change = Librarian_progress_laws.LaneChange in
  let replaced =
    Change.replaced Lane.equal asking.lane.value
      (Option.map (fun (declared : declared) -> declared.value) t.lane)
      (List.is_empty still_declared)
  in
  (* What the result was, for the row (§12.2): whether a slot declared now
     said nothing is read against the lane value declared now, as the
     verdict is. A declared slot the registry did not admit said nothing. *)
  let silent =
    match t.lane with
    | None -> false
    | Some declared -> Last.silent declared.value slots
  in
  let lane_result ~one_item = Last.Lane { one_item; silent; basis = question.basis; slots } in
  let ended ~one_item t = { t with last_read = Some (lane_result ~one_item) } in
  let rest t last = { t with state = Resting store; last_read = Some last } in
  let bottom which =
    let t = { t with bottom = Bottom.learn t.bottom which question.id slots } in
    (* An immediate retry also completes this ask (§12.2). It cannot
       keep an earlier refusal alive on a lane that has returned. *)
    match t.lane with
    | None -> next_ask place (ended ~one_item:true t) ~at store
    | Some { value = lane; _ } ->
      let current =
        String.equal
          (question.basis :> string)
          (Librarian_log.snapshot_after (Store.tail store) :> string)
      in
      (match Bottom.decide which ~current ~replaced lane slots with
       | Ask_again -> next_ask place (ended ~one_item:true t) ~at store
       | Start_alone -> ask place (ended ~one_item:true t) ~at store ~asked:Read_item_alone
       | Stop_sized -> { (ended ~one_item:true t) with state = Refused_at_bottom store }
       | Rest_silent -> rest t (lane_result ~one_item:true)
       | Rest_unsized ->
         (* E4 follows the declaration that supplied the verdict. *)
         rest t (Last.Refused_not_all_sized { basis = question.basis; lane; slots })
       | Skip_size ->
         let narrowing =
           Librarian_width.committed t.narrowing
             (Librarian_width.passed question.offered question.reach.within)
         in
         after_skip place t ~at ~narrowing ~how:(Skipped_large (silent, question.basis, slots))
           (Store.commit_skip store ~at ~hole:(Item_exceeds_window question.missing) question.reach))
  in
  match (asked : Read_result.asked), Librarian_width.breadth question.offered with
  | Read_range asked, Wider wider ->
    let refused =
      List.exists
        (fun ((_ : Lane.slot_key), (outcome : Librarian_slot_outcome.unanswered)) ->
           match outcome with
           | Refused (_ : Librarian_slot_outcome.refusal) -> true
           | Silent (_ : Librarian_slot_outcome.silence) -> false)
        still_declared
    in
    (match Change.wide replaced refused with
     | Narrow ->
       next_ask place
         { (ended ~one_item:false t) with
           narrowing = Librarian_width.refused t.narrowing ~asked wider
         }
         ~at store
     | Retry -> next_ask place (ended ~one_item:false t) ~at store
     | Pause -> rest t (lane_result ~one_item:false))
  | Read_range (_ : Librarian_width.width), One_item -> bottom With_memory
  | Read_item_alone, (One_item | Wider _) -> bottom Alone
;;

let request : Read_result.asked -> Bottom_laws.request = function
  | Read_range All -> Unbounded
  | Read_range (Units n) -> Unit_limit (n :> int)
  | Read_range (Items n) -> Item_limit (n :> int)
  | Read_item_alone -> Item_alone
;;

let consistent_read (outstanding : Read_result.asked) reported (question : Read_result.question) =
  let shown : Bottom.which =
    match question.shown with
    | Range _ -> With_memory
    | Item_alone _ -> Alone
  in
  let { Librarian_width.units; head_items } = question.offered in
  units >= 0 && head_items >= 0
  && Bottom_laws.fits (request outstanding) (request reported) shown units head_items
;;

module Envelope = Questions.Envelope

(* A callback crosses two boundaries. The walk can only speak for slots
   it was sent to. Later, the writer judges refusals using the declaration
   it holds now. A direct write in between is handled by removed_rev. *)
let verified (asking : asking) ended () =
  let response : (Librarian_question_id.t, string) Envelope.response =
    match asking.asked, ended with
    | Read issued, Read_ended { asked; result } ->
      (match result with
       | Answered { question; answer; slot } ->
         if consistent_read issued asked question
         then Answer (question.id, answer.question, slot)
         else Invalid
       | No_answer { question; _ } ->
         if consistent_read issued asked question then No_answer else Invalid
       | Nothing_readable { offered; reach; _ } ->
         (* A missing item can leave an offer without readable content. *)
         let { Librarian_width.units; head_items } = offered in
         let limit : Bottom_laws.request =
           match issued with Read_item_alone -> Item_limit 1 | Read_range _ -> request issued
         in
         let whole =
           match reach.within with Whole -> true | Item _ | Bound_item _ -> false
         in
         if units >= 0 && head_items >= 0 &&
            Questions.Refusal.missing
              (Bottom_laws.same_request (request issued) (request asked))
              (Bottom_laws.within limit units head_items) units head_items whole
         then No_answer else Invalid
       | Nothing_to_ask | Span_unknown _ | Memory_diverged _ | Snapshot_fault _
       | Input_fault _ | Ask_failed _ ->
         if Bottom_laws.same_request (request issued) (request asked) then No_answer else Invalid)
    | Room issued, Room_ended result ->
      (match result with
       | Room_answered { question; answer; slot } ->
         if String.equal question.trace issued.trace
         then Answer (question.id, answer.question, slot)
         else Invalid
       | Room_not_answered { question; _ } ->
         if String.equal question.trace issued.trace then No_answer else Invalid
       | Room_memory_diverged _ | Room_snapshot_fault _ | Room_failed _ -> No_answer)
    | Read _, Room_ended _ | Room _, Read_ended _ -> Invalid
  in
  let slots = List.map (fun (key : Lane.slot_key) -> key.id) (issued_slots asking) in
  Envelope.verified Librarian_question_id.equal String.equal slots response
;;

(* After an item read alone, making room is asked at once, unless a direct
   write removed a fact or the lane value moved while the item was asked:
   what it showed is already old (§7.4 「자리 내기」). *)
let after_alone place t ~at store (asking : asking) ~trace =
  match t.lane with
  | Some declared
    when Withdrawal.after_alone asking.removed_rev (Lane.equal declared.value asking.lane.value) ->
    ask_room t ~at store ~declared ~trace
  | Some _ | None -> next_ask place t ~at store
;;

(* The current reading ask's result (§9.3, the table under "Asking a"). *)
let ended_read place t ~at store (asking : asking) ~(asked : Read_result.asked)
  : Read_result.t -> t
  = function
  | Answered { question; answer; slot } ->
    let before_facts = (Store.memory store).facts in
    let plan =
      Librarian_plan.of_answer
        ~is_public_board_post
        ~redact:(secret_redaction_of_place place)
        ~shown:(Read question.shown)
        ~personal_sources:question.personal_sources
        ~facts:before_facts
        ~removed_since:(Withdrawal.chronological asking.removed_rev)
        ~at
        ~trace_id:question.trace
        answer
    in
    let narrowing =
      Librarian_width.committed t.narrowing
        (Librarian_width.passed question.offered question.reach.within)
    in
    let committed = Store.commit_read store ~at ~question ~slot plan in
    let with_growth_molt store t =
      match
        growth_molt_trigger place
          ~before_facts
          ~after_facts:(Store.memory store).facts
      with
      | Some trigger -> { t with pending_molt = latch_pending_molt t.pending_molt trigger }
      | None -> t
    in
    (* A range shows Memory, so its read is one with Memory, and what the
       last room ask said is about a Memory before it (§12.2 E5, W3). *)
    (match asked with
     | Read_range (_ : Librarian_width.width) ->
       settled t store committed ~after:(fun store ->
         next_ask place
           (with_growth_molt store
              { (moved t ~narrowing Read_or_skip) with
                read_alone = false
              ; last_room = None
              })
           ~at store)
     | Read_item_alone ->
       settled t store committed ~after:(fun store ->
         after_alone place
           (with_growth_molt store
              { (moved t ~narrowing Read_or_skip) with read_alone = true })
           ~at store asking ~trace:question.trace))
  | Nothing_to_ask -> next_ask ~after_empty:asking.checking_empty place t ~at store
  | No_answer { question; slots } -> no_answer place t ~at store asking ~asked question slots
  | Nothing_readable { reach; missing; offered } ->
    (* A skip counts as a commit of what it passed (§7.6). *)
    let narrowing =
      Librarian_width.committed t.narrowing (Librarian_width.passed offered reach.within)
    in
    after_skip place t ~at ~narrowing ~how:Read_or_skip
      (Store.commit_skip store ~at ~hole:(Content_missing missing) reach)
  | Span_unknown { before; reach } ->
    (* It passes no unit with items. *)
    after_skip place t ~at ~narrowing:t.narrowing ~how:Read_or_skip
      (Store.commit_skip store ~at ~hole:(Unknown_span { before; after = reach.covered }) reach)
  | Memory_diverged { expected; observed } ->
    stop_machine t (Log_diverged { expected; observed })
  (* A file the store does not open does not mend itself: the store stops
     as boot and a commit stop it for the same file. *)
  | Snapshot_fault fault -> stop_machine t (Store.stop_of_snapshot_fault fault)
  | Input_fault fault -> { t with state = Resting store; last_read = Some (Last.Input_fault fault) }
  | Ask_failed failed -> { t with state = Resting store; last_read = Some (Last.Ask_failed failed) }
;;

(* A token for a log field, one for each outcome. *)
let unanswered_token : Librarian_slot_outcome.unanswered -> string = function
  | Refused (Sized Input_too_large) -> "input_too_large"
  | Refused (Sized Output_over_reserve) -> "output_over_reserve"
  | Refused (Sized Window_reached) -> "window_reached"
  | Refused Unsized -> "refused"
  | Silent Not_called -> "not_called"
  | Silent Unavailable -> "unavailable"
  | Silent Busy -> "busy"
  | Silent Overdue -> "overdue"
  | Silent Lost -> "lost"
  | Silent (Unusable (_ : Librarian_answer.rejection)) -> "unusable"
;;

(* How a current room ask ended, as [LibrarianRoomOutcomes] names it. Only
   [Made] writes a line, so the counter is where the others are seen. *)
type room_end =
  | Made
  (** Its line is on disk (§8.2 step 4), whether or not the snapshot was
      written after it. *)
  | Proposed_nothing (** Its answer had no op, and kept the working state. *)
  | Left_out (** Every op it proposed was left out (§8.2). *)
  | Stale (** A direct write removed a fact while it was asked (§8.3). *)
  | Unanswered (** No slot answered. *)
  | Failed (** The ask failed before or during its walk. *)
  | Snapshot_refused
  (** Its plan changes Memory, and the snapshot codec does not write the
      result: no line, and reading rests as for any such commit. *)
  | Store_stopped
  (** The store stopped: the snapshot was not the one the log names when it
      was asked or when its line was to be written, or the line could not be
      written. *)

let room_end_token = function
  | Made -> "made"
  | Proposed_nothing -> "proposed_nothing"
  | Left_out -> "left_out"
  | Stale -> "stale"
  | Unanswered -> "unanswered"
  | Failed -> "failed"
  | Snapshot_refused -> "snapshot_refused"
  | Store_stopped -> "store_stopped"
;;

let envelope_refusal_text : Librarian_envelope.refusal -> string = function
  | Revision_exhausted -> "revision_exhausted"
  | Revision_not_next { snapshot; line } ->
    Printf.sprintf "revision_not_next (snapshot %d, line %d)" snapshot line
  | Facts_inconsistent detail -> "facts_inconsistent: " ^ detail
  | Not_encodable detail -> "not_encodable: " ^ detail
;;

let count_room place room_end =
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string LibrarianRoomOutcomes)
    ~labels:[ "keeper", place.keeper_id; "outcome", room_end_token room_end ]
    ()
;;

(* A room ask that writes no line leaves its outcome in the Keeper's log
   too: the commit log holds what changed Memory or the working state. *)
let room_not_committed place room_end why =
  count_room place room_end;
  Log.Keeper.info ~keeper_name:place.keeper_id "librarian make room (%s): %s"
    (room_end_token room_end) why
;;

(* E5 speaks about the original question. A retry by category uses
   the current declaration and only splits a full, still-current input.
   Check both against outcomes from the walk that was actually issued. *)
let room_refusal place t ~at store (asking : asking) ~molt_trigger
      (question : Room_result.question) slots =
  let slots = issued_outcomes asking slots in
  room_not_committed place Unanswered
    (String.concat ", "
       (List.map
          (fun ((key : Lane.slot_key), outcome) ->
             Printf.sprintf "%s:%s" key.id (unanswered_token outcome))
          slots));
  let full =
    match asking.asked with
    | Room { category_filter = None; _ } -> true
    | Room { category_filter = Some _; _ } | Read _ -> false
  in
  let current =
    String.equal (question.basis :> string)
      (Librarian_log.snapshot_after (Store.tail store) :> string)
  in
  let all_inputs (declared : declared) =
    match Bottom.fold declared.value slots with
    | Input -> true
    | All_not_input | Not_all -> false
  in
  let refused, split = Questions.Refusal.room all_inputs asking.lane t.lane full current in
  let room : Last.room =
    if refused then Fits_none { memory = question.basis; lane = asking.lane.value }
    else Not_judged
  in
  let t = { t with last_room = Some room } in
  match split with
  | None -> next_ask place t ~at store
  | Some declared ->
    match distinct_categories_of_facts (Store.memory store).facts with
    | first :: (_ :: _ as rest) ->
      Log.Keeper.info ~keeper_name:place.keeper_id
        "librarian %s input did not fit current slots, trying %d categories"
        (if Option.is_some molt_trigger then "molt" else "make room")
        (1 + List.length rest);
      start_chunked_room t ~at store ~declared ~molt_trigger
        ~trace:question.trace ~category:first ~rest
    | [] | [ _ ] -> next_ask place t ~at store
;;

(* The current room ask's result (§9.3, the rows of [Make_room]). Making room
   never holds reading up: whatever it ends in, the next ask reads on, and
   the narrowing and the size facts stay as they are. *)
let ended_room place t ~at store (asking : asking) : Room_result.t -> t = function
  | Room_answered { question; answer; slot } ->
    (match Withdrawal.fresh asking.removed_rev with
     | false ->
       (* An answer about facts that are gone is not committed (§8.3). *)
       room_not_committed place Stale
         (Printf.sprintf "a direct write removed %d fact(s) while it was asked"
            (List.length asking.removed_rev));
       next_ask place { t with last_room = Some Last.Stale } ~at store
     | true ->
       let plan =
         Librarian_plan.of_answer
           ~is_public_board_post
           ~redact:(secret_redaction_of_place place)
           ~shown:(Room { memory = question.memory })
           ~facts:(Store.memory store).facts
           ~removed_since:[]
           ~at
           ~trace_id:question.trace
           answer
       in
       if Store.changes store plan
       then (
         let committed = Store.commit_room store ~at ~question ~slot plan in
         (* Counted by what the commit did: an answer is made once its line
            is on disk. *)
         (match committed with
          | Committed { store = (_ : Store.t); line = (_ : Librarian_log.commit) }
          | Recovery_required (Snapshot_pending _) -> count_room place Made
          | Recovery_required (Append_unconfirmed _) | Stopped (_ : Store.stop) ->
            count_room place Store_stopped
          | Not_a_snapshot refusal ->
            room_not_committed place Snapshot_refused
              (Printf.sprintf "the answer of %s: %s" slot (envelope_refusal_text refusal)));
         settled t store committed ~after:(fun store ->
           next_ask place { t with last_room = Some Last.Made } ~at store))
       else (
         (match plan.effects.not_applied with
          | [] -> room_not_committed place Proposed_nothing ("the answer of " ^ slot)
          | _ :: _ as left_out ->
            room_not_committed place Left_out
              (Printf.sprintf "the answer of %s: [%s]" slot
                 (String.concat ", "
                    (List.map
                       (fun (number, why, (_ : Librarian_answer.new_fact option)) ->
                          Printf.sprintf "%d:%s" number (Librarian_effects.why_not_kind why))
                       left_out))));
         next_ask place { t with last_room = Some Last.Unchanged } ~at store))
  | Room_not_answered { question; slots } ->
    room_refusal place t ~at store asking ~molt_trigger:None question slots
  | Room_memory_diverged { expected; observed } ->
    count_room place Store_stopped;
    stop_machine t (Log_diverged { expected; observed })
  | Room_snapshot_fault fault ->
    count_room place Store_stopped;
    stop_machine t (Store.stop_of_snapshot_fault fault)
  | Room_failed (_ : Read_result.failed) ->
    count_room place Failed;
    next_ask place { t with last_room = Some Last.Not_judged } ~at store
;;

let ended_molt place t ~at store (asking : asking) ~trigger : Room_result.t -> t = function
  | Room_answered { question; answer; slot } ->
    (match Withdrawal.fresh asking.removed_rev with
     | false ->
       room_not_committed place Stale
         (Printf.sprintf "a direct write removed %d fact(s) while molt was asked"
            (List.length asking.removed_rev));
       next_ask place { t with last_room = Some Last.Stale } ~at store
     | true ->
       let plan =
         Librarian_plan.of_answer
           ~is_public_board_post
           ~redact:(secret_redaction_of_place place)
           ~shown:(Molt { memory = question.memory; trigger })
           ~facts:(Store.memory store).facts
           ~removed_since:[]
           ~at
           ~trace_id:question.trace
           answer
       in
       if Store.changes store plan
       then (
         let committed = Store.commit_molt store ~at ~question ~slot ~trigger plan in
         (match committed with
          | Committed { store = (_ : Store.t); line = (_ : Librarian_log.commit) }
          | Recovery_required (Snapshot_pending _) -> count_room place Made
          | Recovery_required (Append_unconfirmed _) | Stopped (_ : Store.stop) ->
            count_room place Store_stopped
          | Not_a_snapshot refusal ->
            room_not_committed place Snapshot_refused
              (Printf.sprintf "the molt answer of %s: %s" slot (envelope_refusal_text refusal)));
         settled t store committed ~after:(fun store ->
           let continue current = next_ask place { t with last_room = Some Last.Made } ~at current in
           match Store.compact_log store ~at with
           | Ok (compacted_store, compacted_lines) ->
             Log.Keeper.info ~keeper_name:place.keeper_id
               "librarian log compacted after molt: %d lines -> 1 checkpoint" compacted_lines;
             continue compacted_store
           | Error _ ->
             (* A failure may follow the atomic rename. The old store is
                usable only if its exact snapshot and tail still hold. *)
             (match Store.confirm store with
              | Ok () ->
                Log.Keeper.warn ~keeper_name:place.keeper_id
                  "librarian post-molt compaction skipped, original store confirmed";
                continue store
              | Error stop -> stop_machine t stop)))
       else (
         (match plan.effects.not_applied with
          | [] -> room_not_committed place Proposed_nothing ("the molt answer of " ^ slot)
          | _ :: _ as left_out ->
            room_not_committed place Left_out
              (Printf.sprintf "the molt answer of %s: [%s]" slot
                 (String.concat ", "
                    (List.map
                       (fun (number, why, (_ : Librarian_answer.new_fact option)) ->
                          Printf.sprintf "%d:%s" number (Librarian_effects.why_not_kind why))
                       left_out))));
         next_ask place { t with last_room = Some Last.Unchanged } ~at store))
  | Room_not_answered { question; slots } ->
    room_refusal place t ~at store asking ~molt_trigger:(Some trigger) question slots
  | Room_memory_diverged { expected; observed } ->
    count_room place Store_stopped;
    stop_machine t (Log_diverged { expected; observed })
  | Room_snapshot_fault fault ->
    count_room place Store_stopped;
    stop_machine t (Store.stop_of_snapshot_fault fault)
  | Room_failed (_ : Read_result.failed) ->
    count_room place Failed;
    next_ask place { t with last_room = Some Last.Not_judged } ~at store
;;

let ended place t ~at store (asking : asking) ask result =
  let room trigger result =
    match trigger with
    | Some trigger -> ended_molt place t ~at store asking ~trigger result
    | None -> ended_room place t ~at store asking result
  in
  let reject () =
    match asking.asked with
    | Read asked -> ended_read place t ~at store asking ~asked (Ask_failed Read_failed)
    | Room request -> room request.molt_trigger (Room_failed Read_failed)
  in
  match Envelope.route Ticket.same asking.ask ask (verified asking result) with
  | Late -> late place t result
  | Reject -> reject ()
  | Deliver ->
    match asking.asked, result with
    | Read asked, Read_ended { result; _ } -> ended_read place t ~at store asking ~asked result
    | Room request, Room_ended result -> room request.molt_trigger result
    | Read _, Room_ended _ | Room _, Read_ended _ -> reject ()
;;

let same_lane (held : declared option) (next : declared option) =
  Librarian_progress_laws.LaneChange.same_lane
    (fun (held : declared) (next : declared) -> Lane.equal held.value next.value) held next
;;

(* Every pair of a state and an event, each with the way it runs. *)
(* A molt request while the store is open and no ask is in flight: with a
   lane, one molt ask discharges everything held and the request together,
   labelled by the highest-ranked reason; without one, the request is held. *)
let molts_requested_open place t ~at store incoming =
  let pending_molt = Pending_molt_lattice.join t.pending_molt incoming in
  let held = { t with pending_molt } in
  match t.lane with
  | None -> held
  | Some _ ->
    (* A growth notice may have waited behind a direct withdrawal. *)
    schedule_full place held ~at store ~fallback:Fun.id
;;

let molts_requested_stopped place t stop incoming =
  let stop_kind =
    match stop with
    | Store.Log_diverged _ -> "log_diverged"
    | Store.Memory_unreadable -> "memory_unreadable"
    | Store.Log_unreadable -> "log_unreadable"
    | Store.Store_unwritable -> "store_unwritable"
    | Store.Raised _ -> "raised"
  in
  Log.Keeper.warn
    ~keeper_name:place.keeper_id
    "librarian memory writer is stopped (%s); latching structural molt triggers=%s until resume"
    stop_kind
    (Yojson.Safe.to_string (Pending_molt_lattice.to_json incoming));
  { t with pending_molt = Pending_molt_lattice.join t.pending_molt incoming }
;;

let table place t ~at event =
  match t.state, event with
  (* Idle, Turn_closed: a unit closed, so the next ask reads it. *)
  | Idle { store; seen_turns = (_ : turn_version option) }, Turn_closed -> next_ask place t ~at store
  (* Asking, Resting, Refused_at_bottom, Stopped, Turn_closed: the ask that
     is out reads to the end it saw, a rest waits for the pulse, a head item
     every slot sized waits for an event that changes its question, a
     stopped store reads nothing. *)
  | (Asking _ | Resting _ | Refused_at_bottom _ | Stopped _), Turn_closed -> t
  (* A missing observation, append or replacement calls for the checked reader. *)
  | Idle { store; seen_turns }, Pulse ->
    if Librarian_progress_laws.Pulse.changed same_turn_version seen_turns (turn_version place)
    then next_ask place t ~at store
    else t
  (* Resting, Pulse: a lane whose every slot a provider holds is not asked. *)
  | Resting store, Pulse ->
    (match t.lane with
     | Some declared when Lane.lane_held ~now:at declared.resolved -> t
     | Some _ | None -> next_ask place t ~at store)
  (* Asking, Refused_at_bottom, Stopped, Pulse: an ask is out, the head
     item's question gets the same answer however late it is asked again
     (§7.4), or the store is stopped. *)
  | (Asking _ | Refused_at_bottom _ | Stopped _), Pulse -> t
  (* Asking, Ask_ended of the current ask: its result is committed or ends
     the ask. *)
  | Asking { store; asking }, Ask_ended { ask; result } ->
    ended place t ~at store asking ask result |> after_reply place ~at
  (* Asking, Ask_ended of another ticket; Idle, Resting, Refused_at_bottom,
     Stopped, Ask_ended: a late answer. *)
  | (Idle _ | Resting _ | Refused_at_bottom _ | Stopped _), Ask_ended { ask = (_ : Ticket.t); result }
    -> late place t result
  (* Idle, Resting, Refused_at_bottom, Declaration_changed: the new value is
     held and the next ask reads with it; with no value that is Idle. A size
     fact needs no clearing: a slot of another value has another key. *)
  | ( (Idle { store; seen_turns = (_ : turn_version option) } | Resting store | Refused_at_bottom store)
    , Declaration_changed lane ) -> next_ask place { t with lane } ~at store
  (* Asking, Declaration_changed: with the question side the same only the
     slots changed, and the ask goes on. Another question side, or no lane
     value, gives the next ask a new ticket, so the ask that is out is
     cancelled and its answer is late. *)
  | Asking { store; asking = (_ : asking) }, Declaration_changed lane ->
    (match t.lane, lane with
     | Some held, Some next
       when Lane.equal_question_side held.value.question next.value.question -> { t with lane }
     | (Some _ | None), (Some _ | None) -> next_ask place { t with lane } ~at store)
  (* Stopped, Declaration_changed: held for the boot that opens the store. *)
  | Stopped (_ : Store.stop), Declaration_changed lane -> { t with lane }
  (* Molt triggers (compaction epoch advance / memory growth): proactively
     schedule a declarative consolidation / synthesis /
     molting ask when open and idle/resting; latch [pending_molt] if an ask is
     currently in flight or no lane is declared yet so requests are never
     silently dropped. Never driven by wall-clock TTL or numeric score weights. *)
  | ( (Idle { store; seen_turns = (_ : turn_version option) } | Resting store | Refused_at_bottom store)
    , Molts_requested incoming ) -> molts_requested_open place t ~at store incoming
  | Asking _, Molts_requested incoming ->
    { t with pending_molt = Pending_molt_lattice.join t.pending_molt incoming }
  | Stopped stop, Molts_requested incoming -> molts_requested_stopped place t stop incoming

;;

(* The same value changes no state, but its resolution is the one the
   registry published last: the admitted target with its credential and body
   timeout, and the slots a provider holds. The next ask and a rest's held
   check go through it. Another lane value empties the narrowing in every
   state (§7.6 "비움"): what one lane refused says nothing of another. *)
let decide place t ~at event =
  match event with
  | Declaration_changed lane when same_lane t.lane lane -> { t with lane }
  | Declaration_changed (_ : declared option) ->
    table place { t with narrowing = Librarian_width.empty } ~at event
  | Turn_closed | Pulse | Ask_ended _ | Molts_requested _ ->
    table place t ~at event
;;

type unavailable =
  | Store_stopped of Store.stop
  | Writers_closed
  | Keeper_retired

type write_answer =
  | Written of Librarian_log.commit
  | Recovery_required of Store.recovery
  | Already_held
  | Already_done
  | Already_absent
  | Refused of Direct.refusal
  | Not_a_snapshot of Librarian_envelope.refusal
  | Unavailable of unavailable

(* The facts a commit removed, each with the commit, as the plan reads them. *)
let removed_by (line : Librarian_log.commit) =
  List.map
    (fun (fact, (_ : Librarian_effects.removal)) ->
       Keeper_memory_os_types.memory_id fact, line.seq)
    line.effects.removed
;;

let write place t ~at ~by ~trace write =
  let commit store ~after =
    let before_facts = (Store.memory store).facts in
    match Direct.plan ~by ~at ~trace_id:trace before_facts write with
    | Already_held -> t, Already_held
    | Already_done -> t, Already_done
    | Already_absent -> t, Already_absent
    | Refused refusal -> t, Refused refusal
    | Writes { effects; facts = (_ : Keeper_memory_os_types.fact list) } ->
      (match Store.commit_direct store ~at ~by ~trace write effects with
       | Committed { store; line } ->
         let growth =
           growth_molt_trigger place
             ~before_facts
             ~after_facts:(Store.memory store).facts
         in
         after store line growth, Written line
       | Recovery_required evidence ->
         let stop = Librarian_registry_laws.recovery_stop Store.Store_unwritable evidence in
         stop_machine t stop, Recovery_required evidence
       | Stopped stop -> stop_machine t stop, Unavailable (Store_stopped stop)
       | Not_a_snapshot refusal -> t, Not_a_snapshot refusal)
  in
  let maybe_start_growth_molt ~fallback store growth =
    match growth with
    | Some trigger ->
      molts_requested_open place (fallback store) ~at store (Pending_molt_lattice.of_trigger trigger)
    | None -> fallback store
  in
  match t.state with
  | Idle { store; seen_turns } ->
    commit store ~after:(fun store (_ : Librarian_log.commit) growth ->
      maybe_start_growth_molt store growth ~fallback:(fun store ->
        { t with state = Idle { store; seen_turns } }))
  | Asking { store; asking } ->
    commit store ~after:(fun store line growth ->
      let pending_molt =
        match growth with
        | Some trigger -> latch_pending_molt t.pending_molt trigger
        | None -> t.pending_molt
      in
      { t with
        state =
          Asking
            { store
            ; asking =
                { asking with removed_rev = Withdrawal.record asking.removed_rev (removed_by line) }
            }
      ; pending_molt
      })
  | Resting store ->
    commit store ~after:(fun store (_ : Librarian_log.commit) growth ->
      maybe_start_growth_molt store growth ~fallback:(fun store -> { t with state = Resting store }))
  (* Memory changed, so the head item with Memory is another question (§9.3). *)
  | Refused_at_bottom store ->
    commit store ~after:(fun store (_ : Librarian_log.commit) growth ->
      let t =
        match growth with
        | Some trigger -> { t with pending_molt = latch_pending_molt t.pending_molt trigger }
        | None -> t
      in
      next_ask place t ~at store)
  | Stopped stop -> t, Unavailable (Store_stopped stop)
;;

type skip_target =
  | Head_item of
      { turn_log : Keeper_turn_log.Log_id.t
      ; line : int
      ; item : Librarian_unit.item_name
      }
  | Unreadable_unit of
      { turn_log : Keeper_turn_log.Log_id.t
      ; line : int
      }
[@@deriving eq]

type act_refusal =
  | Nothing_to_resume
  | Not_stopped
  | Snapshot_mismatch
  | Snapshot_unreadable
  | Not_replaced
  | Turn_log_unread
  | Not_the_head of { now : skip_target option }
  | Not_the_faulted_line
  | Turn_log_stopped_on_line
  | Content_unread
  | Act_unavailable of unavailable

type act_answer =
  | Done
  | Not_done of act_refusal

let resume ?declared place ~boot t ~at =
  match t.state with
  | Stopped (_ : Store.stop) ->
    let opened = boot () in
    let lane = match declared with Some read -> read () | None -> t.lane in
    booted_with_pending place ~at ~lane ~last_ask:t.last_ask ~pending_molt:t.pending_molt opened,
    Done
  | Resting store | Refused_at_bottom store ->
    next_ask place { t with bottom = Librarian_bottom.empty } ~at store, Done
  | Idle _ | Asking _ -> t, Not_done Nothing_to_resume
;;

let can_adopt (stop : Store.stop) =
  let module Opening = Librarian_recovery_laws.Opening in
  Opening.permitted
    (match stop with
     | Log_diverged _ -> Diverged
     | Log_unreadable -> Lost
     | Memory_unreadable -> Bad_memory
     | Store_unwritable -> Unwritable
     | Raised _ -> Raised)
;;

let adopt { memory_dir; turns_dir; keeper_id } t ~at ~by ~observed =
  match t.state with
  | Idle _ | Asking _ | Resting _ | Refused_at_bottom _ -> t, Not_done Not_stopped
  | Stopped stop when not (can_adopt stop) ->
    t, Not_done (Act_unavailable (Store_stopped stop))
  | Stopped _ ->
    (match Store.adopt ~memory_dir ~turns_dir ~keeper_id ~at ~by ~observed with
     | Ok (store, predecessor) ->
       let place = { memory_dir; turns_dir; keeper_id } in
       (* A different decodable row can also put the cursor back. *)
       let next =
         if Librarian_progress_laws.Head.retain Store.equal_tip t.stopped_at predecessor
         then
           next_ask place
             { t with
               narrowing = Librarian_width.empty
             ; stopped_at = None
             ; pending_molt_categories = None
             }
             ~at store
         else
           booted_with_pending place ~at ~lane:t.lane ~last_ask:t.last_ask
             ~pending_molt:t.pending_molt (Ok store)
       in
       next, Done
     | Error Snapshot_mismatch -> t, Not_done Snapshot_mismatch
     | Error Snapshot_unreadable -> t, Not_done Snapshot_unreadable
     | Error (Not_adopted stop) -> stop_machine t stop, Not_done (Act_unavailable (Store_stopped stop)))
;;

(* The turn log a line reads. *)
let reading_log : Librarian_log.line -> Keeper_turn_log.Log_id.t = function
  | Started { turn_log; _ } | Committed { turn_log; _ } -> turn_log
;;

let restart_from place store ~observed =
  let module Reader = Librarian_unread in
  let evidence = Reader.interruption ~turns_path:(turns_path place) (Store.tail store) in
  Result.bind evidence (fun report -> Reader.restart report ~observed)
  |> Result.map_error (function
    | Reader.No_restart -> Not_replaced
    | Unavailable -> Turn_log_unread)
;;

(* §12.4: a refusal leaves the value as it is, so an ask that is out goes
   on. An accepted restart cancels it, and the next ask reads the file from
   its first line with no width or size fact kept (§7.6) and without how the
   last ask ended, which was about where reading stood before (§9.2, §12.2
   E3). *)
let restart_reading place t ~at ~observed =
  match t.state with
  | Stopped stop -> t, Not_done (Act_unavailable (Store_stopped stop))
  | Idle { store; seen_turns = (_ : turn_version option) }
  | Asking { store; asking = (_ : asking) }
  | Resting store
  | Refused_at_bottom store ->
    (match restart_from place store ~observed with
     | Error refusal -> t, Not_done refusal
     | Ok (hole, start) ->
       (match Store.commit_restart store ~at ~hole ~start with
        | Ok { store; line = (_ : Librarian_log.commit) } ->
          ( next_ask place
              (moved t ~narrowing:Librarian_width.empty Reset)
              ~at store
          , Done )
        | Error stop ->
          (* §9.2: the line is unconfirmed, so the act is refused as the
             store stops. *)
          stop_machine t stop, Not_done (Act_unavailable (Store_stopped stop))))
;;

(* What a skip of the head passes, read from the disk when it is taken the
   way an ask of the head item alone reads it, so the line passes what that
   question would carry. The target is taken only when it names what the
   read finds now, in the turn log reading stands in. *)
let skip_from place ~stores store ~by ~target =
  let tail = Store.tail store in
  let turn_log = reading_log tail in
  let width = Librarian_width.head_item in
  let taken now = equal_skip_target target now in
  match Librarian_question_units.units ~turns_path:(turns_path place) ~width tail with
  | Error (Turn_log_unread { detail = (_ : string) }) -> Error Turn_log_unread
  | Error (No_head (_ : Librarian_question_units.no_head) | Turn_log_fault (_ : Librarian_unit.input_fault))
    ->
    (* Nothing is unread, the writer passes the head itself, or another act
       passes what reading stops on. *)
    Error (Not_the_head { now = None })
  | Ok range ->
    (match Librarian_question_units.contents stores ~width range with
     | Error (Content_unread { detail = (_ : string) }) -> Error Content_unread
     | Error (Content_unreadable { span }) ->
       let now = Unreadable_unit { turn_log; line = span.line } in
       if taken now
       then
         Ok
           ( Librarian_log.Operator_skipped { by; missing = [] }
           , Librarian_unread.reach span Whole
           , Librarian_width.Whole_units 1 )
       else Error (Not_the_head { now = Some now })
     | Ok { units; reach; offered; trace = (_ : string) } ->
       let head =
         List.find_opt
           (fun (unit_ : Librarian_read_unit.t) -> Int.equal unit_.line range.head.line)
           units
       in
       (match Option.bind head Librarian_read_unit.first_item with
        | None ->
          (* Every item of the head is missing: the writer passes it as
             [Content_missing] itself. *)
          Error (Not_the_head { now = None })
        | Some item ->
          let now = Head_item { turn_log; line = range.head.line; item } in
          if taken now
          then
            Ok
              ( Librarian_log.Operator_skipped
                  { by; missing = Librarian_read_unit.missing_at units }
              , reach
              , Librarian_width.passed offered reach.within )
          else Error (Not_the_head { now = Some now })))
;;

(* §12.4: a refusal leaves the value as it is, so an ask that is out goes
   on. An accepted skip cancels it, empties the size facts and how the last
   ask ended, and counts for the width memory as a commit of what it passed
   (§7.6, §9.2). The last ask was about the item it passed (§12.2). *)
let skip_item place ~stores t ~at ~by ~target =
  match t.state with
  | Stopped stop -> t, Not_done (Act_unavailable (Store_stopped stop))
  | Idle { store; seen_turns = (_ : turn_version option) }
  | Asking { store; asking = (_ : asking) }
  | Resting store
  | Refused_at_bottom store ->
    (match skip_from place ~stores store ~by ~target with
     | Error refusal -> t, Not_done refusal
     | Ok (hole, reach, passed) ->
       (match Store.commit_skip store ~at ~hole reach with
        | Ok { store; line = (_ : Librarian_log.commit) } ->
          let narrowing = Librarian_width.committed t.narrowing passed in
          next_ask place (moved t ~narrowing Reset) ~at store, Done
        | Error stop ->
          (* §9.2: the line is unconfirmed, so the act is refused as the
             store stops. *)
          stop_machine t stop, Not_done (Act_unavailable (Store_stopped stop))))
;;

let line_to_pass place store ~offset =
  let module Q = Librarian_question_units in
  let probe = Q.probe_line ~turns_path:(turns_path place) ~offset (Store.tail store) in
  Result.bind probe Q.confirm_line
  |> Result.map_error (function
    | Q.Wrong_line -> Not_the_faulted_line
    | Writer_blocked -> Turn_log_stopped_on_line
    | Read_failed -> Turn_log_unread)
;;

(* §12.4: a refusal leaves the value as it is, so an ask that is out goes
   on. An accepted skip cancels it and empties the size facts and how the
   last ask ended, which was about the line it passed (§9.2, §12.2). The
   line passes no unit with items, so the width memory is kept. *)
let skip_line place t ~at ~offset =
  match t.state with
  | Stopped stop -> t, Not_done (Act_unavailable (Store_stopped stop))
  | Idle { store; seen_turns = (_ : turn_version option) }
  | Asking { store; asking = (_ : asking) }
  | Resting store
  | Refused_at_bottom store ->
    (match line_to_pass place store ~offset with
     | Error refusal -> t, Not_done refusal
     | Ok (hole, reach) ->
       (match Store.commit_skip store ~at ~hole reach with
        | Ok { store; line = (_ : Librarian_log.commit) } ->
          ( next_ask place (moved t ~narrowing:t.narrowing Reset) ~at store
          , Done )
        | Error stop ->
          (* §9.2: the line is unconfirmed, so the act is refused as the
             store stops. *)
          stop_machine t stop, Not_done (Act_unavailable (Store_stopped stop))))
;;

type fiber_change =
  | Keep
  | Start of asking
  | Cancel
  | Cancel_then_start of asking

let out = function
  | Asking { asking; store = (_ : Store.t) } -> Some asking
  | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> None
;;

let fiber_change ~before ~after =
  let same (a : asking) (b : asking) = Ticket.same a.ask b.ask in
  match Questions.follow same (out before.state) (out after.state) with
  | Questions.Keep -> Keep
  | Start asking -> Start asking
  | Cancel -> Cancel
  | Replace asking -> Cancel_then_start asking
;;

let interrupted phase ~before ~taken ~published stop =
  let starting =
    match fiber_change ~before ~after:published with
    | Start asking | Cancel_then_start asking -> Ticket.batch asking.ask
    | Keep | Cancel -> Pending_molt_lattice.bottom
  in
  let pending_molt =
    Pending_molt_lattice.recover phase ~before:before.pending_molt
      ~taken:(Pending_molt_lattice.join taken starting)
      ~published:published.pending_molt
  in
  stopped_with_pending ~lane:published.lane ~last_ask:published.last_ask ~pending_molt stop
;;
