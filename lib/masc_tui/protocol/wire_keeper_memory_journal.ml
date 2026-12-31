open Result.Syntax
open Json_decode_fields
open Wire_common

let keeper_memory_os_internals_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/memory-os-internals" (percent_encode keeper)

type compaction_internals = {
  present : bool;
  epoch_count : int;
  archived_turns_count : int;
  anchor_bytes : int;
  latest_epoch_id : int option;
  covers_through_turn : string option;
  archived_epochs_through : int option;
  observations_count : int option;
  read_error : string option;
}

type canonical_turns_internals = {
  present : bool;
  turn_count : int;
  latest_turn_id : string option;
  latest_runtime_kind : string option;
  latest_runtime_id : string option;
  compaction_watermark_seq : int option;
  compaction_watermark_epoch : int option;
  history_resets_count : int;
  latest_reset_at_unix : float option;
  read_error : string option;
}

type memory_digest_internals = {
  present : bool;
  revision : int option;
  digest_sha256 : string option;
  bytes : int;
  fact_count : int;
  derived_count : int;
}

type librarian_molt_internals = {
  writer_kind : string;
  writer_state : string option;
  pending_molt_kind : string option;
  pending_molt_categories : string list;
  available_act_tokens : string list;
}

type memory_os_internals = {
  keeper : string;
  compaction : compaction_internals;
  canonical_turns : canonical_turns_internals;
  memory_digest : memory_digest_internals;
  librarian_molt : librarian_molt_internals;
}

let decode_memory_os_internals json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* comp_obj = required_object_field body "compaction" in
  let* comp_present = required_bool_field comp_obj "present" in
  let* epoch_count = required_nonnegative_int_field comp_obj "epoch_count" in
  let* archived_turns_count =
    required_nonnegative_int_field comp_obj "archived_turns_count"
  in
  let* anchor_bytes = required_nonnegative_int_field comp_obj "anchor_bytes" in
  let* latest_epoch_id = optional_int_field comp_obj "latest_epoch_id" in
  let* covers_through_turn =
    optional_nonblank_string comp_obj "covers_through_turn"
  in
  let* archived_epochs_through =
    optional_int_field comp_obj "archived_epochs_through"
  in
  let* observations_count = optional_nonnegative_count_field comp_obj "observations_count" in
  let* comp_read_error = optional_nonblank_string comp_obj "read_error" in
  let* turns_obj = required_object_field body "canonical_turns" in
  let* turns_present = required_bool_field turns_obj "present" in
  let* turn_count = required_nonnegative_int_field turns_obj "turn_count" in
  let* latest_turn_id = optional_nonblank_string turns_obj "latest_turn_id" in
  let* latest_runtime_kind =
    optional_nonblank_string turns_obj "latest_runtime_kind"
  in
  let* latest_runtime_id =
    optional_nonblank_string turns_obj "latest_runtime_id"
  in
  let* compaction_watermark_seq =
    optional_int_field turns_obj "compaction_watermark_seq"
  in
  let* compaction_watermark_epoch =
    optional_int_field turns_obj "compaction_watermark_epoch"
  in
  let* history_resets_count =
    optional_nonnegative_count turns_obj "history_resets_count"
  in
  let* latest_reset_at_unix =
    decode_optional_timestamp_unix turns_obj "latest_reset_at"
  in
  let* turns_read_error = optional_nonblank_string turns_obj "read_error" in
  let* dig_obj = required_object_field body "memory_digest" in
  let* dig_present = required_bool_field dig_obj "present" in
  let* revision = optional_int_field dig_obj "revision" in
  let* digest_sha256 = optional_nonblank_string dig_obj "digest_sha256" in
  let* bytes = optional_nonnegative_count dig_obj "bytes" in
  let* fact_count = optional_nonnegative_count dig_obj "fact_count" in
  let* derived_count = optional_nonnegative_count dig_obj "derived_count" in
  let* molt_obj = required_object_field body "librarian_molt" in
  let* writer_kind = required_nonblank_string molt_obj "writer_kind" in
  let* writer_state = optional_nonblank_string molt_obj "writer_state" in
  let* pending_molt_kind =
    match optional_object_field molt_obj "pending_molt" with
    | Ok None -> Ok None
    | Ok (Some pm) -> (
        match optional_nonblank_string pm "kind" with
        | Ok (Some k) -> Ok (Some k)
        | Ok None -> Ok (Some "pending")
        | Error _ as err -> err)
    | Error _ -> optional_nonblank_string molt_obj "pending_molt"
  in
  let* pending_molt_categories =
    optional_string_list molt_obj "pending_molt_categories"
  in
  let* available_act_tokens = optional_string_list molt_obj "available_acts" in
  Ok
    {
      keeper;
      compaction =
        {
          present = comp_present;
          epoch_count;
          archived_turns_count;
          anchor_bytes;
          latest_epoch_id;
          covers_through_turn;
          archived_epochs_through;
          observations_count;
          read_error = comp_read_error;
        };
      canonical_turns =
        {
          present = turns_present;
          turn_count;
          latest_turn_id;
          latest_runtime_kind;
          latest_runtime_id;
          compaction_watermark_seq;
          compaction_watermark_epoch;
          history_resets_count;
          latest_reset_at_unix;
          read_error = turns_read_error;
        };
      memory_digest =
        {
          present = dig_present;
          revision;
          digest_sha256;
          bytes;
          fact_count;
          derived_count;
        };
      librarian_molt =
        {
          writer_kind;
          writer_state;
          pending_molt_kind;
          pending_molt_categories;
          available_act_tokens;
        };
    }

let keeper_memory_journal_path ~keeper ?(limit = 50) ?(activity = true) () =
  Keeper_memory_journal_graphql_query.get_path ~keeper:(String.trim keeper)
    ~limit:(Some (max 1 (min 500 limit)))
    ~include_activity:(Some activity)

type memory_journal_entry =
  | Committed of {
      structural_id : string;
      recorded_at : float;
      revision : int;
      source_kind : string;
      added : int;
      removed : int;
      retained : int option;  (** The current memory file may be unreadable. *)
      invalidated : int;
    }
  | Undecodable of { structural_id : string; error : string }

type journal_activity =
  | Activity_unreported
  | Activity_read of Wire_keeper_memory.keeper_memory_activity
  | Activity_unreadable of string

type keeper_memory_journal = {
  keeper : string;
  returned : int;
  undecodable_lines : int;
  entries : memory_journal_entry list;
  activity : journal_activity;
}

let source_kind_to_string :
    Keeper_memory_journal_graphql_t.memory_source_kind -> string = function
  | Source_librarian -> "librarian"
  | Source_explicit_write -> "explicit_write"
  | Source_explicit_retract -> "explicit_retract"

let check_snapshot_fact
    (fact : Keeper_memory_journal_graphql_t.memory_snapshot_fact) =
  let* _ = required_text ~what:"journal fact memoryId" fact.memory_id in
  let* _ = required_text ~what:"journal fact category" fact.category in
  Ok ()

let check_journal_invalidation
    (inv : Keeper_memory_journal_graphql_t.journal_invalidation) =
  let ids = inv.missing_premise_ids in
  if
    ids = []
    || List.exists (fun id -> String.equal (String.trim id) "") ids
  then Error "invalidated fact needs missing premise IDs"
  else Ok ()

let decode_journal_entry_graphql = function
  | Keeper_memory_journal_graphql_t.KeeperMemoryJournalUndecodableEntry u ->
      let* structural_id =
        required_text ~what:"journal entry structuralId" u.structural_id
      in
      let* error = required_text ~what:"journal entry error" u.error in
      Ok (Undecodable { structural_id; error })
  | Keeper_memory_journal_graphql_t.KeeperMemoryJournalCommittedEntry c ->
      let* structural_id =
        required_text ~what:"journal entry structuralId" c.structural_id
      in
      (* Librarian_log_codec.time_field accepts finite instants before the
         epoch. Activity projection has its own stricter clock constraint. *)
      let* recorded_at =
        if Float.is_finite c.recorded_at then Ok c.recorded_at
        else Error "journal entry recordedAt must be finite"
      in
      let* revision = nonnegative ~what:"journal entry revision" c.revision in
      let source_kind = source_kind_to_string c.source.kind in
      let* _ = decode_list "added" check_snapshot_fact c.change.added in
      let* _ = decode_list "removed" check_snapshot_fact c.change.removed in
      let* _ =
        decode_list "invalidated" check_journal_invalidation
          c.change.invalidated
      in
      let added = List.length c.change.added in
      let removed = List.length c.change.removed in
      let invalidated = List.length c.change.invalidated in
      let retained = c.change.retained in
      if invalidated > removed then Error "more invalidated than removed facts"
      else if Option.fold ~none:false ~some:(fun n -> n < 0) retained then
        Error "negative retained count"
      else
        Ok
          (Committed
             {
               structural_id;
               recorded_at;
               revision;
               source_kind;
               added;
               removed;
               retained;
               invalidated;
             })

(* Pull out the optional [activity] object before decoding the journal entries
   via ATD so that a malformed activity payload degrades to [Activity_unreadable]
   without hiding the committed or undecodable journal rows. *)
let extract_snapshot_activity (data : Yojson.Safe.t) =
  match data with
  | `Assoc fields -> (
      match List.assoc_opt "keeperMemoryJournal" fields with
      | Some
          (`List [ `String "KeeperMemoryJournalSnapshot"; `Assoc snap_fields ])
        ->
          let raw_activity = List.assoc_opt "activity" snap_fields in
          let scrubbed_snap =
            `Assoc
              (("activity", `Null) :: List.remove_assoc "activity" snap_fields)
          in
          let scrubbed_data =
            `Assoc
              (( "keeperMemoryJournal"
               , `List [ `String "KeeperMemoryJournalSnapshot"; scrubbed_snap ]
               )
               :: List.remove_assoc "keeperMemoryJournal" fields)
          in
          (scrubbed_data, raw_activity)
      | Some
          ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
          | `Assoc _ | `List _ )
      | None ->
          (data, None))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      (data, None)

let decode_activity_section ~keeper ~limit ~returned ~undecodable_lines
    ~expect_activity = function
  | None ->
      if expect_activity then Activity_unreadable "activity stream missing"
      else Activity_unreported
  | Some `Null ->
      if expect_activity then Activity_unreadable "activity stream missing"
      else Activity_unreported
  | Some
      (( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _
       | `String _ ) as raw) -> (
      match
        Keeper_memory_journal_graphql_j.memory_activity_of_string
          (Yojson.Safe.to_string raw)
      with
      | exception Atdgen_runtime.Oj_run.Error msg ->
          Activity_unreadable ("activity GraphQL decode failed: " ^ msg)
      | exception Yojson.Json_error msg ->
          Activity_unreadable ("activity GraphQL JSON error: " ^ msg)
      | parsed -> (
          match
            Wire_keeper_memory.decode_memory_activity_from_graphql ~keeper
              ~limit:(max 1 (min 500 limit))
              ~returned ~undecodable_lines parsed
          with
          | Ok activity -> Activity_read activity
          | Error reason -> Activity_unreadable reason))

type memory_journal_read =
  | Memory_journal_ready of keeper_memory_journal
  | Memory_journal_read_error of string

let decode_keeper_memory_journal ?(limit = 50) ?(expect_activity = false) json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let scrubbed_data, raw_activity = extract_snapshot_activity normalized in
  let* (root : Keeper_memory_journal_graphql_t.query_root) =
    try
      Ok
        (Keeper_memory_journal_graphql_j.query_root_of_string
           (Yojson.Safe.to_string scrubbed_data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperMemoryJournal GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperMemoryJournal GraphQL JSON error: " ^ msg)
  in
  match root.keeper_memory_journal with
  | Keeper_memory_journal_graphql_t.KeeperMemoryJournalReadError
      { keeper = _; read_error } ->
      Ok (Memory_journal_read_error read_error)
  | Keeper_memory_journal_graphql_t.KeeperMemoryJournalSnapshot snap ->
      let* keeper = required_text ~what:"keeperMemoryJournal keeper" snap.keeper in
      let* returned =
        nonnegative ~what:"keeperMemoryJournal returned" snap.returned
      in
      let* undecodable_lines =
        nonnegative ~what:"keeperMemoryJournal undecodableLines"
          snap.undecodable_lines
      in
      let* entries =
        decode_list "entries" decode_journal_entry_graphql snap.entries
      in
      let* () =
        let ids =
          List.map
            (function
              | Committed { structural_id; _ }
              | Undecodable { structural_id; _ } ->
                  structural_id)
            entries
        in
        let unreadable =
          List.fold_left
            (fun n -> function Committed _ -> n | Undecodable _ -> n + 1)
            0 entries
        in
        if returned <> List.length entries || undecodable_lines <> unreadable
        then Error "journal counts disagree with entries"
        else if List.length (List.sort_uniq String.compare ids) <> returned then
          Error "duplicate journal entry"
        else Ok ()
      in
      let activity =
        decode_activity_section ~keeper ~limit ~returned ~undecodable_lines
          ~expect_activity raw_activity
      in
      Ok
        (Memory_journal_ready
           { keeper; returned; undecodable_lines; entries; activity })
