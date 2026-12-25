module Source = Keeper_memory_source_current

type t =
  { deferred : Source.file_source list
  ; invalidated : Source.observed_invalidation list
  }

let invalidation_fields ~base_path ~keeper_name ~limit = function
  | [] -> [], []
  | changes ->
    let rows = List.map Source.observed_invalidation_to_json changes in
    let total = List.length rows in
    let fields =
      [ "invalidated_sources_total", `Int total
      ; "invalidated_sources", `List (List.take limit rows)
      ] in
    if total <= limit then fields, []
    else
      try
        let artifact = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Tool_blob_store.put_durable_reuse (Tool_blob_store.create ~base_path)
            ~bytes:(Yojson.Safe.to_string (`List rows)) ~mime:"application/json")
          |> fun artifact -> Tool_output.with_preview artifact "File invalidations from this memory search" in
        fields @ ["invalidated_sources_artifact", Tool_output.normalized_artifact_ref_to_json artifact], [artifact]
      with
      | exn ->
        Llm_provider.Reserved_exn.reraise_if_reserved exn;
        Log.Keeper.warn ~keeper_name "could not retain search invalidations: %s" (Printexc.to_string exn);
        fields @ ["invalidated_sources_artifact_error", `String "The complete receipt could not be retained."], []
;;

type report =
  { fields : (string * Yojson.Safe.t) list
  ; removals : (string * Yojson.Safe.t) list
  ; artifacts : Tool_output.artifact_ref list
  }

let empty = { fields = []; removals = []; artifacts = [] }

let report ~base_path ~keeper_name ~limit { deferred; invalidated } =
  match deferred, invalidated with
  | [], [] -> empty
  | _ ->
    let status, pending = match deferred with
      | [] -> "complete", []
      | sources ->
        "incomplete",
        [ "deferred_sources", `List (List.map (fun (source : Source.file_source) ->
              `Assoc ["source_path", `String source.path;
                      "source_sha256", `String (Keeper_memory_file.digest_to_wire source.sha256)]) sources)
        ; "guidance", `String "Query-matching stored claims could not be verified and were withheld. Retry relevant retrieval before drawing a negative conclusion; no claim body is supplied."
        ] in
    let changes, artifacts = invalidation_fields ~base_path ~keeper_name ~limit invalidated in
    let encode status rows = ["source_verification", `Assoc (("status", `String status) :: rows)] in
    let removals = match changes with [] -> [] | _ -> encode "incomplete" changes in
    { fields = encode status (pending @ changes); removals; artifacts }
;;
