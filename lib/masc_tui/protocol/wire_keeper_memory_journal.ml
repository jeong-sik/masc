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

type memory_journal_entry = {
  structural_id : string;
  ok : bool;
  outcome : string option;
  recorded_at : float option;
  revision : int option;
  source_kind : string option;
  added : int;
  removed : int;
  retained : int option;
  invalidated : int;
  error : string option;
}

type journal_activity_event = {
  identity : string;
  recorded_at : float;
  revision : int;
  kind : string;
  before_claims : string list;
  after_claims : string list;
  reason : string option;
}

type keeper_memory_journal = {
  keeper : string;
  returned : int;
  undecodable_lines : int;
  entries : memory_journal_entry list;
  activity_events : journal_activity_event list;
  activity_notes : string list;
}

let decode_memory_journal_entry json =
  let structural_id =
    match optional_string_field json "structural_id" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let ok =
    match optional_bool_field json "ok" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> true
  in
  let* outcome = optional_nonblank_string json "outcome" in
  let* recorded_at = optional_finite_float json "recorded_at" in
  let* revision = optional_int_field json "revision" in
  let source_kind =
    match optional_object_field json "source" with
    | Ok (Some s) -> (
        match optional_nonblank_string s "kind" with Ok v -> v | Error _ -> None)
    | Ok None | Error _ -> None
  in
  let count_list_or_int obj key =
    match member key obj with
    | `List xs -> List.length xs
    | `Int n -> n
    | `Float f -> int_of_float f
    | _ -> 0
  in
  let* added, removed, retained, invalidated =
    match optional_object_field json "change" with
    | Ok (Some c) ->
        let* retained = optional_int_field c "retained" in
        Ok
          ( count_list_or_int c "added",
            count_list_or_int c "removed",
            retained,
            count_list_or_int c "invalidated" )
    | Ok None | Error _ -> Ok (0, 0, None, 0)
  in
  let* error = optional_nonblank_string json "error" in
  Ok
    {
      structural_id;
      ok;
      outcome;
      recorded_at;
      revision;
      source_kind;
      added;
      removed;
      retained;
      invalidated;
      error;
    }

let extract_claim_texts json key =
  match optional_list_field json key with
  | Error _ -> []
  | Ok items ->
      List.filter_map
        (fun item ->
          match optional_nonblank_string item "claim" with
          | Ok (Some c) -> Some c
          | Ok None | Error _ -> None)
        items

let decode_journal_activity_event json =
  let identity =
    match optional_string_field json "identity" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let recorded_at = Wire_common.float_or_0_kc json "recorded_at" in
  let revision = Wire_common.int_or_0_kc json "revision" in
  let* kind = required_nonblank_string json "kind" in
  let before_claims = extract_claim_texts json "before" in
  let after_claims = extract_claim_texts json "after" in
  let* reason = optional_nonblank_string json "reason" in
  Ok { identity; recorded_at; revision; kind; before_claims; after_claims; reason }

let decode_keeper_memory_journal json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let returned = Wire_common.int_or_0_kc body "returned" in
  let undecodable_lines = Wire_common.int_or_0_kc body "undecodable_lines" in
  let* entry_items = optional_list_field body "entries" in
  let* entries = decode_list "entries" decode_memory_journal_entry entry_items in
  let* activity_events, activity_notes =
    match optional_object_field body "activity" with
    | Error _ as err -> err
    | Ok None -> Ok ([], [])
    | Ok (Some act) ->
        let* ev_items = optional_list_field act "events" in
        let* events =
          decode_list "activity.events" decode_journal_activity_event ev_items
        in
        let* notes = optional_string_list act "notes" in
        Ok (events, notes)
  in
  Ok
    {
      keeper;
      returned;
      undecodable_lines;
      entries;
      activity_events;
      activity_notes;
    }
