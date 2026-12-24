module Writer = Keeper_memory_writer_health

type compaction =
  { present : bool
  ; epoch_count : int
  ; archived_turns_count : int
  ; anchor_bytes : int
  ; latest_epoch_id : int option
  ; covers_through_turn : string option
  ; archived_epochs_through : int option
  ; observations_count : int
  ; read_error : string option
  }

type canonical_turns =
  { present : bool
  ; turn_count : int
  ; latest_turn_id : string option
  ; latest_runtime_kind : string option
  ; latest_runtime_id : string option
  ; latest_created_at : float option
  ; compaction_watermark_seq : int option
  ; compaction_watermark_epoch : int option
  ; history_resets_count : int
  ; latest_reset_at : float option
  ; read_error : string option
  }

type t =
  { keeper : string
  ; compaction : compaction
  ; canonical_turns : canonical_turns
  ; memory_digest : Keeper_memory_digest.cached_meta
  ; writer : Writer.keeper_writer
  }

let read_compaction ~keepers_dir ~keeper_id : compaction =
  match Keeper_compaction.inspect_stats ~keepers_dir ~keeper_id with
  | Error error ->
    { present = false
    ; epoch_count = 0
    ; archived_turns_count = 0
    ; anchor_bytes = 0
    ; latest_epoch_id = None
    ; covers_through_turn = None
    ; archived_epochs_through = None
    ; observations_count = 0
    ; read_error = Some (Keeper_compaction.store_error_to_string error)
    }
  | Ok (stats : Keeper_compaction.stats) ->
    let anchor (read : Keeper_compaction.compaction_anchor -> _) =
      Option.map read stats.latest_anchor
    in
    { present = stats.present
    ; epoch_count = stats.epoch_count
    ; archived_turns_count = stats.archived_atom_count
    ; anchor_bytes = stats.anchor_bytes
    ; latest_epoch_id = anchor (fun anchor -> anchor.epoch_id)
    ; covers_through_turn =
        anchor (fun anchor -> Keeper_compaction_atom.coverage_to_string anchor.coverage)
    ; archived_epochs_through =
        anchor (fun anchor -> anchor.archived_epochs_through) |> Option.join
    ; observations_count =
        anchor (fun anchor -> List.length anchor.observations) |> Option.value ~default:0
    ; read_error = None
    }
;;

let read_canonical_turns ~keepers_dir ~keeper_id : canonical_turns =
  match Keeper_canonical_turn_store.inspect_stats ~keepers_dir ~keeper_id with
  | Error error ->
    { present = false
    ; turn_count = 0
    ; latest_turn_id = None
    ; latest_runtime_kind = None
    ; latest_runtime_id = None
    ; latest_created_at = None
    ; compaction_watermark_seq = None
    ; compaction_watermark_epoch = None
    ; history_resets_count = 0
    ; latest_reset_at = None
    ; read_error = Some (Keeper_canonical_turn_store.store_error_to_string error)
    }
  | Ok (stats : Keeper_canonical_turn_store.stats) ->
    { present = stats.present
    ; turn_count = stats.turn_count
    ; latest_turn_id = Option.map Ids.Turn_id.to_string stats.latest_turn_id
    ; latest_runtime_kind =
        Option.map Keeper_canonical_turn_store.runtime_kind_to_string stats.latest_runtime_kind
    ; latest_runtime_id = stats.latest_runtime_id
    ; latest_created_at = stats.latest_created_at
    ; compaction_watermark_seq = Option.map Int64.to_int stats.compaction_watermark_seq
    ; compaction_watermark_epoch = stats.compaction_watermark_epoch
    ; history_resets_count = stats.history_resets_count
    ; latest_reset_at = stats.latest_reset_at
    ; read_error = None
    }
;;

let read ~(config : Workspace.config) ~keeper =
  let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    (* The compactor and the canonical-turn producers follow the configured
       directory; the digest and the writer follow the binding's. *)
    let configured = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
    { keeper
    ; compaction = read_compaction ~keepers_dir:configured ~keeper_id:keeper
    ; canonical_turns = read_canonical_turns ~keepers_dir:configured ~keeper_id:keeper
    ; memory_digest =
        Keeper_memory_digest.read_cached_meta ~keepers_dir:binding.keepers_dir ~keeper_id:keeper
    ; writer = Writer.keeper_writer ~config binding keeper
    })
;;

let dashboard_surface = "/api/v1/keepers/:name/memory-os-internals"
let string_opt = Json_util.string_opt_to_json
let int_opt = Json_util.int_opt_to_json
let float_opt = Json_util.float_opt_to_json

let compaction_json (c : compaction) =
  `Assoc
    [ "present", `Bool c.present
    ; "epoch_count", `Int c.epoch_count
    ; "archived_turns_count", `Int c.archived_turns_count
    ; "anchor_bytes", `Int c.anchor_bytes
    ; "latest_epoch_id", int_opt c.latest_epoch_id
    ; "covers_through_turn", string_opt c.covers_through_turn
    ; "archived_epochs_through", int_opt c.archived_epochs_through
    ; "observations_count", `Int c.observations_count
    ; "read_error", string_opt c.read_error
    ]
;;

let canonical_turns_json (c : canonical_turns) =
  `Assoc
    [ "present", `Bool c.present
    ; "turn_count", `Int c.turn_count
    ; "latest_turn_id", string_opt c.latest_turn_id
    ; "latest_runtime_kind", string_opt c.latest_runtime_kind
    ; "latest_runtime_id", string_opt c.latest_runtime_id
    ; "latest_created_at", float_opt c.latest_created_at
    ; "compaction_watermark_seq", int_opt c.compaction_watermark_seq
    ; "compaction_watermark_epoch", int_opt c.compaction_watermark_epoch
    ; "history_resets_count", `Int c.history_resets_count
    ; "latest_reset_at", float_opt c.latest_reset_at
    ; "read_error", string_opt c.read_error
    ]
;;

let memory_digest_json (digest : Keeper_memory_digest.cached_meta) =
  `Assoc
    [ "present", `Bool digest.present
    ; "revision", int_opt digest.revision
    ; "digest_sha256", string_opt digest.digest_sha256
    ; "bytes", `Int digest.bytes
    ; "fact_count", `Int digest.fact_count
    ; "derived_count", `Int digest.derived_count
    ]
;;

let librarian_molt_json writer =
  let state, molt_fields =
    match Writer.keeper_writer_row writer with
    | None ->
      ( `Null
      , [ "pending_molt", `Null; "pending_molt_categories", `List []; "available_acts", `List [] ] )
    | Some row ->
      `String (Writer.state_token_of row.state), Writer.molt_fields row @ [ Writer.acts_field row ]
  in
  `Assoc
    ([ "writer_kind", `String (Writer.keeper_writer_kind writer); "writer_state", state ]
     @ molt_fields)
;;

let to_json t =
  `Assoc
    [ "keeper", `String t.keeper
    ; "dashboard_surface", `String dashboard_surface
    ; "compaction", compaction_json t.compaction
    ; "canonical_turns", canonical_turns_json t.canonical_turns
    ; "memory_digest", memory_digest_json t.memory_digest
    ; "librarian_molt", librarian_molt_json t.writer
    ]
;;
