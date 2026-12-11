open Board_types

type reserved_settlement = {
  result : (unit, board_error) result;
  exception_ : exn;
  backtrace : Printexc.raw_backtrace;
}
exception Reserved_settlement of reserved_settlement

let rec reserved_exception (exception_, backtrace) = match exception_ with
  | Eio.Cancel.Cancelled _ | Eio.Time.Timeout | Out_of_memory | Stack_overflow | Sys.Break ->
    Some (exception_, backtrace)
  | Eio.Exn.Multiple failures ->
    (match List.find_map reserved_exception failures with
     | None -> None | Some _ -> Some (exception_, backtrace))
  (* exn is open; ordinary exceptions are retained as typed source failures. *)
  | _ -> None

let reserved_failure (failure : Fs_compat.private_jsonl_operation_failure) =
  reserved_exception (failure.exception_, failure.backtrace)

let rec reserved_transaction = function
  | Fs_compat.Private_jsonl_operation_failed failure -> reserved_failure failure
  | Rewrite_stage_failed { failure; cleanup_failures } ->
    (match reserved_failure failure with Some _ as found -> found
     | None -> List.find_map reserved_failure cleanup_failures)
  | Rewrite_published_durability_unknown { failure; _ } -> reserved_failure failure
  | Transaction_settlement_failed { primary; cleanup_failures } ->
    let first = match primary with
      | Transaction_succeeded _ -> None
      | Transaction_failed error -> reserved_transaction error in
    (match first with Some _ -> first | None -> List.find_map reserved_failure cleanup_failures)
  | Stable_lock_contended _ | Unexpected_stable_lock_permissions _
  | Invalid_stable_lock_state _ | Cursor_mismatch _ | Unexpected_transaction_file_kind _
  | Ambiguous_transaction_file_identity _ | Transaction_path_binding_changed _
  | Transaction_content_changed _ | Incomplete_transaction_tail _ | Invalid_transaction_suffix
  | Transaction_append_failed _ -> None

let reserved_diagnostics diagnostics =
  List.find_map (function
    | File_diagnostic { error; _ } -> reserved_transaction error
    | Posts_guard_diagnostic failure -> reserved_transaction failure.guard_error
    | Workspace_diagnostic rejection ->
      Option.bind (Board_workspace_binding.raised rejection) reserved_exception
    | Raised_diagnostic { exception_; backtrace; _ } ->
      reserved_exception (exception_, backtrace)) diagnostics

let carry_reserved result = function
  | None -> ()
  | Some (exception_, backtrace) -> raise (Reserved_settlement { result; exception_; backtrace })

let propagate_reserved exception_ backtrace =
  match reserved_exception (exception_, backtrace) with
  | None -> ()
  | Some (exception_, backtrace) -> Printexc.raise_with_backtrace exception_ backtrace

let defer_reserved ~result exception_ backtrace =
  carry_reserved result (reserved_exception (exception_, backtrace))

let stage_name = function
  | Read_posts -> "read posts" | Decode_posts -> "decode posts"
  | Encode_posts -> "encode posts" | Write_posts -> "write posts"
  | Project_posts -> "project posts" | Report_source -> "report source"

let diagnostic_to_string = function
  | File_diagnostic { file = Posts_file; error } ->
    "posts: " ^ Fs_compat.private_jsonl_transaction_error_to_string error
  | Posts_guard_diagnostic failure ->
    failure.guard_path ^ ": " ^
      Fs_compat.private_jsonl_transaction_error_to_string failure.guard_error
  | Workspace_diagnostic rejection -> Board_workspace_binding.rejection_to_string rejection
  | Raised_diagnostic { stage; exception_; _ } ->
    stage_name stage ^ ": " ^ Printexc.to_string exception_

let failure_to_board_error = function
  | Posts_not_observed -> Io_error "posts source has not been explicitly loaded"
  | Posts_rows_rejected errors ->
    let detail = List.map (function
      | Invalid_posts_json { line; detail } -> Printf.sprintf "line %d: invalid JSON: %s" line detail
      | Invalid_posts_row { line } -> Printf.sprintf "line %d: invalid persisted row schema" line) errors in
    Io_error (String.concat "; " detail)
  | Posts_transaction_failed error -> Io_error (Fs_compat.private_jsonl_transaction_error_to_string error)
  | Posts_missing -> Io_error "posts source is missing after this store observed it"
  | Posts_source_binding_mismatch -> Io_error "posts source belongs to another captured workspace"
  | Posts_policy_source_is_posts_source ->
    Io_error "creation policy source is the posts source file itself"
  | Posts_snapshot_stale -> Io_error "captured posts snapshot is stale"
  | Posts_workspace_binding_refused rejection ->
    Io_error (Board_workspace_binding.rejection_to_string rejection)
  | Posts_raised { exception_; _ } -> Io_error (Printexc.to_string exception_)

let history = function
  | Posts_unobserved -> No_observation
  | Posts_readable { observation; _ } -> Posts_observed observation
  | Posts_refused { last_observed; _ } | Posts_unsettled { last_observed; _ } -> last_observed

let refused store ~seen failure diagnostics = match store.posts_source with
  | Posts_unsettled _ -> ()
  | Posts_unobserved | Posts_readable _ | Posts_refused _ ->
    store.posts_source <- Posts_refused {
      last_observed = history store.posts_source; failure; diagnostics; seen }

let unsettled store ~pending failure diagnostics =
  store.posts_source <- Posts_unsettled {
    last_observed = history store.posts_source; failure; pending; diagnostics }

let retain_trace store diagnostics = match store.posts_source with
  | Posts_unobserved | Posts_unsettled _ -> ()
  | Posts_readable phase -> store.posts_source <- Posts_readable { phase with diagnostics }
  | Posts_refused phase -> store.posts_source <- Posts_refused { phase with diagnostics }

let expected store = match store.posts_source with
  | Posts_readable { observation; _ } ->
    if String.equal observation.source_path (Board_paths.persist_path store)
    then Ok observation else Error Posts_source_binding_mismatch
  | Posts_unobserved -> Error Posts_not_observed
  | Posts_refused { failure; _ } | Posts_unsettled { failure; _ } -> Error failure

let require_readable store =
  expected store
  |> Result.map (fun _ -> ())
  |> Result.map_error failure_to_board_error

let observe_workspace store =
  try Board_paths.observe_workspace store with exception_ ->
    Error (Board_workspace_binding.Raised { exception_; backtrace = Printexc.get_raw_backtrace () })

let finish_workspace store before =
  try
    if Board_workspace_binding.workspace_directory_missing before then
      match observe_workspace store with
      | Error _ as error -> error
      | Ok after when Board_workspace_binding.workspace_directory_missing after ->
        Error (Board_workspace_binding.Workspace_directory_changed (Board_paths.workspace_masc_dir store))
      | Ok after -> Ok after
    else Result.map (fun () -> before)
      (Board_workspace_binding.revalidate store.workspace_binding before)
  with exception_ ->
    Error (Board_workspace_binding.Raised { exception_; backtrace = Printexc.get_raw_backtrace () })

(* The store's binding still names the workspace an earlier observation saw.
   Writes revalidate against the observation they act on. *)
let revalidate_observation store (observation : posts_source_observation) =
  try Board_workspace_binding.revalidate store.workspace_binding observation.workspace_observation
  with exception_ ->
    Error (Board_workspace_binding.Raised { exception_; backtrace = Printexc.get_raw_backtrace () })

(* A posts file may be absent only while this store has never observed one, so
   the first load of a fresh workspace starts empty. Once this store observed an
   actual file, its absence is refused (#47224). *)
let missing_allowed store = match history store.posts_source with
  | No_observation -> true
  | Posts_observed observation -> Fs_compat.Private_jsonl_cursor.is_missing observation.snapshot.cursor

let read_diagnostics = function
  | Posts_complete { diagnostics; _ } | Posts_partial { diagnostics; _ }
  | Posts_unavailable { diagnostics; _ } -> diagnostics

(* What a refusal made from this read carries: a read that returned rows
   took the entries first. *)
let read_seen = function
  | Posts_complete { entries; _ } | Posts_partial { entries; _ } -> Source_file.Read_at entries
  | Posts_unavailable { seen; _ } -> seen

let write_diagnostics = function
  | Posts_written { diagnostics } | Posts_not_written { diagnostics; _ }
  | Posts_write_unknown { diagnostics; _ } -> diagnostics

let fail_read store outcome ~stage exception_ backtrace =
  let diagnostics = read_diagnostics outcome @ [Raised_diagnostic { stage; exception_; backtrace }] in
  let failure = match outcome with
    | Posts_unavailable { failure; _ } -> failure
    | Posts_complete _ | Posts_partial _ -> Posts_raised { exception_; backtrace } in
  let seen = read_seen outcome in
  refused store ~seen failure diagnostics;
  Posts_unavailable { failure; diagnostics; seen }, failure

let finish_read outcome =
  let result = match outcome with
    | Posts_complete _ -> Ok ()
    | Posts_partial { errors; _ } -> Error (failure_to_board_error (Posts_rows_rejected errors))
    | Posts_unavailable { failure; _ } -> Error (failure_to_board_error failure) in
  carry_reserved result (reserved_diagnostics (read_diagnostics outcome))

let finish_write outcome =
  let result = match outcome with
    | Posts_written _ -> Ok ()
    | Posts_not_written { failure; _ } | Posts_write_unknown { failure; _ } ->
      Error (failure_to_board_error failure) in
  (* Reserved causes travel as [Reserved_settlement] so the enclosing persist
     lock releases cleanly; an unknown outcome keeps its evidence and never
     poisons the caller's persistence mutex. Only an explicit non-reserved
     exception crossing [use_rw] poisons it. *)
  carry_reserved result (reserved_diagnostics (write_diagnostics outcome));
  result

(* Physical read of the bound posts file, shared by [read] and [reobserve]. *)
let read_source store =
    let diagnostics = ref [] and seen = ref Source_file.Unread in
    let add diagnostic = diagnostics := !diagnostics @ [diagnostic] in
    let unavailable failure =
      refused store ~seen:!seen failure !diagnostics;
      Posts_unavailable { failure; diagnostics = !diagnostics; seen = !seen } in
    let stage = ref Read_posts in
    try
      (* #55465: the first step. Whatever this read then meets, its refusal
         carries what the directory said before it. *)
      let path = Board_paths.persist_path store in
      let entries = Board_source_file.inspect ~path in
      seen := Source_file.Read_at entries;
      match observe_workspace store with
      | Error rejection -> add (Workspace_diagnostic rejection);
        unavailable (Posts_workspace_binding_refused rejection)
      | Ok before ->
        let result = match store.posts_source_io.posts with
          | None -> Fs_compat.read_private_jsonl_durable_locked_result path ~after:None
          | Some io -> Fs_compat.read_private_jsonl_durable_locked_with_io_for_testing ~io path ~after:None in
        match Fs_compat.private_jsonl_read_success_receipt result with
        | Error error -> add (File_diagnostic { file = Posts_file; error });
          unavailable (Posts_transaction_failed error)
        | Ok receipt ->
          Option.iter (fun error -> add (File_diagnostic { file = Posts_file; error })) receipt.settlement_error;
          let missing = Fs_compat.Private_jsonl_cursor.is_missing receipt.value.cursor in
          match reserved_diagnostics !diagnostics with
          | Some (exception_, backtrace) ->
            (* Required post-read physical checks have not happened: stop
               before any further workspace IO. Whether an absence is allowed
               depends only on this store's history. *)
            unavailable (if missing && not (missing_allowed store) then Posts_missing
              else Posts_raised { exception_; backtrace })
          | None ->
            match finish_workspace store before with
            | Error rejection -> add (Workspace_diagnostic rejection);
              unavailable (Posts_workspace_binding_refused rejection)
            | Ok workspace_observation ->
              if missing && not (missing_allowed store) then unavailable Posts_missing
              else
                let () = stage := Decode_posts in
                let posts = ref [] and errors = ref [] in
                let by_id = ref Set_util.StringMap.empty in
                let slices = ref Set_util.StringMap.empty in
                let covered_bytes = ref 0 in
                let raw_bytes = receipt.value.bytes in
                Board_posts_rows.iter_lines_with_offsets raw_bytes
                  (fun ~line_number ~start ~stop ~has_newline ->
                     if Board_posts_rows.slice_has_content raw_bytes ~start ~stop then
                       let text = String.sub raw_bytes start (stop - start) in
                       match Board_posts_rows.decode ~line:line_number text with
                       | Blank -> ()
                       | Accepted { post; diagnostics } ->
                         Board_content_diagnostics.emit diagnostics;
                         posts := post :: !posts;
                         let id = Post_id.to_string post.id in
                         by_id := Set_util.StringMap.add id post !by_id;
                         let prev_len =
                           match Set_util.StringMap.find_opt id !slices with
                           | Some (s : Board_posts_rows.slice) -> s.length
                           | None -> 0
                         in
                         if Board_posts_rows.is_canonical_slice raw_bytes ~start ~stop ~has_newline then begin
                           let length = stop - start + 1 in
                           slices := Set_util.StringMap.add id { Board_posts_rows.offset = start; length } !slices;
                           covered_bytes := !covered_bytes - prev_len + length
                         end else begin
                           slices := Set_util.StringMap.remove id !slices;
                           covered_bytes := !covered_bytes - prev_len
                         end
                       | Rejected { error; diagnostics } ->
                         Board_content_diagnostics.emit diagnostics;
                         errors := error :: !errors);
                let posts = List.rev !posts and errors = List.rev !errors in
                let observation : posts_source_observation =
                  { source_path = path; snapshot = Fs_compat.snapshot_of_read receipt.value;
                    workspace_observation } in
                match errors with
                | [] ->
                  Board_posts_rows.register_snapshot ~content:observation.snapshot.content
                    ~by_id:!by_id ~slices:!slices ~covered_bytes:!covered_bytes;
                  Posts_complete { observation; posts; diagnostics = !diagnostics; entries }
                | errors -> Posts_partial { observation; posts; errors; diagnostics = !diagnostics; entries }
    with exception_ ->
      let backtrace = Printexc.get_raw_backtrace () in
      add (Raised_diagnostic { stage = !stage; exception_; backtrace });
      unavailable (Posts_raised { exception_; backtrace })

let read store = match store.posts_source with
  | Posts_unsettled { failure; _ } ->
    Posts_unavailable { failure; diagnostics = []; seen = Source_file.Unread }
  | Posts_unobserved | Posts_readable _ | Posts_refused _ -> read_source store

let publish_read store outcome = match store.posts_source with
  | Posts_unsettled _ -> ()
  | Posts_unobserved | Posts_readable _ | Posts_refused _ ->
    match outcome with
    | Posts_complete { observation; diagnostics; _ } ->
      store.posts_source <- Posts_readable { observation; diagnostics }
    | Posts_partial { observation; errors; diagnostics; entries; _ } ->
      store.posts_source <- Posts_refused { last_observed = Posts_observed observation;
        failure = Posts_rows_rejected errors; diagnostics; seen = Source_file.Read_at entries }
    | Posts_unavailable { failure; diagnostics; seen } -> refused store ~seen failure diagnostics

(* Only error branches with actual prepublication evidence are nonwrites. The
   final append fstat uses the same operation tag as its precondition fstat. *)
let rec definitely_not_written = function
  | Fs_compat.Stable_lock_contended _ | Unexpected_stable_lock_permissions _
  | Invalid_stable_lock_state _ | Cursor_mismatch _ | Unexpected_transaction_file_kind _
  | Ambiguous_transaction_file_identity _ | Transaction_path_binding_changed _
  | Transaction_content_changed _ | Incomplete_transaction_tail _ | Invalid_transaction_suffix
  | Rewrite_stage_failed _ -> true
  | Transaction_append_failed { rollback_failures; _ } -> rollback_failures = []
  | Transaction_settlement_failed { primary = Transaction_failed error; _ } -> definitely_not_written error
  | Transaction_settlement_failed { primary = Transaction_succeeded (Cursor_precondition_succeeded _); _ } -> true
  | Transaction_settlement_failed { primary = Transaction_succeeded
      (Read_succeeded _ | Snapshot_succeeded _ | Cursor_succeeded _); _ }
  | Rewrite_published_durability_unknown _ -> false
  | Private_jsonl_operation_failed { operation; _ } ->
    (match operation with
     | Create_parent_directory | Canonicalize_parent_directory | Inspect_stable_lock
     | Open_stable_lock | Set_stable_lock_permissions | Sync_stable_lock_parent
     | Acquire_stable_lock | Read_stable_lock_state | Write_stable_lock_state
     | Sync_stable_lock | Open_transaction_data | Set_transaction_data_permissions
     | Inspect_transaction_path | Read_transaction_data | Create_rewrite_stage
     | Set_rewrite_stage_permissions | Write_rewrite_stage | Sync_rewrite_stage
     | Close_rewrite_stage | Rename_rewrite_stage | Remove_rewrite_stage -> true
     | Inspect_transaction_data | Close_transaction_data | Close_stable_lock
     | Sync_rewrite_parent | Inspect_rewritten_data | Truncate_transaction_data
     | Sync_transaction_data | Remove_transaction_data | Sync_removal_parent -> false)

(* A prewrite nonregular obstruction cannot authorize a write. Retain the old
   expectation so an applied deletion can retry after the original file is
   restored: Fs must still compare its exact identity and bytes. A real read
   failure remains a refusal through [publish_read]. *)
let rec contradicts_observation = function
  | Fs_compat.Cursor_mismatch _ | Transaction_content_changed _
  | Transaction_path_binding_changed _ | Incomplete_transaction_tail _
  | Ambiguous_transaction_file_identity _ -> true
  | Transaction_settlement_failed { primary = Transaction_failed error; _ } -> contradicts_observation error
  | Stable_lock_contended _ | Unexpected_stable_lock_permissions _ | Invalid_stable_lock_state _
  | Unexpected_transaction_file_kind _ | Invalid_transaction_suffix | Private_jsonl_operation_failed _
  | Rewrite_stage_failed _ | Rewrite_published_durability_unknown _
  | Transaction_settlement_failed { primary = Transaction_succeeded _; _ }
  | Transaction_append_failed _ -> false

type file_result =
  (Fs_compat.private_jsonl_snapshot Fs_compat.private_jsonl_success_receipt,
   Fs_compat.private_jsonl_transaction_error) result

(* [on_written] receives the snapshot the store now holds, before it is
   published, so an append can carry the posts index over to it. *)
let classify_write store ~pre_write ~kind ~workspace_observation ~content ~diagnostics ~on_written
    (result : file_result) =
  match result with
  | Ok receipt ->
    let diagnostics = (match receipt.settlement_error with None -> []
      | Some error -> [File_diagnostic { file = Posts_file; error }]) @ diagnostics in
    let observation : posts_source_observation = { source_path = Board_paths.persist_path store;
      snapshot = receipt.value; workspace_observation } in
    on_written receipt.value;
    store.posts_source <- Posts_readable { observation; diagnostics };
    Posts_written { diagnostics }
  | Error error ->
    let diagnostics = File_diagnostic { file = Posts_file; error } :: diagnostics in
    let failure = Posts_transaction_failed error in
    if definitely_not_written error then (
      if contradicts_observation error then refused store ~seen:Source_file.Unread failure diagnostics
      else retain_trace store diagnostics;
      Posts_not_written { failure; diagnostics })
    else
      let pending : posts_unsettled_write =
        { expected = pre_write; kind; intended_content = content } in
      (unsettled store ~pending failure diagnostics; Posts_write_unknown { failure; diagnostics })

let write_raised store ~pre_write ~kind ~content ~diagnostics exception_ backtrace =
  let diagnostics = diagnostics @ [Raised_diagnostic { stage = Write_posts; exception_; backtrace }] in
  let failure = Posts_raised { exception_; backtrace } in
  let pending : posts_unsettled_write =
    { expected = pre_write; kind; intended_content = content } in
  unsettled store ~pending failure diagnostics; Posts_write_unknown { failure; diagnostics }

let write store ~pre_write ~kind ~workspace_observation ~content ~diagnostics ~on_written perform =
  try
    classify_write store ~pre_write ~kind ~workspace_observation ~content ~diagnostics ~on_written
      (perform ())
  with exception_ ->
    write_raised store ~pre_write ~kind ~content ~diagnostics
      exception_ (Printexc.get_raw_backtrace ())

(* #55449, #55465: what a refusal's cause says of the next read
   ([Board_source_file.cause]). A cause the directory entries hold (rows that
   do not decode, a file that went missing, what the file or its lock file
   is) is met again by every read while they stay, so a source that kept
   asking would take persistence at every operation: it is read again once
   an entry differs, or at once when no read made the refusal. A cause they
   do not hold is read again at every call. The case that was written for
   (task-4036): the file moved away from this store's observation (another
   writer appended, replaced or rewrote it), which proves only that the old
   observation is stale. Every later write reuses that stale expectation, so
   without a fresh read the store refuses forever. A read that failed for a
   reason that ends by itself (no descriptor left, an exception) is the same
   case: nothing in the directory changes when it ends (#55546). *)
let cause_of_failure = function
  | Posts_transaction_failed error -> Board_source_file.transaction_cause error
  | Posts_workspace_binding_refused rejection -> Board_source_file.workspace_cause rejection
  | Posts_raised { exception_; _ } -> Board_source_file.exception_cause exception_
  | Posts_not_observed | Posts_rows_rejected _ | Posts_missing
  | Posts_source_binding_mismatch | Posts_policy_source_is_posts_source
  | Posts_snapshot_stale -> Board_source_file.Lasts_while_unchanged

type reobservation =
  | Reobservation_not_due
  | Reobserved of posts_source_read
  | Unsettled_write_pending

let refusal store = match store.posts_source with
  | Posts_refused { failure; seen; _ } -> Board_source_file.refusal_for (cause_of_failure failure) ~seen
  | Posts_unobserved | Posts_readable _ | Posts_unsettled _ -> Board_source_file.Not_refused

(* An unsettled store keeps its unknown-write evidence: a read cannot prove a
   durability-unknown publication durable (the parent-sync case), so only a
   fresh store settles it. Reobservation reports that instead of re-reading. *)
let reobserve store ~asked = match store.posts_source with
  | Posts_unobserved | Posts_readable _ -> Reobservation_not_due
  | Posts_refused _ ->
    if Board_source_file.still_due ~asked (refusal store)
    then Reobserved (read_source store) else Reobservation_not_due
  | Posts_unsettled _ -> Unsettled_write_pending

let observe_guard_refusal store observation failure =
  match store.posts_source with
  | Posts_readable current when current.observation == observation
      && String.equal failure.Fs_compat.guard_path observation.source_path
      && contradicts_observation failure.guard_error ->
    refused store ~seen:Source_file.Unread (Posts_transaction_failed failure.guard_error) [Posts_guard_diagnostic failure]
  | Posts_readable _ | Posts_unobserved | Posts_refused _ | Posts_unsettled _ -> ()

let not_written failure diagnostics = Posts_not_written { failure; diagnostics }

(* A refused workspace marks the store refused; a reserved cause in the
   rejection reaches the caller through [finish_write]. *)
let workspace_not_written store rejection =
  let failure = Posts_workspace_binding_refused rejection in
  let diagnostics = [Workspace_diagnostic rejection] in
  refused store ~seen:Source_file.Unread failure diagnostics; not_written failure diagnostics

let prepare_append store post = match expected store with
  | Error failure -> Error (not_written failure [])
  | Ok observation ->
    match revalidate_observation store observation with
    | Error rejection -> Error (workspace_not_written store rejection)
    | Ok () ->
      let encoded = try Ok (Yojson.Safe.to_string (Board_content_json.persisted_post_to_yojson post) ^ "\n")
        with exception_ -> Error (exception_, Printexc.get_raw_backtrace ()) in
      match encoded with
      | Error (exception_, backtrace) ->
        let diagnostics = [Raised_diagnostic { stage = Encode_posts; exception_; backtrace }] in
        retain_trace store diagnostics;
        Error (not_written (Posts_raised { exception_; backtrace }) diagnostics)
      | Ok suffix -> Ok (observation, suffix)

let register_append_of ~(before : posts_source_observation) ~line post
    (after : Fs_compat.private_jsonl_snapshot) =
  Board_posts_rows.register_append ~before:before.snapshot.content ~after:after.content ~line post

let append store post = match prepare_append store post with
  | Error outcome -> outcome
  | Ok (observation, suffix) ->
        write store ~pre_write:observation ~kind:Append_write
          ~workspace_observation:observation.workspace_observation
          ~content:(Fs_compat.Private_jsonl_content.append observation.snapshot.content suffix)
          ~diagnostics:[] ~on_written:(register_append_of ~before:observation ~line:suffix post)
          (fun () -> Fs_compat.private_jsonl_snapshot_success_receipt
            (match store.posts_source_io.posts with
            | None -> Fs_compat.append_private_jsonl_durable_locked_at_snapshot_result
                observation.source_path ~expected:observation.snapshot suffix
            | Some io -> Fs_compat.append_private_jsonl_durable_locked_at_snapshot_with_io_for_testing
                ~io observation.source_path ~expected:observation.snapshot suffix))

type creation_append =
  | Creation_append_outcome of posts_write_outcome
  | Creation_policy_refused of {
      failure : Fs_compat.private_jsonl_guard_failure;
      outcome : posts_write_outcome;
    }

let append_creation_with_policy store ~(policy : sub_boards_source_observation) post =
  let ordinary outcome = Creation_append_outcome outcome in
  if not (String.equal policy.policy_path (Board_paths.sub_boards_path store)) then
    ordinary (not_written Posts_source_binding_mismatch [])
  else match prepare_append store post with
  | Error outcome -> ordinary outcome
  | Ok (observation, suffix) ->
    let workspace = try Board_workspace_binding.revalidate store.workspace_binding
        policy.policy_workspace
      with exception_ -> Error (Board_workspace_binding.Raised {
        exception_; backtrace = Printexc.get_raw_backtrace () }) in
    match workspace with
    | Error rejection -> ordinary (workspace_not_written store rejection)
    | Ok () ->
      let content = Fs_compat.Private_jsonl_content.append observation.snapshot.content suffix in
      let posts_io = store.posts_source_io.posts in
      let policy_io = store.sub_boards_source_io in
      let diagnostics failures = List.map (fun failure -> Posts_guard_diagnostic failure) failures in
      let guard_refused ~target failure cleanup =
        let trace = diagnostics (failure :: cleanup) in
        let cause = Posts_transaction_failed failure.Fs_compat.guard_error in
        if target && contradicts_observation failure.guard_error then refused store ~seen:Source_file.Unread cause trace
        else retain_trace store trace;
        not_written cause trace in
      try
        let result = match posts_io, policy_io with
          | None, None -> Fs_compat.append_private_jsonl_durable_locked_at_snapshot_with_dependency_result
              observation.source_path ~expected:observation.snapshot
              ~dependency_path:policy.policy_path ~dependency:policy.policy_snapshot suffix
          | Some _, None | None, Some _ | Some _, Some _ ->
            Fs_compat.append_private_jsonl_durable_locked_at_snapshot_with_dependency_with_io_for_testing
              ?io:posts_io ?dependency_io:policy_io
              observation.source_path ~expected:observation.snapshot
              ~dependency_path:policy.policy_path ~dependency:policy.policy_snapshot suffix in
        match result with
        | Fs_compat.Guard_refused failure -> ordinary (guard_refused ~target:true failure [])
        | Fs_compat.Guard_executed {
            value = Fs_compat.Dependency_is_target _; cleanup_failures } ->
          let trace = diagnostics cleanup_failures in
          retain_trace store trace;
          ordinary (not_written Posts_policy_source_is_posts_source trace)
        | Fs_compat.Guard_executed {
            value = Fs_compat.Dependency_guarded (Fs_compat.Guard_refused failure);
            cleanup_failures } ->
          Creation_policy_refused { failure;
            outcome = guard_refused ~target:false failure cleanup_failures }
        | Fs_compat.Guard_executed {
            value = Fs_compat.Dependency_guarded (Fs_compat.Guard_executed {
              value; cleanup_failures = policy_cleanup });
            cleanup_failures = posts_cleanup } ->
          ordinary (classify_write store ~pre_write:observation ~kind:Append_write
            ~workspace_observation:observation.workspace_observation ~content
            ~diagnostics:(diagnostics (policy_cleanup @ posts_cleanup))
            ~on_written:(register_append_of ~before:observation ~line:suffix post)
            (Fs_compat.private_jsonl_snapshot_success_receipt value))
      with exception_ ->
        ordinary (write_raised store ~pre_write:observation ~kind:Append_write ~content
          ~diagnostics:[] exception_ (Printexc.get_raw_backtrace ()))

type snapshot =
  (posts_source_observation * Board_posts_rows.rendered, posts_source_failure) result

let capture ?replacement store : snapshot =
  expected store |> Result.map (fun (observation : posts_source_observation) ->
    observation,
    Board_posts_rows.render_snapshot ?replacement ~base:observation.snapshot.content store.posts)

(* The table holds exactly the observed rows, so the file already has the
   bytes a rewrite would publish. Keep the exact-snapshot fence a rewrite
   checks, without copying the observed content into one string. *)
let confirm_unchanged store (captured : posts_source_observation) =
  let guarded = match store.posts_source_io.posts with
    | None -> Fs_compat.with_private_jsonl_snapshot_guard_result
        captured.source_path ~expected:captured.snapshot ~f:ignore
    | Some io -> Fs_compat.with_private_jsonl_snapshot_guard_with_io_for_testing ~io
        captured.source_path ~expected:captured.snapshot ~f:ignore in
  match guarded with
  | Fs_compat.Guard_executed { value = (); cleanup_failures } ->
    let diagnostics = List.map (fun failure -> Posts_guard_diagnostic failure) cleanup_failures in
    retain_trace store diagnostics;
    Posts_written { diagnostics }
  | Fs_compat.Guard_refused failure ->
    let diagnostics = [Posts_guard_diagnostic failure] in
    let cause = Posts_transaction_failed failure.guard_error in
    if contradicts_observation failure.guard_error
    then refused store ~seen:Source_file.Unread cause diagnostics
    else retain_trace store diagnostics;
    not_written cause diagnostics

let rewrite store (snapshot : snapshot) = match snapshot, expected store with
  | Error failure, _ | _, Error failure -> not_written failure []
  | Ok (captured, rendered), Ok current ->
    if not (String.equal captured.source_path current.source_path) then
      not_written Posts_source_binding_mismatch []
    else if not (Fs_compat.Private_jsonl_cursor.equal captured.snapshot.cursor current.snapshot.cursor
      && Fs_compat.Private_jsonl_content.equal captured.snapshot.content current.snapshot.content) then
      not_written Posts_snapshot_stale []
    else
      match revalidate_observation store captured with
      | Error rejection -> workspace_not_written store rejection
      | Ok () ->
        match rendered with
        | Board_posts_rows.Unchanged -> confirm_unchanged store captured
        | Board_posts_rows.Rendered { bytes; content } ->
          write store ~pre_write:captured ~kind:Rewrite_write
            ~workspace_observation:current.workspace_observation ~content ~diagnostics:[]
            ~on_written:ignore
            (fun () ->
              Board_posts_rows.rewrite_snapshot_receipt ~content (match store.posts_source_io.posts with
              | None -> Fs_compat.rewrite_private_jsonl_durable_locked_at_snapshot_result
                  captured.source_path ~expected:captured.snapshot bytes
              | Some io -> Fs_compat.rewrite_private_jsonl_durable_locked_at_snapshot_with_io_for_testing
                  ~io ~before_sync_rewrite_parent:io.before_sync_parent
                  captured.source_path ~expected:captured.snapshot bytes))
