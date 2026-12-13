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
  let folded =
    match active.folded, active.unsequenced, active.id_counts with
    | None, [], _ -> false
    | _, _, None -> true
    | boundary, _, Some prefix ->
      let through_seq =
        Option.fold ~none:0 ~some:(fun (f : Librarian_archive.folded) -> f.through_seq) boundary
      in
      not (Memory_id_clset.has_exact_coverage prefix ~through_seq)
  in
  { inserted = c.inserted
  ; retracted = c.retracted
  ; removed_otherwise = c.removed_otherwise
  ; last_retracted_at = c.last_retracted_at
  ; unreadable = active.unreadable
  ; lower_bound = counts.lower_bound
  ; folded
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

let to_json t =
  `Assoc
    ([ "inserted", `Int t.inserted
     ; "retracted", `Int t.retracted
     ; "removed_otherwise", `Int t.removed_otherwise
     ; ( "last_retracted_at"
       , match t.last_retracted_at with
         | Some at -> `String (Masc_domain.iso8601_of_unix_seconds at)
         | None -> `Null )
     ]
     @ (if t.unreadable = 0 then [] else [ "unreadable_log_lines", `Int t.unreadable ])
     @ (if t.lower_bound then [ "counts_lower_bound", `Bool true ] else [])
     @ if t.folded then [ "older_history_folded", `Bool true ] else [])
;;

let receipt_field = function
  | Ok t -> "memory_id_history", to_json t
  | Error detail -> "memory_id_history_unavailable", `String detail
;;
