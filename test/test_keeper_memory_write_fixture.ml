module Runtime = Masc.Keeper_tool_memory_runtime
module Current = Masc.Keeper_memory_os_current
module Render = Masc.Keeper_memory_os_render

let ordinary_facts_for ~keeper_id ~keepers_dir =
  match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
  | Ok None -> Ok []
  | Ok (Some snapshot) -> Ok snapshot.Current.facts
  | Error message -> Error message
;;

external unsetenv : string -> unit = "masc_test_unsetenv"

let make_args ~title ~content =
  `Assoc [ "title", `String title; "content", `String content ]
;;

let make_source_args ~title ~content ~source_path =
  `Assoc
    [ "title", `String title
    ; "content", `String content
    ; "source_path", `String source_path
    ]
;;

let make_retract_args ~memory_id ~reason =
  `Assoc [ "memory_id", `String memory_id; "reason", `String reason ]
;;

let memory_id digit = "sha256:" ^ String.make 64 digit

(* [lstat], not [Sys.is_directory]: a symlink to a directory outside the
   temporary tree is removed as a link, never followed into. *)
let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path
    |> Array.iter (fun name -> remove_tree (Filename.concat path name));
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK; _ } ->
    Unix.unlink path
;;

let with_temp_dir f =
  let dir = Filename.temp_file "keeper-memory-write-" ".tmp" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> remove_tree dir) (fun () -> f dir)
;;

let with_env name value f =
  let previous = Sys.getenv_opt name in
  Unix.putenv name value;
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      (match previous with
       | Some old -> Unix.putenv name old
       | None -> unsetenv name);
      Config_dir_resolver.reset ())
    f
;;

let make_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String name
        ; "trace_id", `String ("trace-" ^ name)
        ])
  with
  | Error error -> Alcotest.fail ("meta fixture failed: " ^ error)
  | Ok meta ->
    let usage = { meta.runtime.usage with total_turns = 7 } in
    { meta with runtime = { meta.runtime with usage } }
;;

(* The Memory tools write through the Keeper's Memory writer, so every case
   runs in an Eio loop and a Keeper gets its writer before its first tool
   call. *)
let tool_case name speed body =
  Alcotest.test_case name speed (Masc_test_deps.Memory_tool_case.run body)
;;

let empty_ctx () = Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:""

let write_tool ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) ~args =
  Masc_test_deps.Memory_tool_case.writer ~config meta.name;
  Runtime.keeper_memory_write_with_outcome ~config ~meta ~args
;;

let retract_tool ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) ~args =
  Masc_test_deps.Memory_tool_case.writer ~config meta.name;
  Runtime.keeper_memory_retract_with_outcome ~config ~meta ~args
;;

let json_field key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some value -> value
     | None -> Alcotest.failf "missing JSON field: %s" key)
  | _ -> Alcotest.fail "expected JSON object"
;;

let string_field key json =
  match json_field key json with
  | `String value -> value
  | _ -> Alcotest.failf "expected string field: %s" key
;;

let int_field key json =
  match json_field key json with
  | `Int value -> value
  | _ -> Alcotest.failf "expected int field: %s" key
;;

let match_texts json =
  match json_field "matches" json with
  | `List matches ->
    List.map
      (function
        | `Assoc _ as match_json -> string_field "text" match_json
        | _ -> Alcotest.fail "expected a match object")
      matches
  | _ -> Alcotest.fail "expected matches array"
;;

let check_current_search_selection
    ?(source_unverified = 0)
    ?(source_changed = 0)
    ~eligible
    ~offset
    ~reasons
    response
  =
  let expected =
    `Assoc
      [ "eligible_matches", `Int eligible
      ; "page_offset", `Int offset
      ; "source_unverified", `Int source_unverified
      ; "source_changed", `Int source_changed
      ; "duplicate_matches_removed", `Int 0
      ; "match_reasons", `List (List.map (fun reason -> `String reason) reasons)
      ]
  in
  let actual = json_field "selection_evidence" response in
  if not (Yojson.Safe.equal expected actual)
  then Alcotest.failf "selection evidence: expected %s, got %s"
    (Yojson.Safe.to_string expected) (Yojson.Safe.to_string actual)
;;

let check_no_search_selection response =
  match response with
  | `Assoc fields ->
    Alcotest.(check bool) "scope without current search evidence omits the field" false
      (List.mem_assoc "selection_evidence" fields)
  | _ -> Alcotest.fail "memory search result must be an object"
;;

let contains ~needle haystack =
  let needle_length = String.length needle in
  let haystack_length = String.length haystack in
  let rec loop index =
    if index + needle_length > haystack_length
    then false
    else if String.sub haystack index needle_length = needle
    then true
    else loop (index + 1)
  in
  needle_length = 0 || loop 0
;;

let fact claim : Masc.Keeper_memory_os_types.fact =
  let now = Time_compat.now () in
  Masc.Keeper_memory_os_types.observed ~claim
    ~category:Masc.Keeper_memory_os_types.Fact ~now
    ~origin:{ kind = Masc.Keeper_memory_os_types.Authored; trace_id = "" }
;;

let current_facts ~keepers_dir ~keeper_id =
  match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
  | Ok None -> []
  | Ok (Some snapshot) -> snapshot.facts
  | Error detail -> Alcotest.fail detail
;;

let write_current_snapshot ~keepers_dir ~keeper_id ~revision ~now ~source ~facts () =
  Fs_compat.mkdir_p keepers_dir;
  let snapshot : Current.t =
    { revision
    ; updated_at = now
    ; source
    ; facts
    ; change = { added = facts; removed = []; retained = 0; invalidated = [] }
    }
  in
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  match Fs_compat.save_file_atomic path (Yojson.Safe.to_string (Current.to_json snapshot)) with
  | Ok () -> snapshot
  | Error detail -> Alcotest.fail detail
;;

let replace_current_facts ?expected_revision ~keepers_dir ~keeper_id facts =
  let current_rev =
    match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
    | Ok None -> 0
    | Ok (Some snap) -> snap.revision
    | Error detail -> Alcotest.fail detail
  in
  (match expected_revision with
   | Some expected when expected <> current_rev ->
     Alcotest.failf "expected revision %d, found %d" expected current_rev
   | Some _ | None -> ());
  ignore
    (write_current_snapshot
       ~keepers_dir
       ~keeper_id
       ~revision:(current_rev + 1)
       ~now:(Time_compat.now ())
       ~source:{ Current.kind = Current.Librarian; trace_id = "seed" }
       ~facts
       ())
;;

let seed_current ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) claim =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Masc.Workspace.base_path in
  let value = fact claim in
  let existing = current_facts ~keepers_dir ~keeper_id:meta.name in
  let id = Masc.Keeper_memory_os_types.memory_id value in
  let facts =
    if List.exists (fun f -> String.equal (Masc.Keeper_memory_os_types.memory_id f) id) existing
    then existing
    else existing @ [ value ]
  in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name facts;
  id
;;

(* --- The failure class names which side failed ------------------------ *)

let failure_class_of (execution : Masc.Keeper_tool_execution.t) =
  match execution.Masc.Keeper_tool_execution.disposition with
  | Tool_result.Failed class_ -> Some class_
  | Tool_result.Completed () | Tool_result.Deferred () -> None
;;

let check_failure_class label expected execution =
  Alcotest.(check (option string))
    label
    (Some (Tool_result.tool_failure_class_to_string expected))
    (Option.map Tool_result.tool_failure_class_to_string (failure_class_of execution))
;;

(* A Keeper's write that supersedes [old] with [claim]. The commit log keeps
   the fact that left and names the claim that took its place, which is what
   source=absorbed reads. *)
let supersede_tool ~config ~meta ~old claim =
  let response =
    (write_tool ~config ~meta
       ~args:(`Assoc [ "content", `String claim; "supersedes", `String old ]))
      .Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  if json_field "ok" response <> `Bool true
  then Alcotest.failf "the superseding write was refused: %s" (Yojson.Safe.to_string response)
;;

module Events = Masc.Keeper_memory_os_events

let events_for ~keepers_dir ~keeper_id =
  match Events.read ~keepers_dir ~keeper_id with
  | Error error -> Alcotest.fail (Events.file_read_error_to_string error)
  | Ok rows ->
    List.map (fun (index, row) ->
      match row with
      | Ok event -> event
      | Error error ->
        Alcotest.failf
          "events line %d unreadable: %s"
          index
          (Events.read_error_to_string error)) rows
;;

let personal_memory_fixture_basis () =
  let module Types = Masc.Keeper_memory_os_types in
  let scope_json =
    `Assoc
      [ "account", `Assoc
          [ "kind", `String "discord_user"; "version", `Int 1
          ; "user_id", `String "900000000000000001" ]
      ; "destination", `Assoc
          [ "kind", `String "discord"; "channel_id", `String "900000000000000002"
          ; "guild_id", `String "900000000000000003" ] ]
  in
  let scope =
    match Masc.Connector_memory_scope.of_json scope_json with
    | Ok scope -> scope
    | Error error -> Alcotest.fail error
  in
  match Types.personal_observation ~scope ~message_ids:[ "900000000000000004" ] with
  | Some personal -> Types.Observed (Types.Personal personal)
  | None -> Alcotest.fail "could not create a personal observation"
;;

let with_molt_observer f =
  let signals = ref [] in
  Render.set_molt_receiver
    (Some
       { unavailable = (fun _ ~keeper_id:_ -> None)
       ; request =
           (fun _ ~keeper_id budget ->
             signals := (keeper_id, budget) :: !signals;
             true)
       });
  Fun.protect
    ~finally:(fun () -> Render.set_molt_receiver None)
    (fun () -> f signals)
;;
