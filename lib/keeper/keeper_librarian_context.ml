type source = { reference : string; content : Yojson.Safe.t }
type completeness = Current | Needs_reconsideration
type pocket = { id : string; merge_contexts : string list; sources : string list; context : string; next_steps : string list; completeness : completeness }
type snapshot = { generation : string; revision : int; execution_basis : string option; sources : source list; pockets : pocket list }
type version = string * int
type retract_sources_error =
  | Retract_sources_empty
  | Retract_source_reference_empty of { index : int }
  | Retract_source_reference_duplicate of string
  | Retract_snapshot_not_found
  | Retract_snapshot_sha256_invalid
  | Retract_snapshot_conflict of
      { expected_version : version
      ; observed_version : version option
      ; expected_snapshot_sha256 : string
      ; observed_snapshot_sha256 : string option
      }
  | Retract_source_not_found of string
  | Retract_sources_persistence_failed of string
type input = { sources : source list; previous : snapshot option; unavailable : string list; withheld : string list; execution_basis : string option }
let version (s : snapshot) = s.generation, s.revision
let empty = { sources = []; previous = None; unavailable = []; withheld = []; execution_basis = None }
open Result.Syntax
(* A source can leave an existing context while another source continues that
   context through an explicit merge. Source-only IDs would then assign the
   old context's identity to the new group as well. Bind new identities to the
   observed snapshot version; select and the CAS-protected commit agree, while
   explicit merge targets keep their existing identity. *)
let fresh_id ?previous_version sources =
  let previous = match previous_version with
    | None -> `Null
    | Some (generation, revision) -> `List [`String generation; `Int revision] in
  "context-" ^ Agent_core_sha256.hex (Yojson.Safe.to_string (`Assoc
    ["previous_version", previous;
     "sources", Json_encode.string_list (List.sort String.compare sources)]))
let event_reference_prefix = "event:"
let source_of_event (selection : Keeper_event_queue_state.pending_selection) =
  { reference = Printf.sprintf "%s%s:%Ld" event_reference_prefix (Keeper_event_queue_state.source_snapshot_ref selection.source) selection.admitted_revision
  ; content = Keeper_event_queue.stimulus_to_yojson selection.source }
(* The reading half of [source_of_event]. The reference says which kind of
   source this is, and an event source holds the stimulus it was made from. *)
let stimulus_of_source (source : source) =
  if String.starts_with ~prefix:event_reference_prefix source.reference
  then Some (Keeper_event_queue.stimulus_of_yojson source.content)
  else None
let source_of_chat (operation : Keeper_chat_operation.t) =
  { reference = Printf.sprintf "chat:%s:%s" (Keeper_chat_operation.Operation_id.to_string operation.operation_id) operation.execution_digest
  ; content = Keeper_chat_operation.to_json operation }
(* Retain the exact source for replay and snapshot comparison. A model or
   reader only needs the channel coordinates stored within that source. *)
let public_source (s : source) =
  let project = Keeper_continuation_channel.public_yojson_at in
  let content =
    if String.starts_with ~prefix:event_reference_prefix s.reference then
      Keeper_event_queue_public.project_at [] s.content
    else project ["source"; "continuation_channel"] s.content
  in
  {s with content}
let completeness_json = function Current -> `String "current" | Needs_reconsideration -> `String "needs_reconsideration"
let pockets_to_json pockets = `List (List.map (fun (p : pocket) -> `Assoc
  ["merge_contexts", Json_encode.string_list p.merge_contexts; "sources", Json_encode.string_list p.sources; "context", `String p.context; "next_steps", Json_encode.string_list p.next_steps]) pockets)
let stored_pockets_json pockets = `List (List.map (fun (p : pocket) -> `Assoc
  ["id", `String p.id; "sources", Json_encode.string_list p.sources; "context", `String p.context;
   "next_steps", Json_encode.string_list p.next_steps; "completeness", completeness_json p.completeness]) pockets)
let source_json (s : source) = `Assoc ["reference", `String s.reference; "content", s.content]
let snapshot_json (s : snapshot) = `Assoc
  ["generation", `String s.generation; "revision", `Int s.revision; "execution_basis", Json_encode.string_opt s.execution_basis;
   "sources", `List (List.map source_json s.sources); "pockets", stored_pockets_json s.pockets]
let public_snapshot_json (s : snapshot) =
  snapshot_json {s with sources = List.map public_source s.sources}
let snapshot_bytes snapshot = Yojson.Safe.to_string (snapshot_json snapshot) ^ "\n"
let snapshot_sha256 snapshot = Agent_core_sha256.hex (snapshot_bytes snapshot)
let closed_object = Json_decode_fields.object_fields ~context:"working context"
let field key fields = List.assoc key fields
let nonempty = function
  | `String value when String.trim value <> "" -> Ok value
  | _ -> Error "working context requires nonempty text"
let optional_text = function `Null -> Ok None | json -> Result.map Option.some (nonempty json)
let list f = function `List xs -> Masc_result_list.map f xs | _ -> Error "working context requires an array"
let unique xs = List.length xs = List.length (List.sort_uniq String.compare xs)
let validate_partition ~sources pockets =
  let expected = List.map (fun (s : source) -> s.reference) sources in
  let actual = List.concat_map (fun (p : pocket) -> p.sources) pockets in
  if not (unique expected) then Error "working context source references must be unique"
  else if List.sort String.compare actual <> List.sort String.compare expected then Error "working context must account for every source exactly once"
  else if not (unique (List.map (fun (p : pocket) -> p.id) pockets)) then Error "duplicate working context identity"
  else Ok pockets
let pockets_of_json ~sources json =
  let* pockets = list (fun json ->
    let* fields = closed_object ~required:["merge_contexts"; "sources"; "context"; "next_steps"] json in
    let* references = list nonempty (field "sources" fields) in
    let* merge_contexts = list nonempty (field "merge_contexts" fields) in
    let* context = nonempty (field "context" fields) in
    let* next_steps = list nonempty (field "next_steps" fields) in
    if references = [] then Error "working context has no source"
    else Ok {id = fresh_id references; merge_contexts; sources = references; context; next_steps; completeness = Current}) json in
  let targets = List.concat_map (fun (p : pocket) -> p.merge_contexts) pockets in
  if not (unique targets) then Error "a prior context may be merged only once"
  else validate_partition ~sources pockets
let select (input : input) json =
  let aliases = List.mapi (fun i (s : source) -> Printf.sprintf "s%d" (i + 1), s.reference) input.sources in
  let candidates = match input.previous with None -> [] | Some snapshot -> snapshot.pockets in
  let context_aliases = List.mapi (fun i (p : pocket) -> Printf.sprintf "c%d" (i + 1), p.id) candidates in
  let sources = List.map (fun (reference, _) -> {reference; content = `Null}) aliases in
  let* pockets = pockets_of_json ~sources json in
  let* pockets = Masc_result_list.map (fun (p : pocket) ->
    let* merge_contexts = Masc_result_list.map (fun alias -> match List.assoc_opt alias context_aliases with
      | Some id -> Ok id | None -> Error "unknown prior context merge target") p.merge_contexts in
    let references = List.map (fun alias -> List.assoc alias aliases) p.sources in
    let id = match merge_contexts with
      | [] -> fresh_id ?previous_version:(Option.map version input.previous) references
      | first :: _ -> first in
    Ok {p with id; merge_contexts; sources = references}) pockets in
  validate_partition ~sources:input.sources pockets
let prompt_json (input : input) =
  let sources = List.mapi (fun i (s : source) -> `Assoc
    ["reference", `String (Printf.sprintf "s%d" (i + 1)); "content", (public_source s).content]) input.sources in
  let previous = match input.previous, input.sources with
    | None, _ | Some _, [] -> `Null
    | Some snapshot, _ :: _ ->
      (* Compact prior contexts, even when no old source is selected. Merge
         targets preserve the old source IDs at commit; the model need not
         repeat a growing history merely to continue the same situation. *)
      `List (List.mapi (fun i (p : pocket) -> `Assoc
        ["context_id", `String (Printf.sprintf "c%d" (i + 1)); "context", `String p.context;
         "source_count", `Int (List.length p.sources); "next_steps", Json_encode.string_list p.next_steps;
         "completeness", completeness_json p.completeness]) snapshot.pockets)
  in `Assoc ["sources", `List sources; "previous", previous; "unavailable", Json_encode.string_list input.unavailable]
let filename_suffix = ".working-context.json"
let path ~keepers_dir ~keeper_id = Filename.concat keepers_dir (keeper_id ^ filename_suffix)
let decode json =
  let* fields = closed_object ~required:["generation"; "revision"; "execution_basis"; "sources"; "pockets"] json in
  let* generation = nonempty (field "generation" fields) in
  let* revision = match field "revision" fields with `Int n when n > 0 -> Ok n | _ -> Error "invalid working context revision" in
  let* execution_basis = optional_text (field "execution_basis" fields) in
  let* sources = list (fun json ->
    let* fields = closed_object ~required:["reference"; "content"] json in
    let* reference = nonempty (field "reference" fields) in Ok {reference; content = field "content" fields}) (field "sources" fields) in
  let* pockets = list (fun json ->
    let* fields = closed_object ~required:["id"; "sources"; "context"; "next_steps"; "completeness"] json in
    let* id = nonempty (field "id" fields) in
    let* sources = list nonempty (field "sources" fields) in
    let* context = nonempty (field "context" fields) in
    let* next_steps = list nonempty (field "next_steps" fields) in
    let* completeness = match field "completeness" fields with
      | `String "current" -> Ok Current
      | `String "needs_reconsideration" when next_steps = [] -> Ok Needs_reconsideration
      | _ -> Error "invalid working context completeness" in
    if sources = [] then Error "stored context has no sources" else
    Ok {id; merge_contexts = []; sources; context; next_steps; completeness}) (field "pockets" fields) in
  let* pockets = validate_partition ~sources pockets in
  Ok {generation; revision; execution_basis; sources; pockets}
type load_error = Unavailable of string | Invalid of {hash : string; detail : string}
let load_with_content file =
  try
    let bytes = In_channel.with_open_bin file In_channel.input_all in
    let decoded = try decode (Yojson.Safe.from_string bytes) with Yojson.Json_error detail -> Error detail in
    match decoded with Ok snapshot -> Ok (Some (snapshot, bytes))
      | Error detail -> Error (Invalid {hash = Agent_core_sha256.hex bytes; detail})
  with
  | Sys_error detail ->
    (try match Unix.lstat file with
       | _ -> Error (Unavailable detail)
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
     with Unix.Unix_error (error, operation, _) -> Error (Unavailable (operation ^ ": " ^ Unix.error_message error)))
let load file = load_with_content file |> Result.map (Option.map fst)
let load_with_snapshot_sha256 file =
  load_with_content file
  |> Result.map
       (Option.map (fun (snapshot, bytes) -> snapshot, Agent_core_sha256.hex bytes))
let describe_error = function Unavailable detail -> detail | Invalid {detail; _} -> "invalid working context: " ^ detail
let read ~keepers_dir ~keeper_id = load (path ~keepers_dir ~keeper_id) |> Result.map_error describe_error
(* Bytes that do not decode are no committed snapshot: [read_for_update]
   quarantines them and rebuilds from the original inputs. *)
let read_committed_file file =
  match load file with
  | Ok snapshot -> Ok snapshot
  | Error (Invalid _) -> Ok None
  | Error (Unavailable detail) -> Error detail
let read_with_snapshot_sha256 ~keepers_dir ~keeper_id =
  load_with_snapshot_sha256 (path ~keepers_dir ~keeper_id)
  |> Result.map_error describe_error
let read_for_update ~keepers_dir ~keeper_id =
  let file = path ~keepers_dir ~keeper_id in
  File_lock_eio.with_lock file (fun () ->
    match load file with
    | Ok snapshot -> Ok snapshot
    | Error (Unavailable detail) -> Error detail
    | Error (Invalid {hash; detail}) ->
      let quarantine = file ^ ".invalid-" ^ hash in
      (try Unix.rename file quarantine;
         Log.Keeper.warn ~keeper_name:keeper_id "invalid derived context quarantined; rebuilding from original inputs: %s" detail;
         Ok None
       with Unix.Unix_error (error, operation, _) -> Error (operation ^ ": " ^ Unix.error_message error)))

let retain_untouched_pockets ~excluded_ids ~same_progress ~retain_reference pockets =
  List.filter_map (fun (p : pocket) ->
    if List.mem p.id excluded_ids then None else
    let remaining = List.filter retain_reference p.sources in
    match remaining with
    | [] -> None
    | _ :: _ when remaining = p.sources ->
      Some (if same_progress then p else {p with next_steps = []})
    | _ :: _ ->
      Some
        { p with
          sources = remaining
        ; next_steps = []
        ; completeness = Needs_reconsideration
        }) pockets

(* A record the decoder rejects is never shown, so the commit that removes it
   is where its failure is reported. *)
let report_removed_undecodable ~keeper_id ~previous ~(kept : source list) =
  let kept = Set_util.StringSet.of_list (List.map (fun (s : source) -> s.reference) kept) in
  List.iter (fun (s : source) ->
    if not (Set_util.StringSet.mem s.reference kept) then
      match stimulus_of_source s with
      | Some (Error detail) ->
        Log.Keeper.warn ~keeper_name:keeper_id
          "working context removed an event record that no longer decodes: reference=%s error=%s"
          s.reference detail
      | Some (Ok _) | None -> ()) previous

let commit_with ~store ?observed_sources ?execution_basis ~keepers_dir ~keeper_id ~expected_version ~sources pockets =
  let file = path ~keepers_dir ~keeper_id in
  File_lock_eio.with_lock file (fun () ->
    let* current = read ~keepers_dir ~keeper_id in
    if Option.map version current <> expected_version then Error "working context version changed"
    else
      let* () = if List.for_all (fun (p : pocket) -> p.completeness = Current) pockets then Ok ()
        else Error "only reconsidered model pockets can replace source context" in
      let* _ = pockets_of_json ~sources (pockets_to_json pockets) in
      let previous = match current with None -> [] | Some s -> s.pockets in
      let targets = List.concat_map (fun (p : pocket) -> p.merge_contexts) pockets in
      let* () = if List.for_all (fun id -> List.exists (fun (p : pocket) -> p.id = id) previous) targets
        then Ok () else Error "merge target no longer exists" in
      let live reference = match observed_sources with None -> true
        | Some observed -> List.exists (fun (s : source) -> s.reference = reference) observed in
      let selected_refs = List.map (fun (s : source) -> s.reference) sources in
      let merged = List.map (fun (p : pocket) ->
        let inherited = List.filter (fun reference -> live reference && not (List.mem reference selected_refs))
          (List.concat_map (fun (old : pocket) -> if List.mem old.id p.merge_contexts then old.sources else []) previous) in
        let id = match p.merge_contexts with
          | [] -> fresh_id ?previous_version:(Option.map version current) p.sources
          | first :: _ -> first in
        {p with id; merge_contexts = []; sources = p.sources @ inherited}) pockets in
      let same_progress = match current, execution_basis with
        | Some old, Some basis -> old.execution_basis = Some basis
        | None, _ | Some _, None -> false in
      let untouched =
        retain_untouched_pockets
          ~excluded_ids:targets
          ~same_progress
          ~retain_reference:(fun reference ->
            not (List.mem reference selected_refs) && live reference)
          previous
      in
      let pockets = merged @ untouched in
      let all_refs = List.concat_map (fun (p : pocket) -> p.sources) pockets in
      let inherited_sources = match current with None -> [] | Some old ->
        List.filter (fun (s : source) -> List.mem s.reference all_refs && not (List.mem s.reference selected_refs)) old.sources in
      let sources = sources @ inherited_sources in
      let* pockets = validate_partition ~sources pockets in
      let generation, revision = match current with
        | None -> Random_id.uuid_v7 (), 1
        | Some old -> old.generation, old.revision + 1 in
      let snapshot = {generation; revision; execution_basis; sources; pockets} in
      let bytes = snapshot_bytes snapshot in
      store (fun () ->
        let* () = Fs_compat.save_file_atomic file bytes in
        Option.iter (fun (old : snapshot) ->
          report_removed_undecodable ~keeper_id ~previous:old.sources ~kept:snapshot.sources) current;
        Ok snapshot))

let commit ?observed_sources ?execution_basis ~keepers_dir ~keeper_id ~expected_version ~sources pockets =
  commit_with ~store:(fun write -> write ()) ?observed_sources ?execution_basis
    ~keepers_dir ~keeper_id ~expected_version ~sources pockets

let commit_if ~confirm ?observed_sources ?execution_basis ~keepers_dir ~keeper_id ~expected_version ~sources pockets =
  (* A successor can arrive while acquiring the file or preparing the
     snapshot. The decision belongs next to the write, under that lock. *)
  let store write = if confirm () then Result.map Option.some (write ()) else Ok None in
  commit_with ~store ?observed_sources ?execution_basis
    ~keepers_dir ~keeper_id ~expected_version ~sources pockets

let settle_empty_if ?execution_basis ~keepers_dir ~keeper_id ~expected_version ~confirm_empty () =
  let file = path ~keepers_dir ~keeper_id in
  File_lock_eio.with_lock file (fun () ->
    let* current = read ~keepers_dir ~keeper_id in
    match current with
    | None -> Ok None
    | Some _ when Option.map version current <> expected_version ->
      Error "working context version changed"
    | Some old when old.pockets = [] -> Ok None
    | Some old ->
      if not (confirm_empty ()) then Ok None
      else
        let snapshot =
          { generation = old.generation
          ; revision = old.revision + 1
          ; execution_basis
          ; sources = []
          ; pockets = []
          }
        in
        let* () = Fs_compat.save_file_atomic file (snapshot_bytes snapshot) in
        report_removed_undecodable ~keeper_id ~previous:old.sources ~kept:[];
        Ok (Some snapshot))

let retract_sources
      ~keepers_dir
      ~keeper_id
      ~expected_version
      ~expected_snapshot_sha256
      ~source_references
  =
  let rec validate index seen = function
    | [] -> Ok seen
    | reference :: rest ->
      if String.equal reference "" || not (String.equal reference (String.trim reference))
      then Error (Retract_source_reference_empty { index })
      else if Set_util.StringSet.mem reference seen
      then Error (Retract_source_reference_duplicate reference)
      else
        validate
          (index + 1)
          (Set_util.StringSet.add reference seen)
          rest
  in
  if not (String_util.is_lowercase_sha256_hex expected_snapshot_sha256)
  then Error Retract_snapshot_sha256_invalid
  else match source_references with
  | [] -> Error Retract_sources_empty
  | _ :: _ ->
    let* removed = validate 0 Set_util.StringSet.empty source_references in
    let file = path ~keepers_dir ~keeper_id in
    File_lock_eio.with_lock file (fun () ->
      let* current =
        load_with_snapshot_sha256 file
        |> Result.map_error (fun detail ->
             Retract_sources_persistence_failed (describe_error detail))
      in
      match current with
      | None -> Error Retract_snapshot_not_found
      | Some (snapshot, observed_snapshot_sha256)
        when
          version snapshot <> expected_version
          || not
               (String.equal
                  observed_snapshot_sha256
                  expected_snapshot_sha256) ->
        Error
          (Retract_snapshot_conflict
             { expected_version
             ; observed_version = Some (version snapshot)
             ; expected_snapshot_sha256
             ; observed_snapshot_sha256 = Some observed_snapshot_sha256
             })
      | Some (snapshot, _) ->
        let* () =
          match
            List.find_opt
              (fun reference ->
                 not
                   (List.exists
                      (fun (source : source) ->
                         String.equal source.reference reference)
                      snapshot.sources))
              source_references
          with
          | None -> Ok ()
          | Some reference -> Error (Retract_source_not_found reference)
        in
        let sources =
          List.filter
            (fun (source : source) ->
               not (Set_util.StringSet.mem source.reference removed))
            snapshot.sources
        in
        let pockets =
          retain_untouched_pockets
            ~excluded_ids:[]
            ~same_progress:true
            ~retain_reference:(fun reference ->
              not (Set_util.StringSet.mem reference removed))
            snapshot.pockets
        in
        let* pockets =
          validate_partition ~sources pockets
          |> Result.map_error (fun detail ->
               Retract_sources_persistence_failed detail)
        in
        let next =
          { snapshot with
            revision = snapshot.revision + 1
          ; sources
          ; pockets
          }
        in
        let* () =
          Fs_compat.save_file_atomic file (snapshot_bytes next)
          |> Result.map_error (fun detail ->
               Retract_sources_persistence_failed detail)
        in
        Ok next)

let render (input : input) =
  match input.previous with
  | None -> Ok None
  | Some snapshot ->
    let progress_current = match snapshot.execution_basis, input.execution_basis with
      | Some observed, Some current -> String.equal observed current
      | None, _ | Some _, None -> false in
    let current_refs = List.map (fun (s : source) -> s.reference) input.sources in
    let pockets = List.map (fun (p : pocket) ->
      let current = progress_current && p.completeness = Current && List.for_all (fun r -> List.mem r current_refs) p.sources in
      `Assoc ["context_id", `String p.id; "source_count", `Int (List.length p.sources);
        "context", `String p.context; "completeness", completeness_json p.completeness;
        "next_steps", (if current then Json_encode.string_list p.next_steps else `Null); "requires_source_revalidation", `Bool (not current)]) snapshot.pockets in
    if pockets = [] then Ok None
    else
      Prompt_registry.render_prompt_template Prompt_names.keeper_context_librarian_working []
      |> Result.map (fun guidance ->
           Some (String.trim guidance ^ "\n" ^ Yojson.Safe.to_string (`List pockets)))
