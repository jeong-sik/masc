(** Keeper source-bound current memory. *)

open Result.Syntax

let suffix = ".memory-source-current.json"
let max_source_bytes = Keeper_memory_file.max_bytes

type file_source =
  { path : string
  ; sha256 : string
  }

type revalidation_scope =
  | All_sources
  | Selected_sources of file_source list

module Source_identity_set = Set.Make (struct
  type t = file_source
  let compare left right =
    let path = String.compare left.path right.path in
    if path <> 0 then path else String.compare left.sha256 right.sha256
end)

type fact =
  { claim : string
  ; first_seen : float
  ; source : file_source
  }

type invalidation_reason =
  | Source_changed
  | Source_unavailable
[@@deriving enumerate]

type invalidation =
  { source_path : string
  ; invalidated_at : float
  ; reason : invalidation_reason
  }

type observed_invalidation =
  { invalidation : invalidation
  ; previous_sha256 : string
  }

type t =
  { revision : int
  ; updated_at : float
  ; trace_id : string
  ; facts : fact list
  ; invalidations : invalidation list
  }

type projection =
  { snapshot : t option
  ; facts : fact list
  ; invalidations : invalidation list
  ; invalidated_sources : observed_invalidation list
  ; unverified_paths : string list
  }

type source_read_failure =
  | Source_path_rejected of string
  | Source_missing
  | Source_not_a_regular_file
  | Source_too_large of
      { actual_bytes : int
      ; max_bytes : int
      }
  | Source_over_limit of { max_bytes : int }
  | Source_io_failed of string
  | Source_endpoint_unanswered of string

let source_read_failure_to_string = function
  | Source_path_rejected reason -> reason
  | Source_missing -> "source_path does not exist"
  | Source_not_a_regular_file -> "source_path is not a regular file"
  | Source_too_large { actual_bytes; max_bytes } ->
    Printf.sprintf
      "source_path exceeds byte limit actual_bytes=%d max_bytes=%d"
      actual_bytes
      max_bytes
  | Source_over_limit { max_bytes } ->
    Printf.sprintf "source_path exceeds byte limit max_bytes=%d" max_bytes
  | Source_io_failed detail -> "source_path read failed: " ^ detail
  | Source_endpoint_unanswered detail ->
    "source_path endpoint did not answer the read: " ^ detail
;;

type write_error =
  | Source_read_failed of source_read_failure
  | Source_changed_since_read
  | Store_write_failed of string

let write_error_to_string = function
  | Source_read_failed failure -> source_read_failure_to_string failure
  | Source_changed_since_read -> "source file changed since it was read"
  | Store_write_failed detail -> detail
;;

let path_for_keepers_dir ~keepers_dir ~keeper_id =
  Filename.concat keepers_dir (keeper_id ^ suffix)
;;

let keeper_id_of_filename filename = Filename.chop_suffix_opt ~suffix filename
;;

let list_keeper_ids_for_keepers_dir ~keepers_dir =
  if not (Fs_compat.is_directory keepers_dir)
  then []
  else
    Sys.readdir keepers_dir
    |> Array.to_list
    |> List.filter_map keeper_id_of_filename
    |> List.sort String.compare
;;

let invalidation_reason_to_string = function
  | Source_changed -> "source_changed"
  | Source_unavailable -> "source_unavailable"
;;

let invalidation_reason_of_string s = List.find_opt (fun v -> String.equal (invalidation_reason_to_string v) s) all_of_invalidation_reason
;;

let exact_fields = Keeper_memory_os_types.exact_field_names_detail

let non_empty value = not (String.equal (String.trim value) "")

let valid_source_path value =
  non_empty value
  && not (String.contains value '\n')
  && not (String.contains value '\r')
;;

let valid_sha256 value = Option.is_some (Keeper_memory_file.digest_of_wire value)

let finite_nonnegative value = Float.is_finite value && value >= 0.0

(* Rendered lines, tool receipts, and TUI invalidation timestamps all format
   UTC dates. A finite Unix timestamp can still overflow gmtime. *)
let valid_timestamp value =
  finite_nonnegative value && Result.is_ok (Time_codec.rfc3339_of_unix_checked value)
;;

let sha256 content = Keeper_memory_file.(digest_to_wire (digest content))

let render_fact ?(verified = true) fact =
  Printf.sprintf
    "- [category=fact recorded=%s source=file:%S source_sha256=%s%s] %s"
    (Masc_domain.iso8601_of_unix_seconds fact.first_seen)
    fact.source.path
    fact.source.sha256
    (if verified then "" else " unverified=source_unreadable_this_turn")
    fact.claim
;;

let render_invalidation invalidation =
  Printf.sprintf
    "- [invalidated source=file:%S reason=%s] Old claim removed; re-read source."
    invalidation.source_path
    (invalidation_reason_to_string invalidation.reason)
;;

let budget_lines_of ~facts ~invalidations =
  List.map (render_fact ~verified:false) facts
  @ List.map render_invalidation invalidations
;;

let budget_lines = function
  | None -> []
  | Some (snapshot : t) ->
    budget_lines_of ~facts:snapshot.facts ~invalidations:snapshot.invalidations
;;

let source_to_json source =
  `Assoc
    [ "kind", `String "file"
    ; "path", `String source.path
    ; "sha256", `String source.sha256
    ]
;;

let source_of_json = function
  | `Assoc fields ->
    let* () = exact_fields ~subject:"source" [ "kind"; "path"; "sha256" ] fields in
    (match
       List.assoc_opt "kind" fields
       , List.assoc_opt "path" fields
       , List.assoc_opt "sha256" fields
     with
     | Some (`String "file"), Some (`String path), Some (`String digest)
       when valid_source_path path && valid_sha256 digest ->
       Ok { path; sha256 = digest }
     | _ -> Error "source is not a file with a one-line path and a sha256 digest")
  | _ -> Error "source is not a JSON object"
;;

let fact_to_json fact =
  `Assoc
    [ "claim", `String fact.claim
    ; "first_seen", `Float fact.first_seen
    ; "source", source_to_json fact.source
    ]
;;

let fact_of_json = function
  | `Assoc fields ->
    let* () = exact_fields ~subject:"fact" [ "claim"; "first_seen"; "source" ] fields in
    (match
       List.assoc_opt "claim" fields
       , List.assoc_opt "first_seen" fields
       , List.assoc_opt "source" fields
     with
     | Some (`String claim), Some (`Float first_seen), Some source
       when non_empty claim && valid_timestamp first_seen ->
       let+ source = source_of_json source in
       { claim; first_seen; source }
     | Some (`String claim), Some (`Int first_seen), Some source
       when non_empty claim && valid_timestamp (float_of_int first_seen) ->
       let+ source = source_of_json source in
       { claim; first_seen = float_of_int first_seen; source }
     | _ -> Error "fact needs a non-blank claim and a non-negative first_seen in the RFC 3339 range")
  | _ -> Error "fact is not a JSON object"
;;

let invalidation_fields invalidation =
  [ "source_path", `String invalidation.source_path
  ; "invalidated_at", `Float invalidation.invalidated_at
  ; "reason", `String (invalidation_reason_to_string invalidation.reason)
  ]
;;

let invalidation_to_json invalidation = `Assoc (invalidation_fields invalidation)

let observed_invalidation_to_json observed =
  `Assoc (("previous_sha256", `String observed.previous_sha256) :: invalidation_fields observed.invalidation)
;;

let invalidation_of_json = function
  | `Assoc fields ->
    let* () =
      exact_fields ~subject:"invalidation" [ "source_path"; "invalidated_at"; "reason" ] fields
    in
    let reason_of_string reason =
      Option.to_result
        ~none:(Printf.sprintf "invalidation reason %S is unknown" reason)
        (invalidation_reason_of_string reason)
    in
    (match
       List.assoc_opt "source_path" fields
       , List.assoc_opt "invalidated_at" fields
       , List.assoc_opt "reason" fields
     with
     | Some (`String source_path), Some (`Float invalidated_at), Some (`String reason)
       when valid_source_path source_path && valid_timestamp invalidated_at ->
       let+ reason = reason_of_string reason in
       { source_path; invalidated_at; reason }
     | Some (`String source_path), Some (`Int invalidated_at), Some (`String reason)
       when valid_source_path source_path && valid_timestamp (float_of_int invalidated_at) ->
       let+ reason = reason_of_string reason in
       { source_path; invalidated_at = float_of_int invalidated_at; reason }
     | _ ->
       Error
         "invalidation needs a one-line source_path, a non-negative invalidated_at \
          in the RFC 3339 range and a string reason")
  | _ -> Error "invalidation is not a JSON object"
;;

let list_of_json ~subject decode = function
  | `List values ->
    let rec loop index decoded = function
      | [] -> Ok (List.rev decoded)
      | value :: rest ->
        (match decode value with
         | Ok value -> loop (index + 1) (value :: decoded) rest
         | Error detail -> Error (Printf.sprintf "%s[%d]: %s" subject index detail))
    in
    loop 0 [] values
  | _ -> Error (subject ^ " is not a JSON array")
;;

module Path_set = Set.Make (String)

let paths_are_unique_and_disjoint facts invalidations =
  let add_unique seen path =
    if Path_set.mem path seen then None else Some (Path_set.add path seen)
  in
  let seen =
    List.fold_left
      (fun seen fact -> Option.bind seen (fun seen -> add_unique seen fact.source.path))
      (Some Path_set.empty)
      facts
  in
  List.fold_left
    (fun seen invalidation ->
       Option.bind seen (fun seen -> add_unique seen invalidation.source_path))
    seen
    invalidations
  |> Option.is_some
;;

let to_json snapshot =
  `Assoc
    [ "revision", `Int snapshot.revision
    ; "updated_at", `Float snapshot.updated_at
    ; "trace_id", `String snapshot.trace_id
    ; "facts", `List (List.map fact_to_json snapshot.facts)
    ; "invalidations", `List (List.map invalidation_to_json snapshot.invalidations)
    ]
;;

let of_json = function
  | `Assoc fields ->
    let* () =
      exact_fields ~subject:"snapshot"
        [ "revision"; "updated_at"; "trace_id"; "facts"; "invalidations" ]
        fields
    in
    (match
       List.assoc_opt "revision" fields
       , List.assoc_opt "updated_at" fields
       , List.assoc_opt "trace_id" fields
       , List.assoc_opt "facts" fields
       , List.assoc_opt "invalidations" fields
     with
     | ( Some (`Int revision)
       , Some updated_at_json
       , Some (`String trace_id)
       , Some facts_json
       , Some invalidations_json ) ->
       let* updated_at =
         match updated_at_json with
         | `Float value -> Ok value
         | `Int value -> Ok (float_of_int value)
         | _ -> Error "updated_at is not a number"
       in
       let* facts = list_of_json ~subject:"facts" fact_of_json facts_json in
       let* invalidations =
         list_of_json ~subject:"invalidations" invalidation_of_json invalidations_json
       in
       if revision < 1
       then Error "revision is below 1"
       else if not (valid_timestamp updated_at)
       then Error "updated_at must be non-negative and in the RFC 3339 range"
       else if not (non_empty trace_id)
       then Error "trace_id is blank"
       else if not (paths_are_unique_and_disjoint facts invalidations)
       then Error "a source path appears in more than one fact or invalidation"
       else Ok { revision; updated_at; trace_id; facts; invalidations }
     | _ -> Error "revision is not an integer or trace_id is not a string")
  | _ -> Error "snapshot is not a JSON object"
;;

let parse path content =
  try
    match of_json (Yojson.Safe.from_string content) with
    | Ok snapshot -> Ok snapshot
    | Error detail ->
      Error (Printf.sprintf "%s: invalid source-bound memory snapshot: %s" path detail)
  with
  | Yojson.Json_error message ->
    Error (Printf.sprintf "%s: invalid JSON: %s" path message)
;;

let max_absence_retries = 4

let read_for_keepers_dir ~keepers_dir ~keeper_id =
  let path = path_for_keepers_dir ~keepers_dir ~keeper_id in
  let rec read attempt =
    match Fs_compat.load_regular_file_opt path with
    | Ok None ->
      (match Fs_compat.exact_path_kind ~follow:false path with
       | Fs_compat.Exact_missing -> Ok None
       | Fs_compat.Exact_kind Unix.S_REG when attempt < max_absence_retries ->
         read (attempt + 1)
       | Fs_compat.Exact_kind Unix.S_REG ->
         Error
           (Printf.sprintf
              "source-bound memory read failed path=%s: snapshot changed during absence check"
              path)
       | Fs_compat.Exact_kind
           (Unix.S_LNK | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK) ->
         Error
           (Printf.sprintf
              "source-bound memory read failed path=%s: current snapshot entry has no readable target"
              path)
       | Fs_compat.Exact_unknown ->
         Error
           (Printf.sprintf
              "source-bound memory read failed path=%s: unable to verify absence"
              path)
       | exception (Unix.Unix_error _ | Sys_error _ | Eio.Io _ as exn) ->
         Error
           (Printf.sprintf "source-bound memory read failed path=%s: %s" path
              (Printexc.to_string exn)))
    | Ok (Some content) ->
      let+ snapshot = parse path content in
      Some snapshot
    | Error failure ->
      Error
        (Printf.sprintf "source-bound memory read failed path=%s: %s" path
           (Fs_compat.regular_file_read_error_to_string failure))
  in
  read 0
;;

let read_budget_lines ~keepers_dir ~keeper_id =
  Result.map budget_lines (read_for_keepers_dir ~keepers_dir ~keeper_id)
;;

(* A microVM or remote Keeper writes its files on the endpoint, not on the
   host, so a host stat of the resolved path always answered ENOENT: on
   2026-09-17..23 every one of 86 microVM source_path writes failed and no
   source-bound fact existed on any Keeper. The endpoint tree is read through
   the same backend Read uses; a tree shared with the host (a Docker mount)
   is read on the host as before.

   The endpoint reports a missing path, a non-file, a file it could not
   read and a file outside the sandbox by exit status, through the same
   confined open Read uses (#35934): the path is opened once, the opened file
   is checked against the root that admitted the path, and head reads that
   same descriptor. Only head's own failure status (1) becomes the open-failed
   exit; any other status (126/127: no head on the endpoint, 128+n: head was
   signalled) passes through undeclared, because it is about the endpoint,
   not the file. Every answer about the file is a declared exit, so the
   caller's mistake (wrong path) and one unreadable file stay apart from an
   endpoint that did not answer at all, without parsing its stderr. *)
let endpoint_source_argv ~(confined : Keeper_sandbox_read_backend.confined_path) ~max_bytes =
  [ "sh"
  ; "-c"
  ; Keeper_sandbox_read_backend.confined_open_prelude
    ^ Printf.sprintf
        {|head -c "$3"; s=$?; if [ "$s" -eq 1 ]; then exit %d; fi; exit "$s"|}
        (Keeper_sandbox_read_backend.confined_open_exit Keeper_sandbox_read_backend.Open_failed)
  ; "sh"
  ; confined.root
  ; confined.path
  ; string_of_int max_bytes
  ]
;;

let source_failure_of_refusal = function
  | Keeper_sandbox_read_backend.Path_missing -> Source_missing
  | Keeper_sandbox_read_backend.Not_a_regular_file -> Source_not_a_regular_file
  | Keeper_sandbox_read_backend.Open_failed ->
    Source_io_failed "the endpoint could not read source_path"
  | Keeper_sandbox_read_backend.Outside_root ->
    Source_path_rejected "source_path resolves outside the sandbox through a symlink"
  | Keeper_sandbox_read_backend.Root_moved ->
    Source_path_rejected "the sandbox root no longer resolves to its configured directory"
  (* The endpoint cannot say which file it opened: that holds for every
     source it would read, so it is the endpoint's answer, not this file's. *)
  | Keeper_sandbox_read_backend.Opened_file_unresolved ->
    Source_endpoint_unanswered "the endpoint could not resolve the opened source_path"
;;

let endpoint_source_read_of_outcome = function
  (* The command did not finish with one of its declared exits: the
     transport failed, the guest is absent, the read timed out, or the
     process was signalled. None of that is an answer about this file. *)
  | Error detail -> Error (Source_endpoint_unanswered detail)
  | Ok (Unix.WEXITED 0, content) when String.length content > max_source_bytes ->
    Error (Source_over_limit { max_bytes = max_source_bytes })
  | Ok (Unix.WEXITED 0, content) -> Ok content
  | Ok (Unix.WEXITED code, _) ->
    (match Keeper_sandbox_read_backend.confined_open_refusal_of_exit code with
     | Some refusal -> Error (source_failure_of_refusal refusal)
     (* Not produced by the backend, which returns [Ok] only for a status in
        [ok_exit_codes]. *)
     | None ->
       Error
         (Source_endpoint_unanswered "endpoint source read ended outside its declared exits"))
  (* Not produced by the backend either; the status type is wider than its
     contract. *)
  | Ok ((Unix.WSIGNALED _ | Unix.WSTOPPED _), _) ->
    Error
      (Source_endpoint_unanswered "endpoint source read ended outside its declared exits")
;;

let read_endpoint_source ~config ~meta ~resolved =
  let timeout_sec = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read () in
  (* One byte past the limit tells an over-limit source from one exactly at it. *)
  let fetch_bytes = max_source_bytes + 1 in
  match Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path:resolved with
  | Error detail -> Error (Source_io_failed detail)
  | Ok confined ->
    (* Raw bytes: the text capture keeps only a bounded head and tail, which
       would hash text the file does not hold. The command bounds its own
       output with head -c. *)
    Keeper_sandbox_read_backend.run_command_with_capture
      ~ok_exit_codes:(0 :: Keeper_sandbox_read_backend.confined_open_exits)
      ~config
      ~meta
      ~command_argv:(endpoint_source_argv ~confined ~max_bytes:fetch_bytes)
      ~max_bytes:None
      ~timeout_sec
      ()
    |> endpoint_source_read_of_outcome
;;

let read_source ~config ~meta ~source_path =
  match
    Keeper_tool_shared_runtime.resolve_keeper_read_path
      ~config
      ~meta
      ~raw_path:source_path
  with
  | Error (refusal : Keeper_alerting_path.path_refusal) ->
    Error (Source_path_rejected refusal.message)
  | Ok resolved ->
  match
    Keeper_types_profile_sandbox.tree_location_of_profile
      meta.Keeper_meta_contract.sandbox_profile
  with
  | Keeper_types_profile_sandbox.Endpoint_owned -> read_endpoint_source ~config ~meta ~resolved
  | Keeper_types_profile_sandbox.Shared_mount ->
  try
    let stats = Unix.stat resolved in
    if stats.st_kind <> Unix.S_REG
    then Error Source_not_a_regular_file
    else if stats.st_size > max_source_bytes
    then
      Error
        (Source_too_large { actual_bytes = stats.st_size; max_bytes = max_source_bytes })
    else (
      let content = Fs_compat.load_file resolved in
      if String.length content > max_source_bytes
      then
        Error
          (Source_too_large
             { actual_bytes = String.length content; max_bytes = max_source_bytes })
      else Ok content)
  with
  | Eio.Cancel.Cancelled _ as error -> raise error
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Error Source_missing
  | Sys_error message -> Error (Source_io_failed message)
  | Unix.Unix_error (error, operation, _) ->
    Error
      (Source_io_failed
         (Printf.sprintf "operation=%s: %s" operation (Unix.error_message error)))
;;

module Replacement = Keeper_memory_budget_laws.Replacement

let save_snapshot ~stage ~on_commit path snapshot =
  let content = Yojson.Safe.pretty_to_string (to_json snapshot) ^ "\n" in
  let record event = stage := Replacement.step !stage event in
  let installed () =
    record (Renamed snapshot.revision);
    match Replacement.publication !stage with
    | Saved revision -> on_commit revision
    | Not_written | Dispatched -> assert false
  in
  record Enter;
  match Fs_compat.save_file_atomic_staged path content with
  | Ok () ->
    installed ();
    Ok snapshot
  | Error failure ->
    (match failure.stage with
     | Before_rename -> record Before_rename
     | After_rename -> installed ());
    if Llm_provider.Reserved_exn.contains_reserved failure.exception_ then
      Printexc.raise_with_backtrace failure.exception_ failure.backtrace;
    Error
      (Printf.sprintf
         "source-bound memory atomic write failed path=%s: %s"
         path (Fs_compat.atomic_replace_failure_to_string failure))
;;

let trace_id meta = Keeper_id.Trace_id.to_string meta.Keeper_meta_contract.runtime.trace_id

module Revision = Keeper_memory_budget_laws.Revision

let update_locked ?(stage = ref Replacement.Preparing) ~store_error ~keepers_dir ~keeper_id ~on_commit build =
  let path = path_for_keepers_dir ~keepers_dir ~keeper_id in
  let* previous =
    Result.map_error store_error (read_for_keepers_dir ~keepers_dir ~keeper_id)
  in
  let* change, outcome = build previous in
  let prior = match previous with None -> 0 | Some snapshot -> snapshot.revision in
  match Revision.plan Int.max_int prior change with
  | Unchanged current -> Ok (current, outcome)
  | Exhausted -> Error (store_error "source-bound memory revision exhausted")
  | Save next ->
    let+ snapshot =
      save_snapshot ~stage ~on_commit:(fun revision -> on_commit revision outcome) path next
      |> Result.map_error store_error
    in
    snapshot, outcome
;;

type commit_observer = keepers_dir:string -> keeper_id:string -> unit

let health_commit_observers : (unit ref * commit_observer) list Atomic.t = Atomic.make []

let install_commit_observer observer =
  let token = ref () in
  Lockfree_atomic.update health_commit_observers (fun active -> (token, observer) :: active);
  fun () -> Lockfree_atomic.update health_commit_observers (List.remove_assq token)

module Publication = Keeper_memory_budget_laws.Publication

let capture f =
  match f () with
  | value -> Publication.Returned value
  | exception exn -> Publication.Threw [ exn, Printexc.get_raw_backtrace () ]
;;

let with_cleanup work cleanup =
  let result = capture work in
  let cleaned = capture cleanup in
  (* Combining a bare cancellation with another error via Eio.Exn.combine
     discards cancellation. Preserve both causes and both traces here. *)
  match Publication.finish List.append result cleaned with
  | Returned value -> value
  | Threw [ (exn, trace) ] -> Printexc.raise_with_backtrace exn trace
  | Threw failures -> raise (Eio.Exn.Multiple failures)
;;

let with_commit_notification
      ?clock ?(on_saved = ignore) ~lock_error ~keepers_dir ~keeper_id write
  =
  Fs_compat.mkdir_p keepers_dir;
  let keepers_dir = Unix.realpath keepers_dir in
  let committed = ref Publication.Not_written in
  let notify_after_write () =
    let state, receipt = Publication.publish !committed in
    committed := state;
    let notify (revision, outcome) =
      with_cleanup
        (fun () ->
          Keeper_memory_commit_notifications.notify_committed
            { keepers_dir; keeper_id; store = Source_bound; revision })
        (fun () ->
          (* A subscriber can cancel this context after publication.
             Finish the saved observation and wake before propagating it. *)
          match Fs_compat.execution_context () with
          | Eio_fiber -> Eio.Cancel.protect (fun () -> on_saved outcome)
          | Non_eio -> on_saved outcome)
    in
    let attempt () =
      match Atomic.get health_commit_observers with
      | [] -> ()
      | (_, observer) :: _ -> observer ~keepers_dir ~keeper_id
    in
    with_cleanup (fun () -> Option.iter notify receipt) attempt
  in
  (* Only a confirmed rename under the source lock marks the receipt.
     The observer can reenter this store after the mark is taken. *)
  let on_commit revision outcome =
    committed := Publication.Saved (revision, outcome)
  in
  let entered = ref false in
  let acquire () =
    let path = path_for_keepers_dir ~keepers_dir ~keeper_id in
    File_lock_eio.with_lock ?clock path (fun () ->
      entered := true;
      write ~keepers_dir on_commit)
  in
  (* Classify a lone acquisition failure only after joining both outcomes.
     A callback or release can raise after publication. *)
  match with_cleanup acquire notify_after_write with
  | result -> result
  | exception ((Unix.Unix_error _ | Sys_error _) as exn) when not !entered ->
    Error (lock_error ("source memory lock unavailable: " ^ Printexc.to_string exn))
  | exception File_lock_eio.Flock_timeout _ when not !entered ->
    Error (lock_error "source memory lock acquisition timed out")
;;

let upsert_file_fact_recording stage
      ?clock
      ?expected_sha256
      ~ordinary_facts
      ~config
      ~meta
      ~keepers_dir
      ~now
      ~claim
      ~source_path
      ()
  =
  let source_path = String.trim source_path in
  let claim = String.trim claim in
  if not (valid_source_path source_path)
  then Error (Source_read_failed (Source_path_rejected "source_path must be non-empty"))
  else if not (non_empty claim)
  then Error (Store_write_failed "source-bound memory claim must be non-empty")
  else if not (valid_timestamp now)
  then
    Error
      (Store_write_failed
         "source-bound memory timestamp must be non-negative and in the RFC 3339 range")
  else
      let propose (location : Keeper_memory_os_render.location) incoming_source (previous : t option) =
        let previous_facts, previous_invalidations, first_seen =
          match previous with
          | None -> [], [], now
          | Some snapshot ->
            let first_seen =
              List.find_map
                (fun fact ->
                   if
                     String.equal fact.source.path source_path
                     && String.equal fact.claim claim
                     && String.equal fact.source.sha256 incoming_source.sha256
                   then Some fact.first_seen
                   else None)
                snapshot.facts
              |> Option.value ~default:now
            in
            snapshot.facts, snapshot.invalidations, first_seen
        in
        let facts =
          previous_facts
          |> List.filter (fun fact -> not (String.equal fact.source.path source_path))
          |> fun facts ->
          facts @ [ { claim; first_seen; source = incoming_source } ]
        in
        let invalidations =
          List.filter
            (fun invalidation -> not (String.equal invalidation.source_path source_path))
            previous_invalidations
        in
        let* ordinary = ordinary_facts ~keepers_dir:location.keepers_dir in
        let source_lines = budget_lines_of ~facts ~invalidations in
        let previous_bytes =
          Keeper_memory_os_render.facts_payload_bytes
            ~ordinary_facts:ordinary
            ~source_lines:
              (budget_lines_of ~facts:previous_facts ~invalidations:previous_invalidations)
        in
        let* budget_outcome =
          match
            Keeper_memory_os_render.evaluate_facts_budget
              ~origin:(Source_proposal location) ~keeper_id:meta.Keeper_meta_contract.name
              ~previous_bytes
              ~ordinary_facts:ordinary
              ~source_lines
          with
          | (Keeper_memory_os_render.Within_threshold _
            | Keeper_memory_os_render.Molt_recommended _) as outcome ->
            Ok outcome
          | Keeper_memory_os_render.Backstop_exceeded
              { budget; hard_limit_bytes; reason } ->
            Error
              (Keeper_memory_os_render.backstop_rejection_message
                 ~budget
                 ~hard_limit_bytes
                 ~reason)
        in
        Ok
          ( Revision.Replace (fun revision ->
              { revision; updated_at = now; trace_id = trace_id meta; facts; invalidations })
          , (location, previous_bytes, source_lines, budget_outcome) )
      in
      let store_error detail = Store_write_failed detail in
      let build location previous =
        let* content = read_source ~config ~meta ~source_path
          |> Result.map_error (fun failure -> Source_read_failed failure) in
        let observed = Keeper_memory_file.digest content in
        match expected_sha256 with
        | Some expected when expected <> observed -> Error Source_changed_since_read
        | Some _ | None ->
          let source = { path = source_path; sha256 = Keeper_memory_file.digest_to_wire observed } in
          Result.map_error store_error (propose location source previous)
      in
      let keeper_id = meta.Keeper_meta_contract.name in
      let on_saved ((location : Keeper_memory_os_render.location), previous, source_lines, outcome) =
        let module Render = Keeper_memory_os_render in
        let notify = Render.notify_molt_if_recommended ~location ~keeper_id in
        match (outcome : Render.facts_budget_outcome) with
        | Molt_recommended _ | Backstop_exceeded _ -> notify outcome
        | Within_threshold { maximum_bytes; total_bytes; _ } ->
          (* An ordinary commit can read the old source after the source
             proposal read the old ordinary snapshot. Confirm the crossing
             on the saved source and a fresh ordinary observation. *)
          let failed detail =
            Log.Keeper.warn ~keeper_name:keeper_id
              "source memory saved, aggregate growth recheck unavailable: %s" detail;
            None
          in
          let read () =
            try
              match ordinary_facts ~keepers_dir:location.keepers_dir with
              | Error detail -> failed detail
              | Ok ordinary_facts ->
                let now = Render.measure_facts_budget ~maximum_bytes ~ordinary_facts ~source_lines in
                Some (now.total_bytes, Render.Molt_recommended now)
            with exn ->
              Llm_provider.Reserved_exn.reraise_if_reserved exn;
              failed (Printexc.to_string exn)
          in
          Keeper_memory_budget_laws.Crossing.confirm maximum_bytes previous total_bytes read
          |> Option.iter notify
      in
      with_commit_notification ?clock ~on_saved ~lock_error:store_error ~keepers_dir ~keeper_id
        (fun ~keepers_dir on_commit ->
           let location : Keeper_memory_os_render.location =
             { base_path = config.Workspace.base_path; keepers_dir }
           in
           update_locked ~stage ~store_error ~keepers_dir ~keeper_id ~on_commit (build location))
      |> Result.map fst
;;

let upsert_file_fact
      ?clock ?expected_sha256 ~ordinary_facts ~config ~meta ~keepers_dir ~now ~claim ~source_path ()
  =
  upsert_file_fact_recording (ref Replacement.Preparing)
    ?clock ?expected_sha256 ~ordinary_facts ~config ~meta ~keepers_dir ~now ~claim ~source_path ()
;;

let upsert_file_fact_with_outcome
      ?clock ?expected_sha256 ~ordinary_facts ~config ~meta ~keepers_dir ~now ~claim ~source_path ()
  =
  let stage = ref Replacement.Preparing in
  let failed reason = Error (reason, Replacement.classify !stage) in
  match
    upsert_file_fact_recording stage
      ?clock ?expected_sha256 ~ordinary_facts ~config ~meta ~keepers_dir ~now ~claim ~source_path ()
  with
  | Ok _ as saved -> saved
  | Error reason -> failed reason
  | exception exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    failed (Store_write_failed (Printexc.to_string exn))
;;

(* Whether a revalidation pass still asks its sources. The first read the
   endpoint does not answer ([Source_endpoint_unanswered]) ends the asking
   for the rest of the pass: every further read goes to the same endpoint
   and would wait out the same read timeout while this store's lock is held,
   at the start of the turn. A fact that is not asked ends exactly where a
   fact whose read got no answer ends -- kept, not invalidated, and reported
   unverified. One file that cannot be read ([Source_io_failed]) says nothing
   about the others, so the pass goes on to the next fact. *)
type revalidation_asking =
  | Asking
  | Stopped_after_unanswered_read

type revalidation_step =
  { asking : revalidation_asking
  ; kept_rev : fact list
  ; unverified_rev : string list
  ; invalidated_rev : observed_invalidation list
  ; deferred_paths : Path_set.t
  }

let invalidate step (fact : fact) ~now reason =
  let invalidation = { source_path = fact.source.path; invalidated_at = now; reason } in
  { step with invalidated_rev =
      { invalidation; previous_sha256 = fact.source.sha256 } :: step.invalidated_rev }
;;

let keep_unverified step fact =
  { step with
    kept_rev = fact :: step.kept_rev
  ; unverified_rev = fact.source.path :: step.unverified_rev
  }
;;

let revalidate ?(scope = All_sources) ?clock ~config ~meta ~keepers_dir ~now () =
  let identities = match scope with
    | All_sources -> None
    | Selected_sources sources -> Some (Source_identity_set.of_list sources) in
  let selected fact = match identities with
    | None -> true
    | Some identities -> Source_identity_set.mem fact.source identities in
  if not (valid_timestamp now)
  then
    Error
      "source-bound memory timestamp must be non-negative and in the RFC 3339 range"
  else
    let+ snapshot, (unverified_paths, invalidated_sources) =
      with_commit_notification ?clock ~lock_error:Fun.id
        ~keepers_dir ~keeper_id:meta.Keeper_meta_contract.name (fun ~keepers_dir on_commit ->
      update_locked ~store_error:Fun.id
        ~keepers_dir
        ~keeper_id:meta.Keeper_meta_contract.name
        ~on_commit
        (function
        | None ->
          Ok
            ( Revision.Preserve
                { revision = 1; updated_at = now; trace_id = trace_id meta; facts = []; invalidations = [] }
            , ([], []) )
        | Some previous ->
          let step =
            List.fold_left
              (fun step fact ->
                 if not (selected fact) then
                   { (keep_unverified step fact) with
                     deferred_paths = Path_set.add fact.source.path step.deferred_paths }
                 else match step.asking with
                 | Stopped_after_unanswered_read -> keep_unverified step fact
                 | Asking ->
                   (match read_source ~config ~meta ~source_path:fact.source.path with
                    | Ok content when String.equal (sha256 content) fact.source.sha256 ->
                      { step with kept_rev = fact :: step.kept_rev }
                    | Ok _ ->
                      Log.Keeper.warn
                        "source-bound memory invalidated keeper=%s source=%S reason=source_changed"
                        meta.Keeper_meta_contract.name
                        fact.source.path;
                      invalidate step fact ~now Source_changed
                    (* Not being able to read is not an answer. A file that
                       could not be read this time, or an endpoint that did
                       not answer, keeps the fact as it was last verified;
                       only a source that answered as changed, missing or
                       unusable invalidates it. The recall marks it, so the
                       model can tell it from a re-read fact. *)
                    | Error (Source_io_failed _) -> keep_unverified step fact
                    | Error (Source_endpoint_unanswered _) ->
                      { (keep_unverified step fact) with
                        asking = Stopped_after_unanswered_read
                      }
                    | Error
                        (( Source_path_rejected _
                         | Source_missing
                         | Source_not_a_regular_file
                         | Source_too_large _
                         | Source_over_limit _ ) as failure) ->
                      Log.Keeper.warn
                        "source-bound memory invalidated keeper=%s source=%S reason=source_unavailable detail=%s"
                        meta.Keeper_meta_contract.name
                        fact.source.path
                        (source_read_failure_to_string failure);
                      invalidate step fact ~now Source_unavailable))
              { asking = Asking; kept_rev = []; unverified_rev = []; invalidated_rev = [];
                deferred_paths = Path_set.empty }
              previous.facts
          in
          let unverified = List.rev step.unverified_rev in
          let read_unverified = List.filter
              (fun path -> not (Path_set.mem path step.deferred_paths)) unverified in
          (match step.asking, read_unverified with
           | Asking, [] -> ()
           | Asking, _ :: _ ->
             Log.Keeper.warn
               "source-bound memory kept %d fact(s) unverified keeper=%s: source unreadable"
               (List.length read_unverified)
               meta.Keeper_meta_contract.name
           | Stopped_after_unanswered_read, _ ->
             Log.Keeper.warn
               "source-bound memory kept %d fact(s) unverified keeper=%s: the endpoint did not answer, the rest of the pass was not asked"
               (List.length read_unverified)
               meta.Keeper_meta_contract.name);
          let facts = List.rev step.kept_rev in
          let newly_invalidated = List.rev step.invalidated_rev in
          if newly_invalidated = []
          then Ok (Revision.Preserve previous, (unverified, []))
          else
            let pending = List.map (fun event -> event.invalidation) newly_invalidated in
            let invalidated_paths =
              List.fold_left
                (fun paths invalidation -> Path_set.add invalidation.source_path paths)
                Path_set.empty
                pending
            in
            let retained_invalidations =
              List.filter
                (fun invalidation ->
                   not (Path_set.mem invalidation.source_path invalidated_paths))
                previous.invalidations
            in
            Ok
              ( Revision.Replace (fun revision ->
                  { revision
                  ; updated_at = now
                  ; trace_id = trace_id meta
                  ; facts
                  ; invalidations = retained_invalidations @ pending
                  })
              , (unverified, newly_invalidated) )))
    in
    if snapshot.facts = [] && snapshot.invalidations = []
    then { snapshot = None; facts = []; invalidations = []; invalidated_sources = []; unverified_paths = [] }
    else
      { snapshot = Some snapshot
      ; facts = snapshot.facts
      ; invalidations = snapshot.invalidations
      ; invalidated_sources
      ; unverified_paths
      }
;;

let invalidation_reason_equal a b =
  match a, b with
  | Source_changed, Source_changed -> true
  | Source_unavailable, Source_unavailable -> true
  | Source_changed, Source_unavailable
  | Source_unavailable, Source_changed -> false
;;

let canonical_float_json value =
  Yojson.Safe.to_string (`Float value)
;;

let invalidation_matches (a : invalidation) (b : invalidation) =
  String.equal a.source_path b.source_path
  && invalidation_reason_equal a.reason b.reason
  && String.equal
       (canonical_float_json a.invalidated_at)
       (canonical_float_json b.invalidated_at)
;;

let retire_delivered_invalidations ?clock ~keepers_dir ~keeper_id ~delivered () =
  match delivered with
  | [] -> Ok 0
  | _ :: _ ->
    let+ _snapshot, retired_count =
      with_commit_notification ?clock ~lock_error:Fun.id ~keepers_dir ~keeper_id (fun ~keepers_dir on_commit ->
        update_locked ~store_error:Fun.id
          ~keepers_dir
          ~keeper_id
          ~on_commit
          (function
           | None ->
             Ok
               ( Revision.Preserve
                   { revision = 1; updated_at = 0.0; trace_id = ""; facts = []; invalidations = [] }
               , 0 )
           | Some previous ->
             let remaining_rev, retired_count =
               List.fold_left
                 (fun (kept_rev, retired) inv ->
                    if List.exists (invalidation_matches inv) delivered
                    then kept_rev, retired + 1
                    else inv :: kept_rev, retired)
                 ([], 0)
                 previous.invalidations
             in
             if retired_count = 0
             then Ok (Revision.Preserve previous, 0)
             else
               Ok
                 ( Revision.Replace (fun revision ->
                     { previous with revision; invalidations = List.rev remaining_rev })
                 , retired_count )))
    in
    retired_count
;;
