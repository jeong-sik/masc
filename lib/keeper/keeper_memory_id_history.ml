type t =
  { inserted : int
  ; retracted : int
  ; removed_otherwise : int
  ; last_retracted_at : float option
  ; unreadable : int
  ; lower_bound : bool
  ; folded : bool
  }

let of_history ~memory_id history =
  let { Librarian_archive.active; counts; _ } = Librarian_archive.lineage history in
  let c = Memory_id_clset.find counts memory_id in
  { inserted = c.inserted
  ; retracted = c.retracted
  ; removed_otherwise = c.removed_otherwise
  ; last_retracted_at = c.last_retracted_at
  ; unreadable = active.unreadable
  ; lower_bound = counts.lower_bound
  ; folded = Librarian_archive.missing_folded_counters active
  }
;;

let read ~keepers_dir ~keeper_id ~memory_id =
  let path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  (* The same scan [keeper_memory_search] runs for removed facts, off the
     calling fiber's domain like that one. *)
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Librarian_archive.history path |> Result.map (of_history ~memory_id))
  with
  | Ok receipt -> Ok receipt
  | Error error -> Error (Private_jsonl_scan.error_to_string error)
;;

let to_json t last_retracted_at =
  `Assoc
    ([ "inserted", `Int t.inserted
     ; "retracted", `Int t.retracted
     ; "removed_otherwise", `Int t.removed_otherwise
     ; "last_retracted_at", last_retracted_at
     ]
     @ (if t.unreadable = 0 then [] else [ "unreadable_log_lines", `Int t.unreadable ])
     @ (if t.lower_bound then [ "counts_lower_bound", `Bool true ] else [])
     @ if t.folded then [ "older_history_folded", `Bool true ] else [])
;;

let receipt_field result =
  let unavailable detail = "memory_id_history_unavailable", `String detail in
  match result with
  | Error detail -> unavailable detail
  | Ok t ->
    let history at = "memory_id_history", to_json t at in
    (match t.last_retracted_at with
     | None -> history `Null
     | Some at ->
       (match Time_codec.rfc3339_of_unix_checked at with
        | Ok rendered -> history (`String rendered)
        | Error _ -> unavailable "last_retracted_at is outside the RFC 3339 range"))
;;
