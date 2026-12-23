(* masc#29077 — masc_keeper_list must say how much of the directory it answered
   with.

   The list is sorted by name and cut at [limit], and the response reported only
   the post-truncation [count]. A caller could not tell a short answer from a
   complete one, so a 129-keeper workspace answering 50 read as "there are 50
   keepers" — and because throwaway benchmark keepers sort first, the ones with
   live channel bindings were the ones that fell off the end.

   These assertions pin [total] (before the cut), [limit] (what was applied) and
   [truncated] on both response shapes, through the public tool dispatch. *)

open Alcotest
open Masc

let with_temp_dir prefix f =
  let path = Filename.temp_dir prefix ".workspace" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree path) (fun () -> f path)
;;

(* keeper_list_row_json resolves the default runtime id per row, which fails
   closed when no runtime is loaded. Minimal catalog, loaded
   once for the executable. *)
let test_runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}
;;

let runtime_initialized = ref false

let ensure_runtime () =
  if not !runtime_initialized
  then (
    let path = Filename.temp_file "keeper-list-truncation-runtime-" ".toml" in
    Fun.protect
      ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
      (fun () ->
        Out_channel.with_open_bin path (fun oc ->
          output_string oc test_runtime_toml);
        match Runtime.init_default ~config_path:path with
        | Ok () -> runtime_initialized := true
        | Error error -> failf "Runtime.init_default failed: %s" error))
;;

let make_meta name =
  let json =
    `Assoc
      [ "name", `String name
      ; "trace_id", `String ("trace-" ^ name)
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error error -> fail ("meta_of_json failed: " ^ error)
;;

(* A keeper is two files. The snapshot holds runtime state; the TOML holds
   what config owns, and since #32078 that includes a sandbox_profile no
   keeper has an effective meta without. A keeper seeded as a snapshot alone
   reads back as Error, and the list publishes keeper_list_error_row_json --
   a row with no phase and no health, which is what the axis cases below saw.

   The directory comes from the resolver rather than being spelled here,
   because where a keeper's TOML lives is its answer. *)
let rec mkdir_p dir =
  if not (Sys.file_exists dir)
  then (
    mkdir_p (Filename.dirname dir);
    if not (Sys.file_exists dir) then Sys.mkdir dir 0o755)
;;

let write_keeper_toml ~base_path name =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  Out_channel.with_open_bin
    (Filename.concat keepers_dir (name ^ ".toml"))
    (fun oc ->
      output_string
        oc
        "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\ninstructions = \"keeper list fixture\"\n")
;;

let seed_keepers config names =
  List.iter
    (fun name ->
      write_keeper_toml ~base_path:config.Workspace.base_path name;
      match Keeper_meta_store.replace_snapshot config (make_meta name) with
      | Ok () -> ()
      | Error error -> failf "replace_snapshot %s failed: %s" name error)
    names
;;

let int_field json key =
  match json |> Yojson.Safe.Util.member key with
  | `Int value -> value
  | other ->
    failf "expected int at %S, got %s" key (Yojson.Safe.to_string other)
;;

let bool_field json key =
  match json |> Yojson.Safe.Util.member key with
  | `Bool value -> value
  | other ->
    failf "expected bool at %S, got %s" key (Yojson.Safe.to_string other)
;;

let string_field json key =
  match json |> Yojson.Safe.Util.member key with
  | `String value -> value
  | other ->
    failf "expected string at %S, got %s" key (Yojson.Safe.to_string other)
;;

let list_length json key =
  match json |> Yojson.Safe.Util.member key with
  | `List items -> List.length items
  | other ->
    failf "expected list at %S, got %s" key (Yojson.Safe.to_string other)
;;

(* Run masc_keeper_list against a workspace seeded with [names], through the
   same dispatch an MCP client and the HTTP route use. *)
let keeper_list ?(before_list = fun _ -> ()) ?after_list ?after_list_with_args
    ?after_list_with_dispatch ~names ~args f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ensure_runtime ();
  with_temp_dir "masc-keeper-list-truncation-" @@ fun base_path ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Keeper_registry.For_testing.clear ();
      Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
      Keeper_runtime.reset_test_state base_path)
    (fun () ->
      seed_keepers config names;
      before_list config;
      Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
      Eio.Switch.run @@ fun sw ->
      let ctx : _ Keeper_types_profile.context =
        { config
        ; agent_name = "test-caller"
        ; sw
        ; clock = Eio.Stdenv.clock env
        ; proc_mgr = Some (Eio.Stdenv.process_mgr env)
        ; net = Some (Eio.Stdenv.net env)
        ; publication_recovery_provider =
            Masc_test_deps.non_runtime_publication_recovery_provider
        }
      in
      let dispatch args = match Keeper_tool_surface.dispatch ctx ~name:"masc_keeper_list" ~args with
        | None -> fail "masc_keeper_list did not dispatch"
        | Some result -> result in
      let read_with_args args =
          let result = dispatch args in
          let body = Tool_result.message result in
          match Yojson.Safe.from_string body with
          | exception Yojson.Json_error error -> failf "masc_keeper_list returned invalid JSON: %s" error
          | json -> json in
      let read () = read_with_args args in
      f (read ());
      Option.iter (fun observe -> observe config read) after_list;
      Option.iter (fun observe -> observe config read_with_args) after_list_with_args;
      Option.iter (fun observe -> observe dispatch) after_list_with_dispatch)
;;

let test_invalid_fresh_tool_argument_is_rejected () =
  keeper_list ~names:[] ~args:(`Assoc [])
    ~after_list_with_dispatch:(fun dispatch ->
      List.iter (fun fields ->
        match dispatch (`Assoc fields) with
        | Tool_result.Failed _ -> ()
        | Tool_result.Completed _ | Tool_result.Deferred _ ->
            fail "invalid freshness argument was accepted")
        [ [ "fresh", `String "true" ]; [ "fresh", `Null ]
        ; [ "fresh", `Bool true; "fresh", `Bool false ] ])
    (fun _ -> ())
;;

let test_fresh_roster_reads_new_names_without_changing_shared_cache () =
  Masc_test_deps.with_process_env "MASC_KEEPER_LIST_CACHE_TTL_S" (Some "3600") @@ fun () ->
  let args fresh = `Assoc [ "detailed", `Bool false; "fresh", `Bool fresh ] in
  keeper_list ~names:[ "alpha" ] ~args:(args false)
    ~after_list_with_args:(fun config read ->
      seed_keepers config [ "beta" ];
      check int "ordinary read still has the cached census" 1
        (int_field (read (args false)) "total");
      let fresh = read (args true) in
      check int "fresh read sees the newly persisted keeper" 2
        (int_field fresh "total");
      check bool "fresh read certifies cache bypass" true
        (Json_util.assoc_member_opt "projection_cache_bypassed" fresh = Some (`Bool true));
      check int "fresh read did not replace the shared cached census" 1
        (int_field (read (args false)) "total");
      seed_keepers config [ "gamma" ];
      check int "another fresh read performs another census" 3
        (int_field (read (args true)) "total"))
    (fun json -> check int "initial census" 1 (int_field json "total"))
;;

let test_fresh_roster_reads_lifecycle_transition () =
  Masc_test_deps.with_process_env "MASC_KEEPER_LIST_CACHE_TTL_S" (Some "3600") @@ fun () ->
  let args fresh = `Assoc [ "detailed", `Bool true; "fresh", `Bool fresh ] in
  let running json =
    match Yojson.Safe.Util.(json |> member "keepers" |> to_list) with
    | [row] -> String.equal Yojson.Safe.Util.(row |> member "phase" |> to_string) "running"
    | _ -> fail "expected one complete Keeper row" in
  keeper_list ~names:[ "alpha" ] ~args:(args false)
    ~before_list:(fun config ->
      ignore (Keeper_registry.register_offline
        ~base_path:config.Workspace.base_path "alpha" (make_meta "alpha")))
    ~after_list_with_args:(fun config read ->
      let events = ref [] in
      let subscriber = "fresh-roster-lifecycle-test" in
      Sse.subscribe_external ~may_read:(fun _ -> true)
        ~id:subscriber ~callback:(fun event ->
          events := event.Sse.ext_payload :: !events) ();
      Fun.protect ~finally:(fun () -> Sse.unsubscribe_external subscriber) (fun () ->
        (match Keeper_registry.dispatch_event ~base_path:config.Workspace.base_path
            "alpha" Keeper_state_machine.Fiber_started with
         | Ok _ -> ()
         | Error error -> fail (Keeper_state_machine.transition_error_to_string error));
        check bool "the lifecycle transition emits the roster change signal" true
          (List.exists (fun event ->
            Yojson.Safe.Util.member "type" event = `String "keeper_composite_changed"
            && Yojson.Safe.Util.member "name" event = `String "alpha") !events);
        check bool "the shared cached row remains offline" false (running (read (args false)));
        check bool "the fresh typed row observes the lifecycle transition" true
          (running (read (args true)))))
    (fun json -> check bool "the registered keeper starts offline" false (running json))
;;

(* A change signal names one Keeper. [name] narrows the roster
   to that Keeper, so the reader replaces one row with the row a whole roster
   read would carry. *)
let named_args ?(detailed = true) name =
  `Assoc [ "detailed", `Bool detailed; "name", `String name ]
;;

let rows json =
  match Yojson.Safe.Util.member "keepers" json with
  | `List rows -> rows
  | other -> failf "expected a keepers list, got %s" (Yojson.Safe.to_string other)
;;

let row_names json =
  List.map (fun row -> Yojson.Safe.Util.(row |> member "name" |> to_string)) (rows json)
;;

let roster_row name json =
  match
    List.find_opt
      (fun row -> Yojson.Safe.Util.member "name" row = `String name)
      (rows json)
  with
  | Some row -> row
  | None -> failf "the roster has no row for %s" name
;;

let test_named_read_answers_the_roster_row () =
  let whole = `Assoc [ "detailed", `Bool true; "fresh", `Bool true ] in
  keeper_list ~names:[ "alpha"; "beta"; "gamma" ] ~args:whole
    ~after_list_with_args:(fun _config read ->
      let named = read (named_args "beta") in
      check (list string) "the named row is the whole roster's row"
        [ Yojson.Safe.to_string (roster_row "beta" (read whole)) ]
        (List.map Yojson.Safe.to_string (rows named));
      check int "total counts the matched name" 1 (int_field named "total");
      check string "the narrowed answer names the Keeper it was asked for" "beta"
        (string_field named "name");
      check bool "a whole roster names no Keeper" true
        (Json_util.assoc_member_opt "name" (read whole) = None);
      check bool "a matched name is not truncated" false (bool_field named "truncated");
      let compact = read (named_args ~detailed:false "beta") in
      check (list string) "the compact shape names only that Keeper" [ "beta" ]
        Yojson.Safe.Util.(compact |> member "keepers" |> to_list |> List.map to_string);
      check int "the compact shape carries its row" 1 (list_length compact "items"))
    (fun json -> check int "whole roster" 3 (int_field json "total"))
;;

let test_named_read_answers_an_error_row () =
  let whole = `Assoc [ "detailed", `Bool true; "fresh", `Bool true ] in
  keeper_list ~names:[ "alpha" ] ~args:whole
    ~before_list:(fun config ->
      (* A snapshot without its TOML has no effective meta. *)
      match Keeper_meta_store.replace_snapshot config (make_meta "broken") with
      | Ok () -> ()
      | Error error -> failf "replace_snapshot broken failed: %s" error)
    ~after_list_with_args:(fun _config read ->
      let named = read (named_args "broken") in
      let row = roster_row "broken" named in
      check bool "the named read carries the error row" true
        (Yojson.Safe.Util.member "effective_meta_error" row <> `Null);
      check string "it is the whole roster's error row"
        (Yojson.Safe.to_string (roster_row "broken" (read whole)))
        (Yojson.Safe.to_string row))
    (fun json -> check int "both names are listed" 2 (int_field json "total"))
;;

let test_named_read_of_an_unlisted_name_has_no_row () =
  keeper_list ~names:[ "alpha" ] ~args:(named_args "nobody")
    (fun json ->
      check int "no row" 0 (list_length json "keepers");
      check int "no matched name" 0 (int_field json "total");
      check bool "nothing was cut" false (bool_field json "truncated"))
;;

let test_named_read_neither_uses_nor_replaces_the_cache () =
  Masc_test_deps.with_process_env "MASC_KEEPER_LIST_CACHE_TTL_S" (Some "3600") @@ fun () ->
  let cached = `Assoc [ "detailed", `Bool true ] in
  keeper_list ~names:[ "alpha" ] ~args:cached
    ~after_list_with_args:(fun config read ->
      seed_keepers config [ "beta" ];
      let named = read (named_args "beta") in
      check (list string) "the named read answers the Keeper the cache predates"
        [ "beta" ] (row_names named);
      check bool "the named read certifies the bypass" true
        (Json_util.assoc_member_opt "projection_cache_bypassed" named = Some (`Bool true));
      check (list string) "the cached roster is still the earlier census"
        [ "alpha" ] (row_names (read cached)))
    (fun json -> check (list string) "initial census" [ "alpha" ] (row_names json))
;;

(* The named arguments build the same cache key as a whole detailed read, so
   a named answer stored there would come back as a complete one-Keeper roster. *)
let test_named_read_does_not_fill_the_cache () =
  Masc_test_deps.with_process_env "MASC_KEEPER_LIST_CACHE_TTL_S" (Some "3600") @@ fun () ->
  keeper_list ~names:[ "alpha"; "beta" ] ~args:(named_args "beta")
    ~after_list_with_args:(fun _config read ->
      let whole = read (`Assoc [ "detailed", `Bool true ]) in
      check (list string) "the first whole read computes the roster"
        [ "alpha"; "beta" ] (row_names whole);
      check bool "the whole read came from the cache path" true
        (Json_util.assoc_member_opt "projection_cache_bypassed" whole = None))
    (fun json -> check (list string) "the named read" [ "beta" ] (row_names json))
;;

let test_named_read_is_not_cut_by_the_limit_window () =
  let args =
    `Assoc [ "detailed", `Bool true; "limit", `Int 2; "name", `String "k07" ]
  in
  keeper_list ~names:(List.init 10 (Printf.sprintf "k%02d")) ~args
    ~after_list_with_args:(fun _config read ->
      check (list string) "an empty window still answers the named row" [ "k07" ]
        (row_names
           (read (`Assoc [ "detailed", `Bool true; "limit", `Int 0; "name", `String "k07" ]))))
    (fun json ->
      check (list string) "a Keeper past the window answers its row" [ "k07" ]
        (row_names json);
      check bool "nothing was cut" false (bool_field json "truncated"))
;;

let test_invalid_name_tool_argument_is_rejected () =
  keeper_list ~names:[ "alpha" ] ~args:(`Assoc [])
    ~after_list_with_dispatch:(fun dispatch ->
      List.iter (fun fields ->
        match dispatch (`Assoc fields) with
        | Tool_result.Failed _ -> ()
        | Tool_result.Completed _ | Tool_result.Deferred _ ->
            failf "invalid name argument was accepted: %s"
              (Yojson.Safe.to_string (`Assoc fields)))
        [ [ "name", `String "" ]; [ "name", `String "  " ]; [ "name", `Int 1 ]
        ; [ "name", `String "a/b" ]; [ "name", `String ".." ]
        ; [ "name", `Null ]; [ "name", `String "alpha"; "name", `String "beta" ] ])
    (fun _ -> ())
;;

(* Ten names, sorted, so a limit of 4 keeps k00..k03 and drops the rest —
   the same "the tail disappears" shape the live workspace hit. *)
let ten_names = List.init 10 (fun i -> Printf.sprintf "k%02d" i)

let test_truncated_reports_the_whole_directory () =
  keeper_list
    ~names:ten_names
    ~args:(`Assoc [ "limit", `Int 4; "detailed", `Bool true ])
    (fun json ->
      check int "total counts every keeper, not the page" 10 (int_field json "total");
      check int "limit is what was applied" 4 (int_field json "limit");
      check bool "truncated" true (bool_field json "truncated");
      check int "count is the page" 4 (int_field json "count");
      check int "rows match count" 4 (list_length json "keepers"))
;;

let test_complete_answer_is_not_marked_truncated () =
  keeper_list
    ~names:ten_names
    ~args:(`Assoc [ "limit", `Int 50; "detailed", `Bool true ])
    (fun json ->
      check int "total" 10 (int_field json "total");
      check bool "not truncated when the limit is not reached" false
        (bool_field json "truncated");
      check int "count" 10 (int_field json "count"))
;;

let test_limit_equal_to_total_is_not_truncated () =
  (* Boundary: cutting at exactly the directory size drops nothing. *)
  keeper_list
    ~names:ten_names
    ~args:(`Assoc [ "limit", `Int 10; "detailed", `Bool true ])
    (fun json ->
      check bool "limit = total is complete" false (bool_field json "truncated");
      check int "count" 10 (int_field json "count"))
;;

let test_name_only_shape_carries_the_same_verdict () =
  (* The non-detailed shape is a different branch and had the same silence. *)
  keeper_list
    ~names:ten_names
    ~args:(`Assoc [ "limit", `Int 3; "detailed", `Bool false ])
    (fun json ->
      check int "total" 10 (int_field json "total");
      check int "limit" 3 (int_field json "limit");
      check bool "truncated" true (bool_field json "truncated");
      check int "names returned" 3 (list_length json "keepers"))
;;

let test_default_limit_is_reported_not_assumed () =
  (* A caller that passes no limit still learns which one applied — the tool
     default is 50, and nothing in the old response said so. *)
  keeper_list
    ~names:ten_names
    ~args:(`Assoc [ "detailed", `Bool true ])
    (fun json ->
      check int "default limit is stated" 50 (int_field json "limit");
      check int "total" 10 (int_field json "total");
      check bool "not truncated" false (bool_field json "truncated"))
;;

(* A list without [detailed] answers which Keepers exist and whether each can
   take work, so its rows carry the six fields that answer that. In the 240
   hours to 2026-11-11 12:11 KST that answer was about 58 KB at the median
   because every row was the whole detail row. A Running, healthy Keeper whose
   every path rests cannot take work until a path releases, and only
   [runtime_path_rest] says so (#52076). *)
let roster_fields = [ "health"; "name"; "paused"; "phase"; "runtime_path_rest"; "status" ]

let field_names row =
  match row with
  | `Assoc fields -> List.sort String.compare (List.map fst fields)
  | other -> failf "expected a row object, got %s" (Yojson.Safe.to_string other)
;;

let items json =
  match Yojson.Safe.Util.member "items" json with
  | `List rows -> rows
  | other -> failf "expected an items list, got %s" (Yojson.Safe.to_string other)
;;

let item_row name json =
  match
    List.find_opt
      (fun row -> Yojson.Safe.Util.member "name" row = `String name)
      (items json)
  with
  | Some row -> row
  | None -> failf "items has no row for %s" name
;;

let test_default_list_carries_roster_rows () =
  List.iter
    (fun args ->
      keeper_list ~names:[ "alpha"; "beta" ] ~args (fun json ->
        check (list string) "keepers lists the names" [ "alpha"; "beta" ]
          Yojson.Safe.Util.(json |> member "keepers" |> to_list |> List.map to_string);
        let rows = items json in
        check int "one row per Keeper" 2 (List.length rows);
        List.iter
          (fun row ->
            check (list string) "a roster row carries the six fields and nothing else"
              roster_fields (field_names row))
          rows))
    [ `Assoc []; `Assoc [ "detailed", `Bool false ] ]
;;

let test_delegate_registration_ends_between_queue_and_roster () =
  keeper_list ~names:[ "alpha" ] ~args:(`Assoc [])
    ~after_list:(fun config _read ->
      let base_path = config.Workspace.base_path in
      let name = "alpha" in
      ignore (Keeper_registry.register_offline ~base_path name (make_meta name));
      let presence =
        Keeper_delegate_targets.presence ~now:(Time_compat.now ()) ~base_path name
      in
      let candidate =
        Keeper_delegate_targets.Available
          { name; presence; queue = { queued_count = 1; oldest_queued_age_s = Some 3 } }
      in
      (* Hold the resolved route fixed so only the registration changes. *)
      let rest = Keeper_turn_driver.Walk_head_serving { runtime_id = "test_provider.test_model" } in
      let roster =
        Keeper_tool_surface_ops.keeper_row_json
          ~request:(Delegate_candidate rest) ~runtime_class:"keeper" config
      in
      let read () = Keeper_delegate_targets.row_to_json ~roster candidate in
      let open Yojson.Safe.Util in
      check string "registered offline still has a reading" "offline"
        (read () |> member "roster" |> member "phase" |> to_string);
      Keeper_registry.For_testing.unregister ~base_path name;
      let row = read () in
      check int "queue sample remains" 1 (row |> member "queued_count" |> to_int);
      check bool "no roster after registration ends" true
        (List.assoc_opt "roster" (to_assoc row) = Some `Null))
    (fun _ -> ())
;;

let test_roster_row_matches_the_detail_row () =
  keeper_list ~names:[ "alpha"; "beta" ] ~args:(`Assoc [])
    ~after_list_with_args:(fun _config read ->
      let detailed = read (`Assoc [ "detailed", `Bool true ]) in
      let roster = read (`Assoc []) in
      List.iter
        (fun name ->
          let detail = roster_row name detailed in
          let short = item_row name roster in
          List.iter
            (fun field ->
              check string
                (Printf.sprintf "%s of %s is the detail row's reading" field name)
                (Yojson.Safe.to_string (Yojson.Safe.Util.member field detail))
                (Yojson.Safe.to_string (Yojson.Safe.Util.member field short)))
            roster_fields)
        [ "alpha"; "beta" ])
    (fun _ -> ())
;;

let test_named_compact_read_keeps_the_whole_row () =
  keeper_list ~names:[ "alpha"; "beta" ] ~args:(`Assoc [])
    ~after_list_with_args:(fun _config read ->
      let named = read (named_args ~detailed:false "beta") in
      match items named with
      | [ row ] ->
        List.iter
          (fun field ->
            check bool
              (Printf.sprintf "the named row carries %s" field)
              true
              (List.mem field (field_names row)))
          [ "next_action"; "last_failure"; "recent_turns"; "runtime_lane_observation" ]
      | rows -> failf "expected one row, got %d" (List.length rows))
    (fun _ -> ())
;;

let test_roster_keeps_the_error_row_of_an_unreadable_keeper () =
  keeper_list ~names:[ "alpha" ] ~args:(`Assoc [])
    ~after_list:(fun config _read ->
      check bool "a delegate comparison omits the diagnostic metadata"
        true (Option.is_none (Keeper_tool_surface_ops.delegate_roster config "broken")))
    ~before_list:(fun config ->
      (* A snapshot without its TOML has no effective meta. *)
      match Keeper_meta_store.replace_snapshot config (make_meta "broken") with
      | Ok () -> ()
      | Error error -> failf "replace_snapshot broken failed: %s" error)
    (fun json ->
      check (list string) "the healthy Keeper's row is a roster row" roster_fields
        (field_names (item_row "alpha" json));
      check bool "the unreadable Keeper's row still says why" true
        (Yojson.Safe.Util.member "effective_meta_error" (item_row "broken" json) <> `Null))
;;

(* A Keeper declared in config that has never started has no metadata and no
   registry entry, so the Keepers screen and the TUI, which read whole rows,
   did not list it (#55725). *)
let write_declaration ~base_path name contents =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  Out_channel.with_open_bin (Filename.concat keepers_dir (name ^ ".toml")) (fun oc ->
    output_string oc contents)
;;

let requirements row =
  match Yojson.Safe.Util.member "preparation_requirements" row with
  | `List codes -> List.map Yojson.Safe.Util.to_string codes
  | other -> failf "expected a requirement list, got %s" (Yojson.Safe.to_string other)
;;

let test_whole_rows_list_a_keeper_declared_but_never_started () =
  keeper_list ~names:[ "alpha" ] ~args:(`Assoc [ "detailed", `Bool true ])
    ~before_list:(fun config ->
      let base_path = config.Workspace.base_path in
      write_declaration ~base_path "imp"
        "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\ninstructions = \"declared only\"\ngroup = \"ops\"\n";
      (* Not TOML: the declaration does not load. *)
      write_declaration ~base_path "zed" "[keeper\n")
    ~after_list_with_args:(fun _config read ->
      (* A named read keeps the whole row even in the compact shape, where the
         rows are [items] and [keepers] holds names. *)
      let named = read (named_args ~detailed:false "imp") in
      check (list string) "a named read answers the declared Keeper" [ "imp" ]
        Yojson.Safe.Util.(named |> member "keepers" |> to_list |> List.map to_string);
      (match items named with
       | [ row ] ->
         check bool "the named row is a declaration row" true
           (Yojson.Safe.Util.member "declaration_only" row = `Bool true)
       | rows -> failf "expected one named row, got %d" (List.length rows));
      let short = read (`Assoc [ "detailed", `Bool false ]) in
      check (list string) "the short roster lists only Keepers with a runtime reading"
        [ "alpha" ]
        Yojson.Safe.Util.(short |> member "keepers" |> to_list |> List.map to_string);
      check int "the short roster counts only them" 1 (int_field short "total"))
    (fun json ->
      check (list string) "whole rows list every Keeper in name order"
        [ "alpha"; "imp"; "zed" ] (row_names json);
      check int "total counts the declarations" 3 (int_field json "total");
      let imp = roster_row "imp" json in
      check bool "a declaration row says it was only declared" true
        (Yojson.Safe.Util.member "declaration_only" imp = `Bool true);
      check string "a declaration row says it has not started" "unbooted"
        (string_field imp "status");
      check bool "a declaration row carries no metadata" true
        (Yojson.Safe.Util.member "meta" imp = `Null);
      check string "a declaration row carries its declared group" "ops"
        (string_field imp "group");
      check bool "the group of a declaration that does not parse is left unread" true
        (Json_util.assoc_member_opt "group" (roster_row "zed" json) = None);
      check (list string) "a loadable declaration still needs its model and sandbox checked"
        [ "runtime_check_required"; "sandbox_check_required" ] (requirements imp);
      check (list string) "a declaration that does not load needs fixing first"
        [ "declaration_invalid"; "runtime_check_required"; "sandbox_check_required" ]
        (requirements (roster_row "zed" json));
      check bool "the runtime Keeper keeps its runtime row" true
        (Yojson.Safe.Util.member "declaration_only" (roster_row "alpha" json) = `Null))
;;

let test_detailed_row_carries_lifecycle_phase () =
  keeper_list
    ~names:[ "alpha" ]
    ~args:(`Assoc [ "detailed", `Bool true ])
    (fun json ->
      match Yojson.Safe.Util.member "keepers" json with
      | `List (row :: _) ->
        check string "unregistered keeper is offline" "offline"
          (string_field row "phase")
      | `List [] -> fail "detailed keeper list returned no rows"
      | other ->
        failf "expected keeper rows, got %s" (Yojson.Safe.to_string other))
;;

(* Four separate readings describe one keeper, and a row that answers all four
   with a single word forces its readers to guess which question the word
   answers. Each axis gets its own field so no reader has to fold or unfold
   anything. *)
let detailed_row f =
  keeper_list
    ~names:[ "alpha" ]
    ~args:(`Assoc [ "detailed", `Bool true ])
    (fun json ->
      match Yojson.Safe.Util.member "keepers" json with
      | `List (row :: _) -> f row
      | `List [] -> fail "detailed keeper list returned no rows"
      | other ->
        failf "expected keeper rows, got %s" (Yojson.Safe.to_string other))
;;

let test_detailed_row_carries_every_axis () =
  detailed_row (fun row ->
    List.iter
      (fun field ->
        check bool
          (Printf.sprintf "row publishes %s" field)
          true
          (Yojson.Safe.Util.member field row <> `Null))
      [ "phase"; "health"; "paused" ])
;;

(* The two vocabularies share "idle" and "offline", so a keeper sitting on a
   shared value proves nothing about which one a field answers with. Only the
   words unique to each side can tell them apart. *)
let health_only_words = [ "healthy"; "failing" ]
let surface_only_words = [ "active"; "busy"; "listening" ]

let test_health_is_a_health_word_not_a_surface_word () =
  (* [status] answers with the surface vocabulary. [health] must answer from
     the keeper_health vocabulary, or the new field is the old fold under a
     new name. *)
  detailed_row (fun row ->
    let health = string_field row "health" in
    check bool
      (Printf.sprintf "health %S is never a surface-only word" health)
      false
      (List.mem health surface_only_words);
    check bool
      (Printf.sprintf "health %S is a keeper_health value" health)
      true
      (List.mem health (health_only_words @ [ "idle"; "offline" ])))
;;

(* What this file cannot show: a keeper seeded here has no keepalive fiber, so
   its health is "offline" and [status] spells it "offline" too - legitimately
   the one value both vocabularies share. Publishing [status] under the
   [health] key passes every assertion above, and did, until the mutation was
   run. The two fields are told apart in test_keeper_surface_status
   ([test_two_readers_of_one_diagnostic_differ_on_healthy]), which feeds one
   diagnostic to both readers and pins that "healthy" survives one and
   becomes "active" in the other. *)

let test_absent_next_action_is_null_not_empty () =
  (* An action the diagnostic did not name is absent, not the empty string:
     "" would read as an action whose name happens to be blank. *)
  detailed_row (fun row ->
    match Yojson.Safe.Util.member "next_action" row with
    | `Null -> ()
    | `String "" -> fail "next_action published an empty string instead of null"
    | `String value ->
      check bool
        (Printf.sprintf "next_action %S is a known action" value)
        true
        (List.mem value [ "recover"; "probe"; "direct_message" ])
    | other ->
      failf "next_action must be a string or null, got %s"
        (Yojson.Safe.to_string other))
;;

(* The same roster drives the TUI's current failure reading. The registry's
   last_error is a separate observation and must not stand in for this one. *)
let timeout_error =
  Agent_core.Error.Api
    (Llm_provider.Retry.Timeout
       { message = "fixture response body stopped"
       ; phase = Some Llm_provider.Http_client.Non_streaming_body
       })
;;

let timeout_reason () =
  let raw_error = Agent_core.Error.to_string timeout_error in
  let terminal = Keeper_turn_terminal.of_failure ~raw_error timeout_error in
  match Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
          ~core_error:timeout_error terminal ~raw_error ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate with
  | Some (Keeper_registry.Provider_runtime_error { detail; _ } as reason) ->
    check string "original typed error detail survives" raw_error detail;
    reason
  | Some _ | None -> fail "API timeout did not produce a runtime failure"
;;

(* This is a wiring test, not another definition of status wording. *)
let timeout_summary () =
  match (Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
      ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)) (timeout_reason ()) with
  | Some surface -> Lazy.force surface.summary
  | None -> fail "runtime failure did not produce a status summary"
;;

let register_failed_keeper config =
  let base_path = config.Workspace.base_path in
  ignore (Keeper_registry.For_testing.register ~base_path "alpha" (make_meta "alpha"));
  Keeper_registry.set_failure_reason ~base_path "alpha" (Some (timeout_reason ()))
;;

let check_roster_failure expected json =
  match Yojson.Safe.Util.member "keepers" json with
  | `List [ row ] ->
    Printf.printf "KEEPER_ROSTER_FIXTURE %s\n%!" (Yojson.Safe.to_string json);
    check (option string) "current failure is explicitly published" expected
      (match Json_util.assoc_member_opt "runtime_blocker_summary" row with
       | Some (`String summary) -> Some summary
       | Some `Null -> None
       | Some other -> failf "invalid summary: %s" (Yojson.Safe.to_string other)
       | None -> fail "roster omitted runtime_blocker_summary");
    check (option string)
      "the timeout blocker carries no replacement signature"
      None
      (match Json_util.assoc_member_opt "runtime_blocker_signature" row with
       | Some (`String value) -> Some value
       | Some `Null -> None
       | Some other -> failf "invalid signature: %s" (Yojson.Safe.to_string other)
       | None -> fail "roster omitted runtime_blocker_signature")
  | other -> failf "expected one Keeper row: %s" (Yojson.Safe.to_string other)
;;

let failure_roster ?before_list ?after_list f =
  keeper_list ?before_list ?after_list ~names:[ "alpha" ]
    ~args:(`Assoc [ "detailed", `Bool true ]) f
;;

let test_receipt_scope () =
  failure_roster ~before_list:register_failed_keeper
    ~after_list:(fun config read ->
      let store = Keeper_types_support.keeper_execution_receipt_store config "alpha" in
      let check_trace fields applicable =
        Dated_jsonl.append store
          (`Assoc (fields @ [ "turn_count", `Int 42; "ended_at", `String "2026-10-20T00:00:00Z"
                          ; "operator_disposition", `String "effect_review_required"
                          ; "operator_disposition_reason", `String "terminal_effect_failed"
                          ; "runtime", `Assoc [ "lane_evidence", `Null ] ]));
        Keeper_tool_surface.For_testing.invalidate_keeper_list_cache ();
        let open Yojson.Safe.Util in
        let row = read () |> member "keepers" |> index 0 in
        check (option string) "current action only applies to the same trace"
          (if applicable then Some "effect_review_required" else None)
          (row |> member "operator_disposition" |> to_string_option);
        check string "a retiring trace cannot stop automatic recovery"
          (if applicable then "blocked" else "retrying")
          (row |> member "attention" |> member "state" |> to_string);
        check string "history always retains the action" "effect_review_required"
          (row |> member "receipt_disposition" |> member "kind" |> to_string)
      in
      let id trace = "trace_id", `String trace in
      check_trace [ id "retired" ] false;
      check_trace [ id "trace-alpha" ] true;
      check_trace [] true;
      check_trace [ "trace_id", `Null ] false;
      check_trace [ id "trace-alpha"; id "trace-alpha" ] false)
    (fun _ -> ())
;;

let check_registered_action reason previous expected_cause expected_action () =
  failure_roster
    ~before_list:(fun config ->
      let base_path = config.Workspace.base_path in
      ignore (Keeper_registry.For_testing.register ~base_path "alpha" (make_meta "alpha"));
      Option.iter
        (fun (kind, cause) ->
          let store = Keeper_types_support.keeper_execution_receipt_store config "alpha" in
          Dated_jsonl.append store
            (`Assoc
               [ "trace_id", `String "prior-trace"
               ; "turn_count", `Int 42
               ; "ended_at", `String "2026-10-20T00:00:00Z"
               ; "operator_disposition", `String kind
               ; "operator_disposition_reason", `String cause
               ; "runtime", `Assoc [ "lane_evidence", `Null ]
               ]))
        previous;
      Keeper_registry.set_failure_reason ~base_path "alpha" (Some reason))
    (fun json ->
      let open Yojson.Safe.Util in
      let row = json |> member "keepers" |> index 0 in
      check string "the live cause" expected_cause
        (row |> member "last_failure" |> member "cause" |> to_string);
      check (pair (option string) (option string)) "the live action"
        (Some (fst expected_action), Some (snd expected_action))
        (row |> member "operator_disposition" |> to_string_option,
         row |> member "operator_disposition_reason" |> to_string_option);
      let recorded = match member "receipt_disposition" row with
        | `Null -> None
        | receipt -> Some (member "kind" receipt |> to_string, member "reason" receipt |> to_string)
      in
      check (option (pair string string)) "the disposition recorded with the lane" previous recorded;
      match previous with
      | None -> check bool "no fabricated lane" true (member "runtime_lane_observation" row = `Null)
      | Some _ ->
        match Keeper_execution_receipt.runtime_lane_observation_of_yojson
                (member "runtime_lane_observation" row) with
        | Some (Runtime_lane_not_observed turn) ->
          check string "the lane still describes its source receipt" "prior-trace"
            turn.receipt_trace_id
        | _ -> fail "lost earlier receipt history")
;;

let current_action_cases =
  let review = "effect_review_required", "terminal_effect_failed" in
  let config = "operator_action_required", "config_invalid" in
  let execution =
    Keeper_registry.Turn_effect_review
      { reason = Terminal_effect_failed; code = "opaque"; runtime_id = None; detail = "fixture" }
  in
  let invalid =
    Keeper_registry.Turn_configuration_error
      { code = "missing_env_var"; field = Some "FIELD"; detail = "fixture" }
  in
  [ test_case "historical receipts retain only historical authority" `Quick test_receipt_scope
  ; test_case "current effect, no receipt" `Quick
      (check_registered_action execution None "effect_review_required" review)
  ; test_case "current effect, earlier retry" `Quick
      (check_registered_action execution (Some ("retry_later", "provider_runtime_error"))
         "effect_review_required" review)
  ; test_case "current effect, earlier setup" `Quick
      (check_registered_action execution (Some config) "effect_review_required" review)
  ; test_case "current setup, earlier effect" `Quick
      (check_registered_action invalid (Some review) "configuration" config)
  ; test_case "current effect, earlier pass" `Quick
      (check_registered_action execution (Some ("pass", "healthy")) "effect_review_required" review)
  ; test_case "current setup, earlier pass" `Quick
      (check_registered_action invalid (Some ("pass", "healthy")) "configuration" config)
  ]
;;

let test_current_failure_without_last_error () =
  failure_roster ~before_list:register_failed_keeper
    (check_roster_failure (Some (timeout_summary ())))
;;

let test_last_error_is_not_the_current_failure () =
  failure_roster
    ~before_list:(fun config ->
      register_failed_keeper config;
      Keeper_registry.set_last_error_entry ~base_path:config.Workspace.base_path
        ~name:"alpha" "older launch failure")
    (check_roster_failure (Some (timeout_summary ())))
;;

let test_success_clears_current_failure_but_retains_last_error () =
  failure_roster
    ~before_list:(fun config ->
      register_failed_keeper config;
      let base_path = config.Workspace.base_path in
      Keeper_registry.set_last_error_entry ~base_path ~name:"alpha" "older launch failure";
      check bool "production success reset commits" true
        (Keeper_turn_failure_streak.reset ~base_path ~keeper_name:"alpha");
      check (option string) "last error remains a distinct observation"
        (Some "older launch failure")
        (Option.bind (Keeper_registry.get ~base_path "alpha")
           (fun entry -> entry.last_error)))
    (check_roster_failure None)
;;

(* A fenced empty assistant turn leads with a human sentence and keeps the
   machine wire as its signature. The roster row is what the TUI reads, so
   both must arrive through the real list tool and the TUI decoder. *)
let fenced_empty_turn_reason () =
  let scope = "openrouter" in
  let fence =
    Keeper_internal_error.Provider_attempt_effect_fenced
      { runtime_id = scope
      ; effect_disposition = Keeper_provider_attempt_effect_core.No_effect_observed
      ; cause =
          Keeper_internal_error.Fenced_masc
            (Keeper_internal_error.Accept_rejected
               { scope
               ; model = None
               ; reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
               ; response_shape = Some Keeper_internal_error.Accept_response_empty
               ; stop_reason = None
               ; reason = "empty assistant turn"
               })
      }
  in
  let err = Keeper_internal_error.core_error_of_masc_internal_error fence in
  let raw_error = Agent_core.Error.to_string err in
  let terminal = Keeper_turn_terminal.of_failure ~raw_error err in
  match Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
          ~core_error:err terminal ~raw_error ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate with
  | Some reason -> reason
  | None -> fail "a fenced empty turn must record a failure reason"
;;

let test_fenced_empty_turn_row_carries_its_signature () =
  let reason = fenced_empty_turn_reason () in
  let summary, signature =
    match (Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
        ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)) reason with
    | Some surface -> Lazy.force surface.summary, Keeper_status_bridge.runtime_blocker_signature surface
    | None -> fail "a fenced empty turn must produce a status surface"
  in
  check bool "the fenced surface has a machine wire to carry" true
    (Option.is_some signature);
  failure_roster
    ~before_list:(fun config ->
      let base_path = config.Workspace.base_path in
      ignore (Keeper_registry.For_testing.register ~base_path "alpha" (make_meta "alpha"));
      Keeper_registry.set_failure_reason ~base_path "alpha" (Some reason))
    (fun json ->
      match Yojson.Safe.Util.member "keepers" json with
      | `List [ row ] ->
        check (option string) "the roster row carries the machine wire" signature
          (match Json_util.assoc_member_opt "runtime_blocker_signature" row with
           | Some (`String value) -> Some value
           | Some `Null -> None
           | Some other -> failf "invalid signature: %s" (Yojson.Safe.to_string other)
           | None -> fail "roster omitted runtime_blocker_signature");
        check (option string) "the roster row carries the human sentence" (Some summary)
          (match Json_util.assoc_member_opt "runtime_blocker_summary" row with
           | Some (`String value) -> Some value
           | Some `Null -> None
           | Some other -> failf "invalid summary: %s" (Yojson.Safe.to_string other)
           | None -> fail "roster omitted runtime_blocker_summary")
      | other -> failf "expected one Keeper row: %s" (Yojson.Safe.to_string other))
;;

let test_equipment_failure_and_repair_bypass_the_roster_cache () =
  let portrait json =
    match Yojson.Safe.Util.(json |> member "keepers" |> to_list) with
    | [row] ->
      (match Keeper_portrait_equipment.reading_of_json (Yojson.Safe.Util.member "portrait" row) with
       | Ok reading -> reading
       | Error detail -> failf "malformed portrait reading: %s" detail)
    | _ -> fail "equipment read hid or malformed the Keeper row" in
  let expected = Keeper_portrait_equipment.Ready (Keeper_portrait_look.equipment_of_name "alpha") in
  Masc_test_deps.with_process_env "MASC_KEEPER_LIST_CACHE_TTL_S" (Some "3600") (fun () ->
    keeper_list ~names:["alpha"] ~args:(`Assoc ["detailed",`Bool true])
      ~after_list:(fun config read ->
        let path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path:config.Workspace.base_path in
        if not (String.starts_with ~prefix:config.base_path path) then fail "policy escaped fixture";
        Out_channel.with_open_bin path (fun oc -> output_string oc "malformed policy");
        let observation = Candle_observe.read ~now:Time_compat.now ~base_path:config.base_path in
        (match Candle_status.observed_view ~now:Time_compat.now ~base_path:config.base_path,
               Candle_observe.equipment observation ~keeper:"alpha" with
         | Error (Candle_status.Disabled reason), Error message ->
           check string "disabled prefix occurs once" ("Candle is disabled: " ^ reason) message
         | _ -> fail "malformed policy did not report Disabled");
        (match portrait (read ()) with
         | Keeper_portrait_equipment.Unavailable reason -> check bool "failure has evidence" true (String.length reason>0)
         | Keeper_portrait_equipment.Ready _ -> fail "cached name gear concealed an unreadable policy");
        Sys.remove path;
        check bool "repair is visible inside the same cached roster" true (portrait (read ()) = expected))
      (fun json -> check bool "Off uses server-selected starting equipment" true (portrait json = expected)))

let test_shared_roster_omits_currency () =
  List.iter (fun detailed ->
    keeper_list ~names:["alpha"; "beta"] ~args:(`Assoc ["detailed", `Bool detailed])
      (fun json ->
        check bool "no shared currency envelope" true (Json_util.assoc_member_opt "candle" json = None);
        let rows = Yojson.Safe.Util.(to_list (member (if detailed then "keepers" else "items") json)) in
        check int "public roster retains both rows" 2 (List.length rows);
        List.iter (fun row ->
          check bool "no other keeper balance" true (Json_util.assoc_member_opt "candle_balance_milli" row = None);
          check bool "no other keeper account revision" true (Json_util.assoc_member_opt "candle_account_revision" row = None)) rows)) [false; true]

(* The cache holds short roster pages. A page that lists one name stands
   for a distinct publication. A label is spelled with spaces; the name it
   becomes has dashes, since a Keeper name has no space. *)
let labelled label : Keeper_roster_row.short_body Keeper_roster_row.page =
  let name = String.map (function ' ' -> '-' | c -> c) label in
  { body = { names = [ Result.get_ok (Keeper_id.Keeper_name.of_string name) ]; short_rows = [] }
  ; total = 1
  ; limit = 1
  ; truncated = false
  }

let label_of (page : Keeper_roster_row.short_body Keeper_roster_row.page) =
  match page.body.names, page.body.short_rows with
  | [ name ], [] -> String.map (function '-' -> ' ' | c -> c) (Keeper_id.Keeper_name.to_string name)
  | ([] | _ :: _ :: _), _ | [ _ ], _ :: _ -> fail "cache fixture lost its label"

let with_empty_roster_cache f =
  Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
  Fun.protect
    ~finally:Keeper_tool_surface.For_testing.reset_keeper_list_cache f

let test_another_list_query_does_not_repeat_completed_work () =
  with_empty_roster_cache (fun () ->
    let read = Keeper_tool_surface.For_testing.cached_keeper_list_data in
    let calls = ref 0 in
    let result = read ~key:"detailed" ~ttl_s:3600. (fun () ->
      incr calls;
      ignore (read ~key:"names" ~ttl_s:3600. (fun () -> (labelled "names")));
      (labelled "detailed")) in
    check int "one roster computation despite another query's publication" 1 !calls;
    check string "the requested result is returned" "detailed"
      (label_of result);
    let cached = read ~key:"names" ~ttl_s:3600.
        (fun () -> fail "the newer cache publication was overwritten") in
    check string "the competing publication is retained" "names"
      (label_of cached);
    let cached_detailed = read ~key:"detailed" ~ttl_s:3600.
        (fun () -> fail "the outer query's publication was lost") in
    check string "both query keys coexist in the same generation" "detailed"
      (label_of cached_detailed))

let test_same_list_query_retains_the_winning_publication () =
  List.iter
    (fun seed_expired ->
      with_empty_roster_cache (fun () ->
        let read = Keeper_tool_surface.For_testing.cached_keeper_list_data in
        if seed_expired then
          ignore (read ~key:"roster" ~ttl_s:0. (fun () -> (labelled "expired")));
        let calls = ref 0 in
        let result = read ~key:"roster" ~ttl_s:3600. (fun () ->
          incr calls;
          ignore (read ~key:"roster" ~ttl_s:3600. (fun () -> (labelled "new roster")));
          (labelled "older roster")) in
        check int "completed roster computation is not repeated" 1 !calls;
        check string "the in-flight read may return its captured roster" "older roster"
          (label_of result);
        let cached = read ~key:"roster" ~ttl_s:3600.
            (fun () -> fail "the winning roster was not retained") in
        check string "a later read retains the winning publication" "new roster"
          (label_of cached)))
    [false; true]

let test_same_list_query_does_not_renew_an_expired_winner () =
  with_empty_roster_cache (fun () ->
    let read = Keeper_tool_surface.For_testing.cached_keeper_list_data in
    ignore (read ~key:"roster" ~ttl_s:3600. (fun () ->
      ignore (read ~key:"roster" ~ttl_s:0. (fun () -> (labelled "expired winner")));
      (labelled "older roster")));
    let current = read ~key:"roster" ~ttl_s:3600. (fun () -> (labelled "current roster")) in
    check string "an older computation cannot extend the winning roster's TTL"
      "current roster" (label_of current))

let test_same_list_query_does_not_restore_a_pruned_winner () =
  with_empty_roster_cache (fun () ->
    let read = Keeper_tool_surface.For_testing.cached_keeper_list_data in
    ignore (read ~key:"roster" ~ttl_s:3600. (fun () ->
      ignore (read ~key:"roster" ~ttl_s:0. (fun () -> (labelled "expired winner")));
      ignore (read ~key:"other" ~ttl_s:3600. (fun () -> (labelled "other query")));
      (labelled "older roster")));
    let current = read ~key:"roster" ~ttl_s:3600. (fun () -> (labelled "current roster")) in
    check string "pruning a winner cannot authorize its older competitor"
      "current roster" (label_of current))

let test_failed_list_query_removes_its_pending_slot () =
  with_empty_roster_cache (fun () ->
    let read = Keeper_tool_surface.For_testing.cached_keeper_list_data in
    let failed = ref false in
    (try ignore (read ~key:"roster" ~ttl_s:3600. (fun () -> failwith "fixture failure"))
     with Failure _ -> failed := true);
    check bool "the computation failure propagates" true !failed;
    check int "failed computation leaves no pending query" 0
      (Keeper_tool_surface.For_testing.keeper_list_cache_entry_count ());
    let current = read ~key:"roster" ~ttl_s:3600. (fun () -> (labelled "current roster")) in
    check string "a later query can publish" "current roster"
      (label_of current))

let test_failed_list_query_preserves_a_completed_winner () =
  with_empty_roster_cache (fun () ->
    let read = Keeper_tool_surface.For_testing.cached_keeper_list_data in
    (try ignore (read ~key:"roster" ~ttl_s:3600. (fun () ->
       ignore (read ~key:"roster" ~ttl_s:3600. (fun () -> (labelled "winning roster")));
       failwith "fixture failure")) with Failure _ -> ());
    let current = read ~key:"roster" ~ttl_s:3600.
        (fun () -> fail "failed competitor removed the winning roster") in
    check string "completed winner survives failed competitor cleanup" "winning roster"
      (label_of current))

let test_expired_list_query_releases_payload_without_evicting_live_queries () =
  with_empty_roster_cache (fun () ->
    let read = Keeper_tool_surface.For_testing.cached_keeper_list_data in
    ignore (read ~key:"detailed" ~ttl_s:3600. (fun () ->
      ignore (read ~key:"expired" ~ttl_s:0. (fun () -> (labelled "expired payload")));
      ignore (read ~key:"names" ~ttl_s:3600. (fun () -> (labelled "names")));
      (labelled "detailed")));
    check int "expired payload is released while both live queries remain" 2
      (Keeper_tool_surface.For_testing.keeper_list_cache_entry_count ());
    List.iter (fun key ->
      let cached = read ~key ~ttl_s:3600.
        (fun () -> fail "releasing an expired query evicted a live query") in
      check string "live query is retained" key (label_of cached))
      ["detailed"; "names"])

let test_explicit_invalidation_repeats_the_obsolete_read () =
  with_empty_roster_cache (fun () ->
    let read = Keeper_tool_surface.For_testing.cached_keeper_list_data in
    let calls = ref 0 in
    let result = read ~key:"detailed" ~ttl_s:3600. (fun () ->
      incr calls;
      if !calls = 1 then (
        Keeper_tool_surface.For_testing.invalidate_keeper_list_cache ();
        ignore (read ~key:"names" ~ttl_s:3600. (fun () -> (labelled "new names")));
        (labelled "obsolete"))
      else (labelled "current")) in
    check int "explicit invalidation forces a fresh computation" 2 !calls;
    check string "obsolete work cannot escape through a competing publication" "current"
      (label_of result);
    let cached = read ~key:"detailed" ~ttl_s:3600.
        (fun () -> fail "the fresh result was not published") in
    check string "fresh result is cached" "current"
      (label_of cached))

(* The actual roster envelope, not a renderer or a row-shaped shortcut, is
   the TUI's boundary. These assertions only inspect typed state. *)
let test_runtime_walk_store_to_tui () =
  let module Receipt = Keeper_execution_receipt in
  let module Evidence = Keeper_runtime_walk_evidence in
  let refused = Agent_core.Error.Api (Llm_provider.Retry.InvalidRequest
    {message="Prompt exceeds max length";reason=Llm_provider.Retry.Unknown_invalid_request}) in
  let limited = Agent_core.Error.Api (Llm_provider.Retry.RateLimited
    {message="fixture quota";retry_after=None}) in
  let failures =
    [ Evidence.observe_failure ~runtime_id:"missing.binding" ~attempt:0
        ~dispatch:Runtime_attempt_dispatch.Rejected_before_dispatch
        (Agent_core.Error.Internal "binding absent")
    ; Evidence.observe_failure ~runtime_id:"repeated.runtime" ~attempt:1
        ~dispatch:Runtime_attempt_dispatch.Dispatched refused
    ; Evidence.observe_failure ~runtime_id:"repeated.runtime" ~attempt:2
        ~dispatch:Runtime_attempt_dispatch.Dispatched limited ] in
  let earlier = {Evidence.failures;terminal=Evidence.observe_terminal ~checked_waits:[]
    ~runtime_id:"repeated.runtime" ~attempt:1 ~held:[] refused} in
  let recovered = {earlier with terminal=Evidence.Terminal_not_observed} in
  let decode json =
    match Yojson.Safe.Util.(json |> member "keepers" |> to_list) with
    | [`Assoc fields as row] ->
      let blocker =
        match Json_util.assoc_member_opt "runtime_blocker_summary" row with
        | Some (`String s) -> Some s
        | Some `Null -> None
        | Some other -> failf "invalid blocker summary: %s" (Yojson.Safe.to_string other)
        | None -> fail "missing runtime_blocker_summary"
      in
      let obs =
        match List.filter (fun (k, _) -> String.equal k "runtime_lane_observation") fields with
        | [_, value] -> Receipt.runtime_lane_observation_of_yojson value
        | [] | _ :: _ :: _ ->
          Some (Receipt.Runtime_lane_unreadable { turn = None; field = "runtime_lane_observation" })
      in
      blocker, obs
    | _ -> fail "runtime walk fixture lost the roster row" in
  let receipt evidence = `Assoc
    ["trace_id",`String "historical-source";"turn_count",`Int 19;
     "ended_at",`String "2026-10-20T00:00:00Z";
     "runtime",`Assoc ["lane_evidence",evidence]] in
  let patch key value = function
    | `Assoc fields -> `Assoc ((key,value)::List.remove_assoc key fields)
    | _ -> fail "fixture patch expected an object" in
  let map_row transform json = match Yojson.Safe.Util.member "keepers" json with
    | `List [row] -> patch "keepers" (`List [transform row]) json
    | _ -> fail "fixture expected one roster row" in
  let check_blocker (blocker, _) = check (option string) "history cannot clear live blocker"
    (Some (timeout_summary ())) blocker in
  let check_source (turn : Receipt.receipt_turn) =
    check string "source trace is not the current roster trace"
      "historical-source" turn.receipt_trace_id;
    check (option int) "source turn survives" (Some 19) turn.receipt_turn_count in
  failure_roster ~before_list:register_failed_keeper
    ~after_list:(fun config read ->
      let store = Keeper_types_support.keeper_execution_receipt_store config "alpha" in
      let refresh () =
        Keeper_tool_surface.For_testing.invalidate_keeper_list_cache ();
        read () in
      List.iter (fun (name,evidence) ->
        Dated_jsonl.append store (receipt evidence);
        let row=decode (refresh ()) in
        check_blocker row;
        match snd row with
        | Some (Receipt.Runtime_lane_not_observed turn) ->
          check string "only null means no capture" "no capture" name;
          check_source turn
        | Some (Receipt.Runtime_lane_observed {turn;evidence=actual}) ->
          check_source turn;
          check string "same typed evidence through store and tool envelope"
            (Yojson.Safe.to_string evidence)
            (Yojson.Safe.to_string (Evidence.to_yojson actual))
        | Some (Receipt.Runtime_lane_unreadable {turn=Some turn;_}) ->
          check string "corrupt stored evidence remains unreadable" "corrupt receipt" name;
          check_source turn
        | None | Some (Receipt.Runtime_lane_unreadable {turn=None;_}) ->
          fail ("wrong historical reading for " ^ name))
        ["no capture",`Null;"empty",Evidence.to_yojson Evidence.empty;
         "earlier",Evidence.to_yojson earlier;"corrupt receipt",`Assoc [];
         "recovered",Evidence.to_yojson recovered];
      let json=refresh () in
      let view=Receipt.runtime_lane_observation_of_receipt_json (receipt (Evidence.to_yojson earlier))
        |> Receipt.runtime_lane_observation_to_yojson in
      let nullable_turn=patch "turn_count" `Null (Yojson.Safe.Util.member "turn" view) in
      let row=decode (map_row (patch "runtime_lane_observation" (patch "turn" nullable_turn view)) json) in
      check_blocker row;
      (match snd row with
       | Some (Receipt.Runtime_lane_observed {turn;_}) ->
         check (option int) "explicit null turn is not missing" None turn.receipt_turn_count
       | None | Some (Receipt.Runtime_lane_not_observed _ | Receipt.Runtime_lane_unreadable _) ->
         fail "explicit null turn invalidated the observation");
      let failure_patch f = match Yojson.Safe.Util.member "evidence" view with
        | `Assoc fields ->
          (match List.assoc "failures" fields with
           | `List (first::rest) -> patch "evidence"
               (`Assoc (("failures",`List (f first::rest))::List.remove_assoc "failures" fields)) view
           | _ -> fail "fixture expected failures")
        | _ -> fail "fixture expected evidence" in
      let add_duplicate_summary = function
        | `Assoc fields -> `Assoc (("summary",`String "duplicate")::fields)
        | _ -> fail "fixture expected a failure" in
      let terminal_patch key value = match Yojson.Safe.Util.member "evidence" view with
        | `Assoc fields -> patch "evidence"
            (`Assoc (("terminal",patch key value (List.assoc "terminal" fields))
              ::List.remove_assoc "terminal" fields)) view
        | _ -> fail "fixture expected evidence" in
      let corrupt =
        ["state",patch "state" (`String "future_state") view,true;
         "extra",(match view with `Assoc fields -> `Assoc (("extra",`Null)::fields) | _ -> fail "object"),true;
         "dispatch",failure_patch (patch "dispatch" (`String "maybe_sent")),true;
         "ordinal",failure_patch (patch "attempt" (`Int (-1))),true;
         "fault",failure_patch (patch "api_candidate_fault" (`Assoc ["kind",`String "future_fault"])),true;
         "summary",failure_patch (patch "summary" (`String "invented overflow")),true;
         "duplicate summary",failure_patch add_duplicate_summary,true;
         "terminal summary",terminal_patch "summary" (`String "wrong terminal"),true;
         "terminal extra",terminal_patch "extra" `Null,true;
         "turn",patch "turn" (`String "bad identity") view,false] in
      List.iter (fun (name,view,has_source) ->
        let row=decode (map_row (patch "runtime_lane_observation" view) json) in
        check_blocker row;
        match snd row with
        | Some (Receipt.Runtime_lane_unreadable {turn;_}) ->
          check bool (name ^ " retains only a valid source") has_source (Option.is_some turn);
          Option.iter check_source turn
        | None | Some (Receipt.Runtime_lane_observed _ | Receipt.Runtime_lane_not_observed _) ->
          fail (name ^ " corruption became usable evidence")) corrupt;
      List.iter (fun transform ->
        let row=decode (map_row transform json) in
        check_blocker row;
        match snd row with
        | Some (Receipt.Runtime_lane_unreadable {turn=None;_}) -> ()
        | None | Some (Receipt.Runtime_lane_observed _ | Receipt.Runtime_lane_not_observed _
          | Receipt.Runtime_lane_unreadable _) -> fail "missing/duplicate observation was accepted")
        [ (function `Assoc fields -> `Assoc (List.remove_assoc "runtime_lane_observation" fields)
            | _ -> fail "row object")
        ; (function `Assoc fields -> `Assoc (("runtime_lane_observation",`Null)::fields)
            | _ -> fail "row object") ];
      Keeper_registry.set_failure_reason ~base_path:config.Workspace.base_path "alpha" None;
      let row=decode (refresh ()) in
      check (option string) "current failure clears independently" None (fst row);
      match snd row with
      | Some (Receipt.Runtime_lane_observed {evidence;_}) ->
        check int "earlier refusals remain after blocker clears" 3 (List.length evidence.failures);
        check bool "successful fallback invents no terminal" true
          (evidence.terminal=Evidence.Terminal_not_observed)
      | None | Some (Receipt.Runtime_lane_not_observed _ | Receipt.Runtime_lane_unreadable _) ->
        fail "clearing current failure discarded history")
    (fun json ->
      let row=decode json in
      check_blocker row;
      check bool "explicit no receipt is distinct from no capture" true
        (snd row=None))

let test_detailed_row_surfaces_declared_group () =
  let write_group_toml ~base_path name group_line =
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    mkdir_p keepers_dir;
    Out_channel.with_open_bin
      (Filename.concat keepers_dir (name ^ ".toml"))
      (fun oc ->
        output_string
          oc
          (Printf.sprintf
             "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\ninstructions = \"keeper list fixture\"\n%s\n"
             group_line))
  in
  keeper_list
    ~names:[ "alpha"; "beta"; "gamma" ]
    ~args:(`Assoc [ "detailed", `Bool true ])
    ~before_list:(fun config ->
      write_group_toml
        ~base_path:config.Workspace.base_path
        "alpha"
        "group = \"platform-eng\"";
      write_group_toml
        ~base_path:config.Workspace.base_path
        "gamma"
        "group = \"   \"")
    (fun json ->
      let group_of name =
        roster_row name json
        |> Yojson.Safe.Util.member "group"
        |> Yojson.Safe.to_string
      in
      check string "declared group is emitted on detailed row" "\"platform-eng\"" (group_of "alpha");
      check string "absent group is emitted as null" "null" (group_of "beta");
      check string "whitespace-only group is emitted as null" "null" (group_of "gamma"))
;;

let () =
  run "keeper_list_truncation"
    [ ( "listing truth"
      , [ test_case "shared roster omits currency" `Quick test_shared_roster_omits_currency
        ; test_case "truncated answer reports the whole directory" `Quick
            test_truncated_reports_the_whole_directory
        ; test_case "complete answer is not marked truncated" `Quick
            test_complete_answer_is_not_marked_truncated
        ; test_case "limit = total is not truncated" `Quick
            test_limit_equal_to_total_is_not_truncated
        ; test_case "name-only shape carries the same verdict" `Quick
            test_name_only_shape_carries_the_same_verdict
        ; test_case "default limit is reported" `Quick
            test_default_limit_is_reported_not_assumed
        ] )
    ; ( "roster rows"
      , [ test_case "a list without detailed carries roster rows" `Quick
            test_default_list_carries_roster_rows
        ; test_case "registration ends between the queue and roster reads" `Quick
            test_delegate_registration_ends_between_queue_and_roster
        ; test_case "a roster row is the detail row's reading" `Quick
            test_roster_row_matches_the_detail_row
        ; test_case "a named compact read keeps the whole row" `Quick
            test_named_compact_read_keeps_the_whole_row
        ; test_case "a roster keeps the error row of an unreadable Keeper" `Quick
            test_roster_keeps_the_error_row_of_an_unreadable_keeper
        ; test_case "whole rows list a Keeper declared but never started" `Quick
            test_whole_rows_list_a_keeper_declared_but_never_started
        ] )
    ; ( "one Keeper"
      , [ test_case "a named read answers the roster's row" `Quick
            test_named_read_answers_the_roster_row
        ; test_case "a named read answers an error row" `Quick
            test_named_read_answers_an_error_row
        ; test_case "an unlisted name has no row" `Quick
            test_named_read_of_an_unlisted_name_has_no_row
        ; test_case "a named read neither uses nor replaces the cache" `Quick
            test_named_read_neither_uses_nor_replaces_the_cache
        ; test_case "a named read does not fill the cache" `Quick
            test_named_read_does_not_fill_the_cache
        ; test_case "a named read is not cut by the limit window" `Quick
            test_named_read_is_not_cut_by_the_limit_window
        ; test_case "invalid name arguments are refused" `Quick
            test_invalid_name_tool_argument_is_rejected
        ] )
    ; ( "one axis per field"
      , [ test_case "row publishes phase, health and paused" `Quick
            test_detailed_row_carries_every_axis
        ; test_case "equipment failure and repair bypass metadata cache" `Quick test_equipment_failure_and_repair_bypass_the_roster_cache
        ; test_case "health uses the health vocabulary" `Quick
            test_health_is_a_health_word_not_a_surface_word
        ; test_case "an unnamed next action is null" `Quick
            test_absent_next_action_is_null_not_empty
        ; test_case "detailed row surfaces declared keeper group" `Quick
            test_detailed_row_surfaces_declared_group
        ] )
    ; "current action", current_action_cases
    ; ( "current failure"
      , [ test_case "runtime walk store to typed TUI boundary" `Quick test_runtime_walk_store_to_tui
        ; test_case "timeout without last_error" `Quick test_current_failure_without_last_error
        ; test_case "last_error is separate" `Quick test_last_error_is_not_the_current_failure
        ; test_case "success clears current failure" `Quick test_success_clears_current_failure_but_retains_last_error
        ; test_case "fenced empty turn row carries its signature" `Quick
            test_fenced_empty_turn_row_carries_its_signature
        ] )
    ; ( "cache publication"
      , [ test_case "fresh roster reads bypass the shared cache" `Quick
            test_fresh_roster_reads_new_names_without_changing_shared_cache
        ; test_case "fresh roster reads see lifecycle transitions" `Quick
            test_fresh_roster_reads_lifecycle_transition
        ; test_case "invalid freshness arguments are refused" `Quick
            test_invalid_fresh_tool_argument_is_rejected
        ; test_case "a competing query does not repeat completed work" `Quick
            test_another_list_query_does_not_repeat_completed_work
        ; test_case "the same query retains its winning publication" `Quick
            test_same_list_query_retains_the_winning_publication
        ; test_case "an older query cannot renew an expired winner" `Quick
            test_same_list_query_does_not_renew_an_expired_winner
        ; test_case "a pruned winner cannot restore its older competitor" `Quick
            test_same_list_query_does_not_restore_a_pruned_winner
        ; test_case "failed computations release pending cache slots" `Quick
            test_failed_list_query_removes_its_pending_slot
        ; test_case "failed competitors preserve completed winners" `Quick
            test_failed_list_query_preserves_a_completed_winner
        ; test_case "expired queries release payloads without evicting live queries" `Quick
            test_expired_list_query_releases_payload_without_evicting_live_queries
        ; test_case "explicit invalidation rejects obsolete work" `Quick
            test_explicit_invalidation_repeats_the_obsolete_read
        ] )
    ; ( "lifecycle"
      , [ test_case "detailed row carries lifecycle phase" `Quick
            test_detailed_row_carries_lifecycle_phase
        ] )
    ]
;;
