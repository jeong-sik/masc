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
  Printf.sprintf "/api/v1/keepers/%s/memory-journal?limit=%d%s"
    (percent_encode keeper) (max 1 limit)
    (if activity then "&activity=1" else "")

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

(* Changes contain stored facts, which have claims and categories, not the
   memory IDs of the activity stream's references. Only project the counts. *)
let check_fact json =
  let* _ = required_nonblank_string json "claim" in
  let* _ = required_nonblank_string json "category" in
  Ok ()

let check_invalidation json =
  let* fact = required_object_field json "fact" in
  let* () = check_fact fact in
  let* ids = required_string_list json "missing_premise_ids" in
  if ids = [] || List.exists (fun id -> String.equal (String.trim id) "") ids then
    Error "invalidated fact needs missing premise IDs"
  else Ok ()

let count change key check =
  let* items = required_list_field change key in
  let* _ = decode_list key check items in
  Ok (List.length items)

let decode_memory_journal_entry json =
  let* structural_id = required_nonblank_string json "structural_id" in
  let* ok = required_bool_field json "ok" in
  if not ok then
    let* error = required_nonblank_string json "error" in
    if List.exists (has_field json) [ "outcome"; "change"; "source"; "revision"; "recorded_at" ] then
      Error "undecodable journal entry also reports a commit"
    else Ok (Undecodable { structural_id; error })
  else
    let* outcome = required_string_field json "outcome" in
    let* () =
      if String.equal outcome "committed" && not (has_field json "error") then Ok ()
      else Error "journal entry does not confirm a commit"
    in
    (* Librarian_log_codec.time_field accepts finite instants before the
       epoch. Activity projection has its own stricter clock constraint. *)
    let* recorded_at = required_finite_float json "recorded_at" in
    let* revision = required_nonnegative_int_field json "revision" in
    let* source = required_object_field json "source" in
    let* source_kind = required_nonblank_string source "kind" in
    let* _ = required_nonblank_string source "trace_id" in
    let* change = required_object_field json "change" in
    let* added = count change "added" check_fact in
    let* removed = count change "removed" check_fact in
    let* invalidated = count change "invalidated" check_invalidation in
    let* retained = required_nullable_int_field change "retained" in
    if invalidated > removed then Error "more invalidated than removed facts"
    else if Option.fold ~none:false ~some:(fun n -> n < 0) retained then
      Error "negative retained count"
    else
      Ok (Committed { structural_id; recorded_at; revision; source_kind;
                      added; removed; retained; invalidated })

let decode_keeper_memory_journal json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* () =
    if has_field body "read_error" then Error "journal read failed" else Ok ()
  in
  let* returned = required_nonnegative_int_field body "returned" in
  let* undecodable_lines = required_nonnegative_int_field body "undecodable_lines" in
  let* entry_items = required_list_field body "entries" in
  let* entries = decode_list "entries" decode_memory_journal_entry entry_items in
  let* () =
    let ids =
      List.map
        (function
          | Committed { structural_id; _ } | Undecodable { structural_id; _ } ->
              structural_id)
        entries
    in
    let unreadable =
      List.fold_left
        (fun n -> function Committed _ -> n | Undecodable _ -> n + 1)
        0 entries
    in
    if returned <> List.length entries || undecodable_lines <> unreadable then
      Error "journal counts disagree with entries"
    else if List.length (List.sort_uniq String.compare ids) <> returned then
      Error "duplicate journal entry"
    else Ok ()
  in
  let activity =
    if not (has_field body "activity") then Activity_unreported
    else
      match Wire_keeper_memory.decode_keeper_memory_activity body with
      | Ok activity -> Activity_read activity
      | Error reason -> Activity_unreadable reason
  in
  Ok { keeper; returned; undecodable_lines; entries; activity }
