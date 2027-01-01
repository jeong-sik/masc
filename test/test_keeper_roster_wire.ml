(* The Keeper roster's wire bytes, held still while the server moves from
   writing rows as JSON to writing them from typed rows.

   One workspace holds the three observations: [alpha] has started
   (registered, Running, a recorded turn), [beta] has a snapshot and no
   registry entry, [gamma] is only declared, [delta] has a snapshot its
   profile cannot read. Each surface reads it once and its answer is compared
   byte for byte with a file under fixtures/keeper_roster_wire:

   - REST [GET /api/v1/gate/keepers], the short roster and the detailed one,
     and a detailed page cut by [limit];
   - MCP [masc_keeper_list], the text the tool answers, short and detailed;
   - GraphQL [keepers], every field of the page and the three row types.

   A second case reads stored metadata whose [name] is not the listed name,
   another Keeper's or empty, on the same three surfaces. A third reads
   readings that are not finite numbers. A fourth reads the words of a fault
   on every surface, and [masc_keeper_audit], as an Admin and as a Member.

   The clock is the global Eio clock [Time_compat] reads, set to a mock clock
   at [fixed_now]. The workspace directory and the observer instance differ
   per run, so the comparison writes them as [<base>] and [<instance>], and
   the instance-scoped roster revision as [<revision>]. A mismatch writes the
   answer next to the temp dir and names that file. *)

open Alcotest
open Masc

module Http = Http_server_eio

let () = Mirage_crypto_rng_unix.use_default ()
let () = Server_startup_state.mark_state_ready ()

let fixtures = "fixtures/keeper_roster_wire"
let fixed_now = 1_782_000_000.0

let require_ok error = function Ok value -> value | Error value -> fail (error value)

(* A row shows the runtime its Keeper runs on, so the golden bytes need a
   loaded catalog. *)
let runtime_toml =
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

let ensure_runtime () =
  let path = Filename.temp_file "test-keeper-roster-wire-runtime-" ".toml" in
  Fun.protect
    ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
    (fun () ->
      Out_channel.with_open_bin path (fun oc -> output_string oc runtime_toml);
      require_ok Fun.id (Runtime.init_default ~config_path:path))

let write_file path content =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let seed_declaration ~base_path ?group name =
  let group_line = match group with Some g -> Printf.sprintf "group = %S\n" g | None -> "" in
  write_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name)
    (Printf.sprintf
       "[keeper]\nactivation_mode = \"manual\"\nsandbox_profile = \"docker\"\n\
        sandbox_image = \"base\"\ninstructions = \"Test keeper.\"\n%s"
       group_line)

let seed_snapshot ~config name =
  let meta = require_ok Fun.id
    (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ])) in
  require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta);
  meta

(* --- HTTP harness (one request through the router, no socket) --------- *)

type reply = { status : int; body : string }

let request ~router ~headers path =
  let output = Buffer.create 4096 in
  let trust_policy = require_ok Server_request_authority.trust_policy_error_to_string
    (Server_request_authority.make_trust_policy
       ~bind_host:"127.0.0.1" ~bind_port:8935 ~https_port:None ~explicit_base_url:None) in
  let connection = Httpun.Server_connection.create (fun reqd ->
    let request = Httpun.Reqd.request reqd in
    let reqd = Http_reqd.of_httpun reqd in
    match Server_request_authority.classify_http1_request ~trust_policy request with
    | Server_request_authority.Single authority ->
      Server_request_authority.with_current authority (fun () ->
        Http.Router.dispatch router request reqd)
    | Server_request_authority.Missing | Server_request_authority.Multiple
    | Server_request_authority.Malformed | Server_request_authority.Untrusted ->
      fail "fixture request did not pass HTTP authority admission") in
  let extra_headers =
    String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers) in
  let raw_request =
    Printf.sprintf "GET %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sContent-Length: 0\r\n\r\n"
      path extra_headers in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request in
  ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
  let rec drain () = match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
      let bytes = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
        Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
        total + iov.len) 0 iovecs in
      Httpun.Server_connection.report_write_result connection (`Ok bytes); drain ()
    | `Yield | `Close _ -> () in
  drain ();
  let raw = Buffer.contents output in
  let rec head_end index =
    if index + 4 > String.length raw then fail ("no end of headers: " ^ raw)
    else if String.sub raw index 4 = "\r\n\r\n" then index
    else head_end (index + 1) in
  let stop = head_end 0 in
  let status_line = List.hd (String.split_on_char '\n' (String.sub raw 0 stop)) in
  { status = int_of_string (List.nth (String.split_on_char ' ' status_line) 1)
  ; body = String.sub raw (stop + 4) (String.length raw - stop - 4) }

(* --- Golden comparison ------------------------------------------------- *)

let replace_all ~sub ~by text =
  if String.equal sub "" then text
  else
    let buf = Buffer.create (String.length text) in
    let n = String.length sub in
    let rec go i =
      if i > String.length text - n then
        Buffer.add_string buf (String.sub text i (String.length text - i))
      else if String.sub text i n = sub then (Buffer.add_string buf by; go (i + n))
      else (Buffer.add_char buf text.[i]; go (i + 1))
    in
    go 0;
    Buffer.contents buf

(* The string value of [key] becomes <revision>. *)
let mask_string_value ~key text =
  let marker = Printf.sprintf "%S:\"" key in
  let m = String.length marker in
  let buf = Buffer.create (String.length text) in
  let rec go i =
    if i > String.length text - m then
      Buffer.add_string buf (String.sub text i (String.length text - i))
    else if String.sub text i m = marker then (
      Buffer.add_string buf marker;
      Buffer.add_string buf "<revision>";
      let close = String.index_from text (i + m) '"' in
      go close)
    else (Buffer.add_char buf text.[i]; go (i + 1))
  in
  go 0;
  Buffer.contents buf

let normalize ~base_path ~instance text =
  text
  |> replace_all ~sub:base_path ~by:"<base>"
  |> replace_all ~sub:instance ~by:"<instance>"
  |> mask_string_value ~key:"roster_revision"
  |> mask_string_value ~key:"rosterRevision"

let first_difference a b =
  let n = min (String.length a) (String.length b) in
  let rec go i = if i < n && a.[i] = b.[i] then go (i + 1) else i in
  go 0

(* Every case is compared before the test fails, so one run writes every
   differing answer. *)
let mismatches = ref []

let check_golden ~base_path ~instance case actual =
  let actual = normalize ~base_path ~instance actual in
  let path = Filename.concat fixtures (case ^ ".json") in
  let expected =
    if Sys.file_exists path then Some (In_channel.with_open_bin path In_channel.input_all)
    else None
  in
  match expected with
  | Some expected when String.equal expected actual -> ()
  | Some _ | None ->
    let out = Filename.concat (Filename.get_temp_dir_name ())
        ("keeper_roster_wire." ^ case ^ ".actual.json") in
    Out_channel.with_open_bin out (fun oc -> output_string oc actual);
    let at = match expected with
      | Some expected -> string_of_int (first_difference expected actual)
      | None -> "missing golden" in
    mismatches :=
      Printf.sprintf "%s differs from %s at byte %s; the answer is in %s" case path at out
      :: !mismatches

(* --- Workspace ----------------------------------------------------------- *)

let with_workspace ?(seed = fun ~base_path:_ ~config:_ -> ()) f =
  let base_path = Filename.temp_dir "keeper-roster-wire" "" in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Keeper_registry.For_testing.clear ();
      Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
      Time_compat.clear_clock ();
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base_path)
    (fun () -> Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let clock = Eio_mock.Clock.make () in
      Eio_mock.Clock.set_time clock fixed_now;
      Time_compat.set_clock (clock :> float Eio.Time.clock_ty Eio.Resource.t);
      Config_dir_resolver.reset ();
      Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
      ensure_runtime ();
      (* The Keepers whose rows hold an error text: an Admin reads the words of
         an Operator Keeper and of no Keeper that nobody registered. *)
      Masc_test_rbac_fixture.with_fixture ~base_path
        ~operator_keepers:[ "alpha"; "delta"; "zeta" ] @@ fun fx ->
      Eio.Switch.run @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      let config = Mcp_server.workspace_config state in
      ignore (Workspace.init config ~agent_name:None);
      Server_auth.For_testing.restore_server_state (Some state);
      seed_declaration ~base_path ~group:"ops" "alpha";
      let alpha = seed_snapshot ~config "alpha" in
      ignore (Keeper_registry.For_testing.register ~base_path:config.base_path "alpha" alpha);
      Keeper_turn_pulse.record ~base_path:config.base_path ~keeper_name:"alpha"
        ~at:(fixed_now -. 600.0) ~cause:Keeper_turn_pulse.Chat Keeper_turn_pulse.Turn_ok;
      seed_declaration ~base_path "beta";
      ignore (seed_snapshot ~config "beta");
      seed_declaration ~base_path ~group:"lab" "gamma";
      write_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "delta")
        "[keeper]\ninstructions = \"Missing sandbox profile\"\n";
      ignore (seed_snapshot ~config "delta");
      seed ~base_path ~config;
      let instance = Server_observer_instance.id in
      let router = Server_routes_http_routes_channel_gate.add_routes ~sw
          ~clock:(Eio.Stdenv.clock env) (Http.Router.create ()) in
      f ~env ~sw ~config ~fx ~instance ~router)

(* --- Cases --------------------------------------------------------------- *)

let rest_cases =
  [ "rest_short", "/api/v1/gate/keepers?detailed=false&fresh=true"
  ; "rest_detailed", "/api/v1/gate/keepers?detailed=true&fresh=true"
  ; "rest_detailed_page", "/api/v1/gate/keepers?detailed=true&fresh=true&limit=2"
  ]

let mcp_cases =
  [ "mcp_short", `Assoc [ "detailed", `Bool false; "fresh", `Bool true ]
  ; "mcp_detailed", `Assoc [ "detailed", `Bool true; "fresh", `Bool true ]
  ]

let graphql_query =
  {|query Keepers {
  keepers(fresh: true) {
    observerInstanceId total limit truncated offset nextOffset
    rosterRevision name
    candle {
      __typename
      ... on KeeperCandleOff { status }
      ... on KeeperCandleDisabled { status reason }
      ... on KeeperCandleReady { status issuedMilli burnedMilli circulatingMilli }
    }
    members { name observation {
      __typename
      ... on KeeperRosterReady {
        group
        ownership { kind ownerAccountId }
        meta { sandboxProfile }
        status phase health paused nextAction
        lastFailure { cause atUnix }
        runtimeBlockerSummary runtimeBlockerSignature bootRefusal
        attention { state summary }
        runtimeLaneObservationJson
        runtimePathRest { status runtimeId releaseAt releaseBasis }
        operatorDisposition operatorDispositionReason
        receiptDisposition { kind reason }
        failingSince
        turnFailureStreak { count since }
        recentTurns { knownSince slots { startsAt ok rested failed scheduled reacted chat own unknown } }
        keepaliveRunning activationMode runtimeId
        context {
          contextRatio contextTokens contextMax provenance
          estimatedContextRatio metricsUnavailableReason observedAt absoluteTurn
        }
        portrait {
          __typename
          ... on KeeperPortraitReady { equipment { face neck head hand base back } }
          ... on KeeperPortraitUnavailable { reason }
        }
        candleBalanceMilli candleAccountRevision
      }
      ... on KeeperRosterDeclared {
        group
        ownership { kind ownerAccountId }
        status phase keepaliveRunning
        attention { state summary }
        preparationRequirements bootRefusal
        portrait {
          __typename
          ... on KeeperPortraitReady { equipment { face neck head hand base back } }
          ... on KeeperPortraitUnavailable { reason }
        }
        candleBalanceMilli candleAccountRevision
      }
      ... on KeeperRosterUnreadable {
        group
        ownership { kind ownerAccountId }
        keepaliveRunning
        effectiveMetaError { message }
        persistedMeta { sandboxProfile }
        persistedActivationMode
        portrait {
          __typename
          ... on KeeperPortraitReady { equipment { face neck head hand base back } }
          ... on KeeperPortraitUnavailable { reason }
        }
        candleBalanceMilli candleAccountRevision
      }
    } }
  }
}|}

let test_wire_bytes () =
  with_workspace @@ fun ~env ~sw ~config ~fx ~instance ~router ->
  let base_path = config.Workspace.base_path in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  List.iter (fun (case, path) ->
    let reply = request ~router ~headers:admin path in
    check int (case ^ " status") 200 reply.status;
    check_golden ~base_path ~instance case reply.body)
    rest_cases;
  let ctx : _ Keeper_tool_surface.context =
    { config
    ; agent_name = "roster-wire-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  List.iter (fun (case, args) ->
    match Keeper_tool_surface.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ctx ~name:"masc_keeper_list" ~args with
    | None -> failf "%s: masc_keeper_list is not a Keeper tool" case
    | Some result ->
      check bool (case ^ " succeeded") true (Tool_result.is_success result);
      check_golden ~base_path ~instance case (Tool_result.message result))
    mcp_cases;
  let authz_state =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> (snapshot :> Authz_zone.snapshot).Authz_zone.state
    | Error _ -> fail "Authz_zone.read failed"
  in
  let resp =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper:(Fun.const true) ~authz_state ~observer_instance_id:instance
      ~allow_mutations:false
      ~query:graphql_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request -> failf "graphql keepers answered 400: %s" resp.body);
  check_golden ~base_path ~instance "graphql_keepers" resp.body;
  check (list string) "every surface answers its golden bytes" [] (List.rev !mismatches)

(* --- Stored metadata that names another Keeper ------------------------- *)

(* The meta file of [listed] holds metadata whose [name] is [stored]. The
   snapshot writer derives the file from the name, so only a hand edit or a
   copied file puts it there; the file is written here the same way, since
   the fixture decoder refuses an empty name. *)
let seed_stored_name ~base_path ~config ~listed ~stored =
  seed_declaration ~base_path listed;
  let meta = require_ok Fun.id
    (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String listed ])) in
  let json =
    match Keeper_meta_json.meta_to_json meta with
    | `Assoc fields -> `Assoc (("name", `String stored) :: List.remove_assoc "name" fields)
    | other -> failf "meta_to_json wrote %s" (Yojson.Safe.to_string other)
  in
  write_file (Keeper_types_profile.keeper_meta_path config listed) (Yojson.Safe.to_string json)

(* [zeta]'s metadata names [alpha], a Keeper that is Running. [epsilon]'s
   names nothing: the decoder refuses an empty name
   ([Keeper_meta_json_parse]), and the store reads a refused file as absent,
   so [epsilon] is listed by name and has no row. *)
let differing_names = [ "zeta", "alpha" ]
let refused_name = "epsilon"

let expected_message (listed, stored) =
  Printf.sprintf "stored meta names %S, listed as %S" stored listed

let assoc_list key json =
  match Yojson.Safe.Util.member key json with
  | `List items -> items
  | other -> failf "%s is not a list: %s" key (Yojson.Safe.to_string other)

let row_named rows name =
  match List.filter (fun row -> Yojson.Safe.Util.(member "name" row) = `String name) rows with
  | [ row ] -> row
  | found -> failf "%d rows named %S" (List.length found) name

(* Every differing name is an error row of the listed name, with the typed
   reason and no keepalive borrowed from the Keeper its metadata names. *)
let check_error_rows surface rows =
  List.iter (fun ((listed, stored) as names) ->
    let row = row_named rows listed in
    let label = Printf.sprintf "%s %s" surface listed in
    let open Yojson.Safe.Util in
    check string (label ^ " status") "error" (row |> member "status" |> to_string);
    check string (label ^ " message") (expected_message names)
      (row |> member "effective_meta_error" |> member "message" |> to_string);
    check bool (label ^ " keepalive") false (row |> member "keepalive_running" |> to_bool);
    check bool (label ^ " no activation borrowed from a mismatched snapshot") true
      (row |> member "activation_mode" = `Null);
    check bool (label ^ " no sandbox borrowed from a mismatched snapshot") true
      (row |> member "meta" |> member "sandbox_profile" = `Null);
    check string (label ^ " stored meta") stored
      (row |> member "meta" |> member "name" |> to_string))
    differing_names

let rows_named rows name =
  List.filter (fun row -> Yojson.Safe.Util.(member "name" row) = `String name) rows

let check_detailed_page surface json =
  let rows = assoc_list "keepers" json in
  check int (surface ^ " count is the row count")
    (List.length rows) Yojson.Safe.Util.(json |> member "count" |> to_int);
  check int (surface ^ " has no row for the refused name") 0
    (List.length (rows_named rows refused_name));
  check_error_rows surface rows

let check_short_page surface json =
  let names = assoc_list "keepers" json in
  check int (surface ^ " count is the name count")
    (List.length names) Yojson.Safe.Util.(json |> member "count" |> to_int);
  check bool (surface ^ " lists the refused name") true
    (List.mem (`String refused_name) names);
  let items = assoc_list "items" json in
  check int (surface ^ " has no item for the refused name") 0
    (List.length (rows_named items refused_name));
  check_error_rows surface items

let seed_differing ~base_path ~config =
  seed_stored_name ~base_path ~config ~listed:refused_name ~stored:"";
  List.iter (fun (listed, stored) -> seed_stored_name ~base_path ~config ~listed ~stored)
    differing_names

let test_stored_name_differs () =
  with_workspace ~seed:seed_differing @@ fun ~env ~sw ~config ~fx ~instance ~router ->
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let rest path =
    let reply = request ~router ~headers:admin path in
    check int (path ^ " status") 200 reply.status;
    Yojson.Safe.from_string reply.body
  in
  check_detailed_page "REST detailed" (rest "/api/v1/gate/keepers?detailed=true&fresh=true");
  check_short_page "REST short" (rest "/api/v1/gate/keepers?detailed=false&fresh=true");
  let ctx : _ Keeper_tool_surface.context =
    { config
    ; agent_name = "roster-wire-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  let mcp detailed =
    match Keeper_tool_surface.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ctx ~name:"masc_keeper_list"
            ~args:(`Assoc [ "detailed", `Bool detailed; "fresh", `Bool true ]) with
    | Some result when Tool_result.is_success result ->
      Yojson.Safe.from_string (Tool_result.message result)
    | Some result -> failf "masc_keeper_list failed: %s" (Tool_result.message result)
    | None -> fail "masc_keeper_list is not a Keeper tool"
  in
  check_detailed_page "MCP detailed" (mcp true);
  check_short_page "MCP short" (mcp false);
  let authz_state =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> (snapshot :> Authz_zone.snapshot).Authz_zone.state
    | Error _ -> fail "Authz_zone.read failed"
  in
  let resp =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper:(Fun.const true) ~authz_state ~observer_instance_id:instance
      ~allow_mutations:false
      ~query:{|{ keepers(fresh: true) { members { name observation { __typename
        ... on KeeperRosterUnreadable { keepaliveRunning effectiveMetaError { message } } } } } }|}
      ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request -> failf "graphql keepers answered 400: %s" resp.body);
  let page = Yojson.Safe.Util.(Yojson.Safe.from_string resp.body |> member "data" |> member "keepers") in
  let members = assoc_list "members" page in
  check int "GraphQL has no member for the refused name" 0
    (List.length (rows_named members refused_name));
  List.iter (fun ((listed, _) as names) ->
    let open Yojson.Safe.Util in
    let row = row_named members listed |> member "observation" in
    check string ("GraphQL " ^ listed ^ " type") "KeeperRosterUnreadable"
      (row |> member "__typename" |> to_string);
    check string ("GraphQL " ^ listed ^ " message") (expected_message names)
      (row |> member "effectiveMetaError" |> member "message" |> to_string);
    check bool ("GraphQL " ^ listed ^ " keepalive") false
      (row |> member "keepaliveRunning" |> to_bool))
    differing_names;
  check int "only alpha answers under alpha" 1
    (List.length (List.filter (fun m -> Yojson.Safe.Util.member "name" m = `String "alpha") members))

(* --- A declaration file whose name is not a Keeper name ---------------- *)

(* [Foo.toml] declares no Keeper: [Foo] is not a Keeper name, so nothing can
   start it. Every surface lists the seeded Keepers alone, and what it counts
   is its own rows. *)
let not_a_keeper_file = "Foo"
let seeded_names = [ "alpha"; "beta"; "delta"; "gamma" ]

let row_names rows =
  List.map (fun row -> Yojson.Safe.Util.(member "name" row |> to_string)) rows

let check_listed surface ~rows page =
  check (list string) (surface ^ " lists the Keepers alone") seeded_names (row_names rows);
  check int (surface ^ " total") (List.length rows) Yojson.Safe.Util.(page |> member "total" |> to_int)

let check_counted surface page =
  let rows = assoc_list "keepers" page in
  check_listed surface ~rows page;
  check int (surface ^ " count") (List.length rows) Yojson.Safe.Util.(page |> member "count" |> to_int)

let test_not_a_keeper_file_has_no_row () =
  with_workspace ~seed:(fun ~base_path ~config:_ -> seed_declaration ~base_path not_a_keeper_file)
  @@ fun ~env ~sw ~config ~fx ~instance ~router ->
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let reply = request ~router ~headers:admin "/api/v1/gate/keepers?detailed=true&fresh=true" in
  check int "REST status" 200 reply.status;
  check_counted "REST" (Yojson.Safe.from_string reply.body);
  let ctx : _ Keeper_tool_surface.context =
    { config
    ; agent_name = "roster-wire-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  (match Keeper_tool_surface.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ctx ~name:"masc_keeper_list"
           ~args:(`Assoc [ "detailed", `Bool true; "fresh", `Bool true ]) with
   | Some result when Tool_result.is_success result ->
     check_counted "MCP" (Yojson.Safe.from_string (Tool_result.message result))
   | Some result -> failf "masc_keeper_list failed: %s" (Tool_result.message result)
   | None -> fail "masc_keeper_list is not a Keeper tool");
  let authz_state =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> (snapshot :> Authz_zone.snapshot).Authz_zone.state
    | Error _ -> fail "Authz_zone.read failed"
  in
  let resp =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper:(Fun.const true) ~authz_state ~observer_instance_id:instance
      ~allow_mutations:false
      ~query:"{ keepers(fresh: true) { total members { name } } }" ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request -> failf "graphql keepers answered 400: %s" resp.body);
  let page = Yojson.Safe.Util.(Yojson.Safe.from_string resp.body |> member "data" |> member "keepers") in
  check_listed "GraphQL" ~rows:(assoc_list "members" page) page

(* --- Readings that are not finite numbers ------------------------------ *)

let contains ~sub text =
  let n = String.length sub in
  let rec go i = i + n <= String.length text && (String.sub text i n = sub || go (i + 1)) in
  go 0

(* A path whose release time is not finite still rests. Before typed rows
   REST and MCP wrote ["release_at":Infinity], which no JSON parser reads,
   and GraphQL answered [releaseAt: null]. The row now leaves the time out,
   as native clients read [release_at] as an optional field. *)
let test_infinite_release_time () =
  let rest =
    Keeper_roster_row.walk_rest_to_json
      (Keeper_walk_rest.Walk_waits_until
         { release_at = Float.infinity
         ; release_basis = Keeper_walk_rest.Bounded_by_masc
         ; resting_runtime_id = "test_provider.test_model"
         })
  in
  let open Yojson.Safe.Util in
  check string "still resting" Keeper_walk_rest.walk_rest_resting_wire
    (rest |> member "status" |> to_string);
  check bool "release time left out" false
    (List.mem_assoc "release_at" (to_assoc rest));
  check string "basis kept" "bounded_by_masc" (rest |> member "release_basis" |> to_string);
  let native =
    Keeper_chat_wire.Keeper_chat_wire_j.keeper_roster_path_rest_of_string
      (Yojson.Safe.to_string rest)
  in
  check (option (float 0.)) "native client reads no release time" None native.release_at

(* [beta]'s pulse knows turns since NaN. Before typed rows REST and MCP wrote
   ["known_since":NaN], which no JSON parser reads, and GraphQL answered
   [recentTurns: null]. Every surface now answers the pulse as absent. *)
let test_non_finite_pulse () =
  let seed ~base_path:_ ~(config : Workspace.config) =
    Keeper_turn_pulse.record ~base_path:config.base_path ~keeper_name:"beta" ~at:Float.nan
      ~cause:Keeper_turn_pulse.Chat Keeper_turn_pulse.Turn_ok
  in
  with_workspace ~seed @@ fun ~env ~sw ~config ~fx ~instance ~router ->
  let check_text surface text =
    List.iter (fun token ->
      check bool (Printf.sprintf "%s writes no %s" surface token) false (contains ~sub:token text))
      [ "NaN"; "Infinity" ];
    let beta = row_named (assoc_list "keepers" (Yojson.Safe.from_string text)) "beta" in
    check bool (surface ^ " beta has no pulse") true
      (Yojson.Safe.Util.member "recent_turns" beta = `Null)
  in
  let reply =
    request ~router ~headers:(Masc_test_rbac_fixture.admin_headers fx)
      "/api/v1/gate/keepers?detailed=true&fresh=true"
  in
  check int "REST status" 200 reply.status;
  check_text "REST" reply.body;
  let ctx : _ Keeper_tool_surface.context =
    { config
    ; agent_name = "roster-wire-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  (match Keeper_tool_surface.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ctx ~name:"masc_keeper_list"
           ~args:(`Assoc [ "detailed", `Bool true; "fresh", `Bool true ]) with
   | Some result when Tool_result.is_success result -> check_text "MCP" (Tool_result.message result)
   | Some result -> failf "masc_keeper_list failed: %s" (Tool_result.message result)
   | None -> fail "masc_keeper_list is not a Keeper tool");
  let authz_state =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> (snapshot :> Authz_zone.snapshot).Authz_zone.state
    | Error _ -> fail "Authz_zone.read failed"
  in
  let resp =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper:(Fun.const true) ~authz_state ~observer_instance_id:instance
      ~allow_mutations:false
      ~query:{|{ keepers(fresh: true) { members { name observation { __typename
        ... on KeeperRosterReady { recentTurns { knownSince } } } } } }|}
      ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request -> failf "graphql keepers answered 400: %s" resp.body);
  let page = Yojson.Safe.Util.(Yojson.Safe.from_string resp.body |> member "data" |> member "keepers") in
  let beta = Yojson.Safe.Util.member "observation" (row_named (assoc_list "members" page) "beta") in
  check string "GraphQL beta is ready" "KeeperRosterReady"
    Yojson.Safe.Util.(beta |> member "__typename" |> to_string);
  check bool "GraphQL beta has no pulse" true
    (Yojson.Safe.Util.member "recentTurns" beta = `Null)

(* --- Branches the fresh reads miss -------------------------------------- *)

let mentions ~sub text =
  let n = String.length sub in
  let rec go i = i + n <= String.length text && (String.sub text i n = sub || go (i + 1)) in
  go 0

(* Every read above is fresh. A second read without [fresh] answers from the
   list cache: no [projection_cache_bypassed], and the rows the first read
   wrote. *)
let cache_hit_cases =
  [ "rest_short_cached", "/api/v1/gate/keepers?detailed=false"
  ; "rest_detailed_cached", "/api/v1/gate/keepers?detailed=true"
  ]

let test_cache_hit_bytes () =
  mismatches := [];
  with_workspace @@ fun ~env:_ ~sw:_ ~config ~fx ~instance ~router ->
  let base_path = config.Workspace.base_path in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  List.iter (fun (case, path) ->
    let first = request ~router ~headers:admin path in
    check int (case ^ " first status") 200 first.status;
    let reply = request ~router ~headers:admin path in
    check int (case ^ " status") 200 reply.status;
    check bool (case ^ " is not a bypass") false
      (mentions ~sub:"projection_cache_bypassed" reply.body);
    check_golden ~base_path ~instance case reply.body)
    cache_hit_cases;
  check (list string) "every cached answer matches its golden bytes" [] (List.rev !mismatches)

(* [alpha] with every Ready field filled: a failure reason and two failed
   turns (last failure, failing since, streak, retrying attention), a failed
   receipt with walk evidence (runtime lane, disposition, blocker), a spent
   quota window on its runtime (resting path with a release time), and a
   measured turn record of its trace (observed context). [beta] gets an
   estimated turn record (estimated context ratio). *)
let rate_limited =
  Agent_core.Error.Api
    (Agent_core.Retry.RateLimited
       { message = "Rate limited: Rate limit reached for requests"; retry_after = None })

let fixture_runtime_id = "test_provider.test_model"

let filled_receipt ~error ~trace_id : Keeper_execution_receipt.t =
  { Keeper_execution_receipt.keeper_name = "alpha"
  ; trace_id
  ; turn_count = Some 7
  ; agent_core_turn_count = None
  ; current_task_id = None
  ; outcome = `Error
  ; terminal_reason = Keeper_terminal_reason.Failed error
  ; response_text_present = false
  ; completion_contract_result = Keeper_execution_receipt.Completion_observation_unknown
  ; actionable_signal = None
  ; tool_surface =
      { Keeper_execution_receipt.turn_lane = Keeper_agent_tool_surface.Lane_tool_optional }
  ; sandbox_kind = Keeper_types_profile_sandbox.Remote_ssh
  ; sandbox_root = None
  ; network_mode = Keeper_types_profile_sandbox.Network_none
  ; runtime_id = fixture_runtime_id
  ; runtime_selected_model = None
  ; runtime_attempt_count = 1
  ; runtime_lane_attempt_count = 1
  ; runtime_lane_evidence =
      Some
        { Keeper_runtime_walk_evidence.failures =
            [ Keeper_runtime_walk_evidence.observe_failure ~runtime_id:fixture_runtime_id
                ~attempt:1 ~dispatch:Runtime_attempt_dispatch.Dispatched error
            ]
        ; terminal =
            Keeper_runtime_walk_evidence.observe_terminal ~runtime_id:fixture_runtime_id
              ~attempt:1 ~held:[] ~checked_waits:[] error
        }
  ; runtime_fallback_applied = false
  ; runtime_outcome = Keeper_execution_receipt.Runtime_failed
  ; agent_core_internal_runtime_allowed = true
  ; degraded_retry_applied = None
  ; degraded_retry_deferred = None
  ; stop_reason = None
  ; error_kind = None
  ; error_message = Some "Rate limited"
  ; started_at = "2026-06-21T00:38:00Z"
  ; ended_at = "2026-06-21T00:38:12Z"
  ; extra_system_context_digest = None
  ; extra_system_context_injected_size = None
  ; extra_system_context_computed_size = None
  }

let filled_turn_record ~keeper ~trace_id ~input_tokens ~input_provenance : Turn_record.t =
  { request_observations = []
  ; execution_ids = []
  ; keeper
  ; agent_name = keeper
  ; turn_kind = Turn_record.Direct
  ; trace_id
  ; absolute_turn = 7
  ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:7
  ; prompt_link = Prompt_capture_link.Legacy_prompt_link
  ; blocks = []
  ; input_components = None
  ; tool_surface_ref = None
  ; runtime_profile = fixture_runtime_id
  ; selected_model = Some "test-model"
  ; finish_reason = Some "completed"
  ; context_window = Some 8192
  ; provider_context_window = None
  ; price_input_per_million = None
  ; price_output_per_million = None
  ; request_latency_ms = Some 1234
  ; ttfrc_ms = None
  ; request_wire_observation = None
  ; model_input_window = None
  ; response_observed_model_input = None
  ; refused_model_input = None
  ; raw_trace_run_ref = None
  ; sampling = { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
  ; usage =
      { input_tokens = Some input_tokens
      ; output_tokens = Some 128
      ; cache_creation_input_tokens = None
      ; cache_read_input_tokens = None
      ; scope = Runtime_usage_scope.Per_request
      ; input_provenance = Some input_provenance
      }
  ; turn_output_tokens = None
  ; causal_origin = None
  ; ts = fixed_now -. 60.0
  }

let stored_trace_id ~config name =
  match Keeper_meta_store.read_meta config name with
  | Ok (Some meta) -> Keeper_id.Trace_id.to_string meta.runtime.trace_id
  | Ok None | Error _ -> failf "%s has no stored metadata" name

let append_turn_record ~config ~keeper ~input_tokens ~input_provenance =
  Dated_jsonl.append
    (Keeper_types_support.keeper_turn_record_store config keeper)
    (Turn_record.to_json
       (filled_turn_record ~keeper ~trace_id:(stored_trace_id ~config keeper) ~input_tokens
          ~input_provenance))

let fill_rows ~config =
  let base_path = config.Workspace.base_path in
  let trace_id = stored_trace_id ~config "alpha" in
  Keeper_registry.set_failure_reason ~base_path "alpha"
    (Some (Keeper_registry.Turn_consecutive_failures 2));
  Keeper_registry.increment_turn_failures ~base_path "alpha";
  Keeper_registry.increment_turn_failures ~base_path "alpha";
  Keeper_execution_receipt.append config (filled_receipt ~error:rate_limited ~trace_id);
  append_turn_record ~config ~keeper:"alpha" ~input_tokens:2048
    ~input_provenance:Turn_input_provenance.Measured_request;
  append_turn_record ~config ~keeper:"beta" ~input_tokens:1024
    ~input_provenance:Turn_input_provenance.Context_estimate;
  match Runtime.quota_scope_of_runtime_id fixture_runtime_id with
  | Some scope ->
    Runtime_quota_window.note_exhausted ~scope
      ~source:Runtime_quota_window.Provider_quota_refused ~resets_at:(fixed_now +. 3600.0)
  | None -> fail "the fixture runtime has no quota scope"


let test_filled_ready_row_bytes () =
  mismatches := [];
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing @@ fun () ->
  with_workspace @@ fun ~env ~sw ~config ~fx ~instance ~router ->
  fill_rows ~config;
  let base_path = config.Workspace.base_path in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let reply = request ~router ~headers:admin "/api/v1/gate/keepers?detailed=true&fresh=true" in
  check int "rest_detailed_filled status" 200 reply.status;
  check_golden ~base_path ~instance "rest_detailed_filled" reply.body;
  let ctx : _ Keeper_tool_surface.context =
    { config
    ; agent_name = "roster-wire-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  (match Keeper_tool_surface.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ctx ~name:"masc_keeper_list"
           ~args:(`Assoc [ "detailed", `Bool true; "fresh", `Bool true ]) with
   | None -> fail "masc_keeper_list is not a Keeper tool"
   | Some result ->
     check bool "mcp_detailed_filled succeeded" true (Tool_result.is_success result);
     check_golden ~base_path ~instance "mcp_detailed_filled" (Tool_result.message result));
  let authz_state =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> (snapshot :> Authz_zone.snapshot).Authz_zone.state
    | Error _ -> fail "Authz_zone.read failed"
  in
  let resp =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper:(Fun.const true) ~authz_state ~observer_instance_id:instance
      ~allow_mutations:false ~query:graphql_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request -> failf "graphql keepers answered 400: %s" resp.body);
  check_golden ~base_path ~instance "graphql_keepers_filled" resp.body;
  check (list string) "every filled answer matches its golden bytes" [] (List.rev !mismatches)

(* --- Keeper Node --------------------------------------------------------- *)

(* [zeta]'s stored metadata is a copy of [alpha]'s, so [zeta] is unreadable.
   The fixture also has [gamma], declared only, and [delta], unreadable. *)
let seed_node_cases ~base_path ~config =
  let alpha = require_ok Fun.id
    (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alpha" ])) in
  seed_declaration ~base_path "zeta";
  write_file (Keeper_types_profile.keeper_meta_path config "zeta")
    (Yojson.Safe.to_string (Keeper_meta_json.meta_to_json alpha))

(* A Candle policy and an empty ledger: every Keeper has a balance of 0 and
   an account revision, so both candle fields of a row hold a value. *)
let enable_candle ~base_path =
  write_file (Config_dir_resolver.candle_toml_path_for_base_path ~base_path)
    {|half_life = "off"
[payout]
weight_max = 10
deduction_rate = 10
deduction_floor = 200
share_rounding = "largest_remainder"
remainder_tie_break = "name_ascending"
deduction_rounding = "down"
[payout.grade_criteria]
trivial = "Minor adjustment"
small = "Bounded change"
medium = "Connected feature"
large = "Cross-feature work"
epic = "System outcome"
[payout.grades_milli]
trivial = 1000
small = 2000
medium = 3000
large = 4000
epic = 5000
|}

let graphql_json ~config ~fx ~instance ~caller ?(reads_keeper = Fun.const true)
    ?keeper_turn_census ?variables_json query =
  let authz_state =
    match Authz_zone.read fx.Masc_test_rbac_fixture.zone with
    | Ok snapshot -> (snapshot :> Authz_zone.snapshot).Authz_zone.state
    | Error _ -> fail "Authz_zone.read failed"
  in
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ~authz_state ~observer_instance_id:instance
      ~reads_keeper ?keeper_turn_census ~allow_mutations:false ?variables_json ~query ()
  in
  match resp.status with
  | `OK -> Yojson.Safe.from_string resp.body
  | `Bad_request -> failf "graphql answered 400: %s" resp.body

(* Every field of a type, read from the SDL the server serves, so a field
   added to a roster row is compared without editing this test. A field that
   takes arguments is left out; the roster rows have none. *)
type sdl_type =
  | Sdl_object of (string * string) list  (** field name, named type *)
  | Sdl_union of string list

let sdl_types =
  lazy
    (let types = Hashtbl.create 1024 in
     let named_type text =
       String.trim text
       |> String.to_seq
       |> Seq.filter (fun c -> not (List.mem c [ '!'; '['; ']' ]))
       |> String.of_seq
     in
     let block_name line =
       match String.split_on_char ' ' line with
       | _keyword :: name :: _ -> name
       | [] | [ _ ] -> failf "no type name in %S" line
     in
     let starts_with prefix line = String.starts_with ~prefix line in
     let object_fields = ref None in
     List.iter
       (fun line ->
          match !object_fields with
          | Some (name, fields) when String.equal line "}" ->
              Hashtbl.replace types name (Sdl_object (List.rev fields));
              object_fields := None
          | Some (name, fields) ->
              (match String.index_opt line ':', String.index_opt line '(' with
               | Some colon, None ->
                   let field = String.trim (String.sub line 0 colon) in
                   let typ =
                     named_type (String.sub line (colon + 1) (String.length line - colon - 1))
                   in
                   object_fields := Some (name, (field, typ) :: fields)
               | Some _, Some _ | None, (Some _ | None) -> ())
          | None ->
              if starts_with "type " line then object_fields := Some (block_name line, [])
              else if starts_with "union " line then
                match String.split_on_char '=' line with
                | [ head; members ] ->
                    Hashtbl.replace types (block_name head)
                      (Sdl_union
                         (String.split_on_char '|' members |> List.map String.trim))
                | _ -> failf "unexpected union line %S" line)
       (String.split_on_char '\n' (Graphql_api.sdl ()));
     types)

let rec every_field ~depth type_name =
  if depth > 8 then failf "%s nests deeper than a roster row" type_name;
  match Hashtbl.find_opt (Lazy.force sdl_types) type_name with
  | None -> failf "%s is not an object or union of the served SDL" type_name
  | Some (Sdl_object fields) ->
      "{ "
      ^ String.concat " "
          (List.map
             (fun (field, typ) ->
                match Hashtbl.find_opt (Lazy.force sdl_types) typ with
                | None -> field
                | Some (Sdl_object _ | Sdl_union _) ->
                    field ^ " " ^ every_field ~depth:(depth + 1) typ)
             fields)
      ^ " }"
  | Some (Sdl_union members) ->
      "{ __typename "
      ^ String.concat " "
          (List.map
             (fun member -> "... on " ^ member ^ " " ^ every_field ~depth:(depth + 1) member)
             members)
      ^ " }"

let keeper_selection = "id name observation " ^ every_field ~depth:0 "KeeperRosterRow"

let node_query = "query Q($id: ID!) { node(id: $id) { ... on Keeper { " ^ keeper_selection ^ " } } }"

let node_json ~config ~fx ~instance ~caller id =
  graphql_json ~config ~fx ~instance ~caller
    ~variables_json:(`Assoc [ "id", `String id ]) node_query

let data_member key json = Yojson.Safe.Util.(json |> member "data" |> member key)

let keeper_id_of name =
  Graphql_node_ref.encode
    (Graphql_node_ref.Keeper (require_ok Fun.id (Keeper_id.Keeper_name.of_string name)))

(* [node(id:)] gives each Keeper in [members] with the same values, and the
   three observations stay three union members. *)
let test_keeper_node_reads_like_the_list () =
  with_workspace
    ~seed:(fun ~base_path ~config ->
      seed_node_cases ~base_path ~config;
      enable_candle ~base_path)
  @@ fun ~env:_ ~sw:_ ~config ~fx ~instance ~router:_ ->
  let caller = Masc_test_deps.operator_caller () in
  let page =
    data_member "keepers"
      (graphql_json ~config ~fx ~instance ~caller
         ("{ keepers(fresh: true) { members { " ^ keeper_selection ^ " } } }"))
  in
  let members = assoc_list "members" page in
  let open Yojson.Safe.Util in
  let typename_of keeper = keeper |> member "observation" |> member "__typename" |> to_string in
  check (list string) "the three observations are three members"
    [ "KeeperRosterDeclared"; "KeeperRosterReady"; "KeeperRosterUnreadable" ]
    (List.sort_uniq String.compare (List.map typename_of members));
  List.iter (fun keeper ->
    let name = keeper |> member "name" |> to_string in
    let id = keeper |> member "id" |> to_string in
    check string (name ^ " id") (keeper_id_of name) id;
    check string (name ^ " node is the listed Keeper") (Yojson.Safe.to_string keeper)
      (Yojson.Safe.to_string (data_member "node" (node_json ~config ~fx ~instance ~caller id))))
    members;
  let named name = row_named members name in
  check string "alpha is ready" "KeeperRosterReady" (typename_of (named "alpha"));
  check string "zeta is unreadable" "KeeperRosterUnreadable" (typename_of (named "zeta"));
  (* The comparison above holds for the two candle fields only when they have
     values. *)
  let candle_of name field =
    named name |> member "observation" |> member field |> to_string_option
  in
  check (option string) "a row has its candle balance" (Some "0")
    (candle_of "alpha" "candleBalanceMilli");
  check bool "a row has its candle account revision" true
    (Option.is_some (candle_of "alpha" "candleAccountRevision"));
  check string "gamma is declared" "KeeperRosterDeclared" (typename_of (named "gamma"));
  let missing = node_json ~config ~fx ~instance ~caller (keeper_id_of "no-such-keeper") in
  check bool "a missing Keeper is null" true (data_member "node" missing = `Null);
  check bool "a missing Keeper has no error" true (member "errors" missing = `Null);
  (* A name longer than the limit names no Keeper: its id decodes to nothing
     and [node] answers null without reading. *)
  let id_of_field field = Base64.encode_string ("Keeper:" ^ field) in
  let longest = String.make Keeper_id.Keeper_name.max_length 'a' in
  let longer = longest ^ "a" in
  check string "the id of the longest name is the Keeper id"
    (keeper_id_of longest) (id_of_field longest);
  check bool "a longer name decodes to no Node" true
    (Option.is_none (Graphql_node_ref.decode (id_of_field longer)));
  let too_long = node_json ~config ~fx ~instance ~caller (id_of_field longer) in
  check bool "a longer name is null" true (data_member "node" too_long = `Null);
  check bool "a longer name has no error" true (member "errors" too_long = `Null)

(* --- No runtime loaded --------------------------------------------------- *)

(* The server stays up when it cannot use runtime.toml, and its roster is where
   the operator sees which Keepers wait. [alpha] is an operator Keeper, whose
   route is then the default one, and [beta] is not. *)
let test_rows_without_a_loaded_runtime () =
  with_workspace @@ fun ~env:_ ~sw:_ ~config ~fx ~instance ~router ->
  let runtime = Runtime_config_commit.For_testing.snapshot () in
  let startup = Runtime_startup_state.get () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore runtime;
      Runtime_startup_state.set startup)
  @@ fun () ->
  Runtime.enter_setup_required ~reason:Runtime_startup_state.Config_missing ();
  let reply =
    request ~router ~headers:(Masc_test_rbac_fixture.admin_headers fx)
      "/api/v1/gate/keepers?detailed=false&fresh=true"
  in
  check int "REST status" 200 reply.status;
  let items = assoc_list "items" (Yojson.Safe.from_string reply.body) in
  let members =
    graphql_json ~config ~fx ~instance ~caller:(Masc_test_deps.operator_caller ())
      {|{ keepers(fresh: true) { members { name observation { __typename
        ... on KeeperRosterReady { runtimeId runtimePathRest { status } } } } } }|}
    |> data_member "keepers" |> assoc_list "members"
  in
  List.iter (fun name ->
    let open Yojson.Safe.Util in
    check string ("REST " ^ name) "not_loaded"
      (row_named items name |> member "runtime_path_rest" |> member "status" |> to_string);
    let row = row_named members name |> member "observation" in
    check bool ("GraphQL " ^ name ^ " has no runtime id") true (member "runtimeId" row = `Null);
    check string ("GraphQL " ^ name) "NOT_LOADED"
      (row |> member "runtimePathRest" |> member "status" |> to_string))
    [ "alpha"; "beta" ]

(* --- Callers ------------------------------------------------------------- *)

let pat_caller ~trusted ~(fx : Masc_test_rbac_fixture.t) pat =
  let req : Auth_gate.request =
    { credentials =
        { authorization = [ "Bearer " ^ Authz_credential_token.Pat.to_string pat ]
        ; internal_token = []
        ; session_cookies = []
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth req with
  | Ok (Auth_gate.Authenticated caller) -> caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
      fail "fixture PAT refused by Auth_gate"

let session_caller ~trusted ~(fx : Masc_test_rbac_fixture.t) ~access cookie =
  let req : Auth_gate.request =
    { credentials =
        { authorization = []
        ; internal_token = []
        ; session_cookies = [ Authz_browser_session.Cookie.to_value cookie ]
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) access req with
  | Ok (Auth_gate.Authenticated caller) -> caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
      fail "fixture session refused by Auth_gate"

let with_effects (caller : Auth_gate.authenticated) effects =
  { caller with
    Auth_gate.pat_binding =
      Authz_types.Pat_binding.Pat
        { Authz_types.Pat_scope.scope =
            { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
            ; channels = Authz_types.Channel_scope.all
            ; allowed_effects =
                Authz_types.Effect_scope.only (Authz_types.Effect.Set.of_list effects)
            }
        ; expires_at = None
        }
  }

let forbidden_messages json =
  match Yojson.Safe.Util.member "errors" json with
  | `List errors ->
      List.filter_map (fun error ->
        let open Yojson.Safe.Util in
        match error |> member "extensions" |> member "code" with
        | `String "FORBIDDEN" -> Some (error |> member "message" |> to_string)
        | _ -> None)
        errors
  | _ -> []

(* [node(id:)] lets in and refuses whom [Query.keepers] does: a PAT without
   Read_state and a session without CanReadState are refused by both with the
   same message, and a PAT with Read_state and an admin session read the
   Keeper. *)
let test_keeper_node_permission_is_the_roster_root () =
  with_workspace @@ fun ~env:_ ~sw:_ ~config ~fx ~instance ~router:_ ->
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> fail "Authz_zone.read failed"
  in
  let worker_pat = pat_caller ~trusted ~fx fx.worker_pat in
  let callers =
    [ "Read_state PAT", with_effects worker_pat [ Authz_types.Effect.Read_state ], true
    ; "Use_tool PAT", with_effects worker_pat [ Authz_types.Effect.Use_tool ], false
    ; ( "session without CanReadState"
      , session_caller ~trusted ~fx
          ~access:(Route_access.Permission Masc_domain.CanPlayMachine) fx.player_session
      , false )
    ; ( "admin session"
      , session_caller ~trusted ~fx
          ~access:(Route_access.Permission Masc_domain.CanReadState) fx.admin_session
      , true )
    ]
  in
  let id = keeper_id_of "alpha" in
  List.iter (fun (label, caller, allowed) ->
    let root =
      graphql_json ~config ~fx ~instance ~caller "{ keepers { members { id } } }" in
    let node = node_json ~config ~fx ~instance ~caller id in
    check bool (label ^ ": the root lets it in") allowed (forbidden_messages root = []);
    check (list string) (label ^ ": node answers as the root does")
      (forbidden_messages root) (forbidden_messages node);
    let read_id =
      match data_member "node" node with
      | `Assoc fields -> List.assoc_opt "id" fields
      | _ -> None
    in
    check bool (label ^ ": node reads alpha when allowed") allowed
      (read_id = Some (`String id)))
    callers

(* --- Who reads the words of a fault -------------------------------------- *)

(* Nobody else writes this sentence. *)
let said = "the tide table hid under the third lamp"
let said_in text = mentions ~sub:said text

(* [delta]'s settings file says it where the decoder quotes a value. *)
let seed_quoted_setting ~base_path ~config:_ =
  write_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "delta")
    (Printf.sprintf "[keeper]\nsandbox_profile = %S\n" said)

(* [alpha] stopped on an exception that says it, and its newest receipt quotes
   a provider that says it. *)
let stop_alpha_with_words ~config =
  Keeper_registry.set_failure_reason ~base_path:config.Workspace.base_path "alpha"
    (Some (Keeper_registry.Exception said));
  let error =
    Agent_core.Error.Api (Agent_core.Retry.RateLimited { message = said; retry_after = None })
  in
  Keeper_execution_receipt.append config
    (filled_receipt ~error ~trace_id:(stored_trace_id ~config "alpha"))

(* Every surface of the roster, as an Admin's session and as a Member's. Both
   get the row of every Keeper. A Member may read neither [alpha] nor [delta],
   so no answer to them quotes either, wherever in it the words would stand;
   GraphQL selects every field of a row. *)
let test_a_member_gets_no_words_of_a_fault () =
  with_workspace ~seed:seed_quoted_setting @@ fun ~env ~sw ~config ~fx ~instance ~router ->
  stop_alpha_with_words ~config;
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> fail "Authz_zone.read failed"
  in
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let ctx : _ Keeper_tool_surface.context =
    { config
    ; agent_name = "roster-wire-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  let answers ~headers cookie =
    let caller =
      session_caller ~trusted ~fx
        ~access:(Route_access.Permission Masc_domain.CanBroadcast) cookie
    in
    let rest arguments =
      let reply = request ~router ~headers ("/api/v1/gate/keepers?fresh=true&" ^ arguments) in
      check int ("REST " ^ arguments) 200 reply.status;
      reply.body
    in
    let mcp arguments =
      match
        Keeper_tool_surface.dispatch ~keeper_caller:(Keeper_access.Caller caller) ctx
          ~name:"masc_keeper_list" ~args:(`Assoc (("fresh", `Bool true) :: arguments))
      with
      | Some result when Tool_result.is_success result -> Tool_result.message result
      | Some result -> failf "masc_keeper_list failed: %s" (Tool_result.message result)
      | None -> fail "masc_keeper_list is not a Keeper tool"
    in
    let reads_keeper keeper =
      Server_auth_context.can_read_keeper_private ~state caller ~keeper in
    let graphql ?variables_json query =
      Yojson.Safe.to_string
        (graphql_json ~config ~fx ~instance ~caller ~reads_keeper ?variables_json query)
    in
    let node name =
      graphql ~variables_json:(`Assoc [ "id", `String (keeper_id_of name) ]) node_query in
    (* Each with a Keeper whose row quotes the words. *)
    [ "REST short", "delta", rest "detailed=false"
    ; "REST detailed", "alpha", rest "detailed=true"
    ; "REST one Keeper", "alpha", rest "detailed=false&name=alpha"
    ; "MCP short", "delta", mcp [ "detailed", `Bool false ]
    ; "MCP detailed", "alpha", mcp [ "detailed", `Bool true ]
    ; "MCP one Keeper", "alpha", mcp [ "name", `String "alpha" ]
    ; ( "GraphQL page", "alpha"
      , graphql ("{ keepers(fresh: true) { members { " ^ keeper_selection ^ " } } }") )
    ; "GraphQL node of a ready row", "alpha", node "alpha"
    ; "GraphQL node of an unreadable row", "delta", node "delta"
    ]
  in
  let admin = answers ~headers:(Masc_test_rbac_fixture.admin_headers fx) fx.admin_session in
  let guest = answers ~headers:(Masc_test_rbac_fixture.worker_headers fx) fx.worker_session in
  List.iter
    (fun (surface, _, text) ->
       check bool (surface ^ ": the Admin reads the words") true (said_in text))
    admin;
  List.iter
    (fun (surface, keeper, text) ->
       check bool (surface ^ ": the Member gets the row of " ^ keeper) true
         (mentions ~sub:(Printf.sprintf "\"name\":%S" keeper) text);
       check bool (surface ^ ": without the words") false (said_in text))
    guest;
  let open Yojson.Safe.Util in
  let rows answers =
    let _, _, text = List.find (fun (surface, _, _) -> surface = "MCP detailed") answers in
    assoc_list "keepers" (Yojson.Safe.from_string text)
  in
  let alpha answers = row_named (rows answers) "alpha" in
  let quoting =
    [ "runtime_blocker_summary"; "attention"; "runtime_lane_observation" ] in
  List.iter
    (fun field ->
       check bool ("the Admin reads them in " ^ field) true
         (said_in (Yojson.Safe.to_string (member field (alpha admin)))))
    quoting;
  let apart_from_words row =
    List.filter
      (fun (field, _) ->
         not (List.mem field ("runtime_blocker_signature" :: "effective_meta_error" :: quoting)))
      (to_assoc row)
  in
  check bool "the rest of every row is the same for both" true
    (List.map apart_from_words (rows admin) = List.map apart_from_words (rows guest));
  check string "the Member reads that a person has to act" "blocked"
    (alpha guest |> member "attention" |> member "state" |> to_string);
  check bool "and what kind of fault it is" true
    (Option.is_some (alpha guest |> member "runtime_blocker_summary" |> to_string_option));
  let apart_from_message answers =
    row_named (rows answers) "delta" |> member "effective_meta_error" |> to_assoc
    |> List.remove_assoc "message"
  in
  check bool "and that delta's settings did not read" true
    (apart_from_message admin = apart_from_message guest)

(* Both people are Admins, and [beta] belongs to one of them: the other may not
   read it. *)
let test_a_prepared_list_answers_its_own_reader () =
  with_workspace @@ fun ~env ~sw:_ ~config ~fx ~instance:_ ~router ->
  let base_path = config.Workspace.base_path in
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"keeper-of-one-admin" ~engine_name:"beta";
  (match Masc_test_rbac_fixture.grant_worker_admin fx with
   | Ok (_ : Authz_zone.committed) -> ()
   | Error error -> fail (Authz_zone.error_detail error));
  let beta =
    match Keeper_meta_store.read_meta config "beta" with
    | Ok (Some meta) -> meta
    | Ok None | Error _ -> fail "beta has no stored metadata"
  in
  ignore (Keeper_registry.For_testing.register ~base_path "beta" beta);
  Keeper_registry.set_failure_reason ~base_path "beta" (Some (Keeper_registry.Exception said));
  (* The mock clock holds the roster TTL still. File versions use wall time.
     Let the two directories written by the fixture settle before the first GET. *)
  let clock = Eio.Stdenv.clock env in
  let written =
    [ Config_dir_resolver.keepers_dir_for_base_path ~base_path
    ; Workspace.keepers_runtime_dir config
    ]
  in
  let timeout_s = 5.0 and check_interval_s = 0.005 in
  let rec await_versions () =
    match File_version_cache.Strict.Paths.see ~started:(Unix.gettimeofday ()) written with
    | Some _ -> ()
    | None -> Eio.Time.sleep clock check_interval_s; await_versions ()
  in
  Eio.Time.with_timeout_exn clock timeout_s await_versions;
  let read ?(fresh = false) headers =
    let path = "/api/v1/gate/keepers?detailed=true" in
    let reply = request ~router ~headers (if fresh then path ^ "&fresh=true" else path) in
    check int "the list is read" 200 reply.status;
    reply.body
  in
  let owner = Masc_test_rbac_fixture.worker_headers fx in
  let other = Masc_test_rbac_fixture.admin_headers fx in
  check bool "the owner reads the words of their Keeper" true (said_in (read owner));
  let others = read other in
  check bool "the other Admin does not get the owner's list" false (said_in others);
  check string "they read that beta waits for a person" "blocked"
    Yojson.Safe.Util.(
      row_named (assoc_list "keepers" (Yojson.Safe.from_string others)) "beta"
      |> member "attention" |> member "state" |> to_string);
  (* The fault is over and no row is kept, so only a prepared list can still
     say it: the other Admin did read past one. *)
  Keeper_registry.set_failure_reason ~base_path "beta" None;
  Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
  check bool "the owner is answered from the prepared list" true (said_in (read owner));
  check bool "a fresh read sees that the fault has cleared" false (said_in (read ~fresh:true owner))

(* [masc_keeper_audit] looks at the files of every Keeper. A Member gets a row
   for each, which says what is missing or does not read. Where the files are
   and what a decoder quoted from them is for who may work on that Keeper's
   sandbox, and where the workspace is, for an Admin. *)
let test_the_audit_keeps_the_host_from_a_member () =
  with_workspace ~seed:seed_quoted_setting @@ fun ~env ~sw ~config ~fx ~instance:_ ~router:_ ->
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> fail "Authz_zone.read failed"
  in
  let ctx : _ Keeper_tool_surface.context =
    { config
    ; agent_name = "roster-wire-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  let call cookie args =
    let caller =
      session_caller ~trusted ~fx
        ~access:(Route_access.Permission Masc_domain.CanReadState) cookie
    in
    match
      Keeper_tool_surface.dispatch ~keeper_caller:(Keeper_access.Caller caller) ctx
        ~name:"masc_keeper_audit" ~args:(`Assoc args)
    with
    | Some result -> result
    | None -> fail "masc_keeper_audit is not a Keeper tool"
  in
  let audit ?(args = []) cookie =
    let result = call cookie args in
    if not (Tool_result.is_success result) then
      failf "masc_keeper_audit failed: %s" (Tool_result.message result);
    Tool_result.data result
  in
  let open Yojson.Safe.Util in
  let whole = audit fx.admin_session in
  let cut = audit fx.worker_session in
  let quotes_a_setting json = said_in (Yojson.Safe.to_string json) in
  let names_a_path json =
    mentions ~sub:config.Workspace.base_path (Yojson.Safe.to_string json) in
  check (pair bool bool) "the Admin reads the setting and the paths" (true, true)
    (quotes_a_setting whole, names_a_path whole);
  check (pair bool bool) "the Member reads neither" (false, false)
    (quotes_a_setting cut, names_a_path cut);
  let check_withheld label whole cut =
    check (list string) (label ^ " names what it left out")
      (List.filter (fun key -> not (List.mem key (keys cut))) (keys whole))
      (cut |> member "withheld" |> to_list |> List.map to_string)
  in
  check_withheld "the answer" whole cut;
  let rows json = assoc_list "items" json in
  let names json = row_names (rows json) in
  let selected =
    audit ~args:[ "name", `String "alpha"; "names", `List [`String "gamma"; `String "alpha"];
              "limit", `Int 1 ] fx.worker_session
  in
  check (list string) "every distinct requested name is audited" [ "alpha"; "gamma" ]
    (names selected);
  let issues =
    audit ~args:[ "names", `List [`String "alpha"; `String "gamma"];
              "limit", `Int 1; "include_ok", `Bool false ] fx.worker_session
  in
  check int "filtering does not change the audited scope" 2
    (issues |> member "summary" |> member "total" |> to_int);
  check bool "an issue past the discovery limit is returned" true
    (List.mem "gamma" (names issues));
  let first = audit ~args:[ "limit", `Int 1; "include_ok", `Bool false ] fx.worker_session in
  check int "records names not inspected" (List.length seeded_names - 1)
    (first |> member "remaining_count" |> to_int);
  let after = member "next_after" first in
  let rest = audit ~args:[ "after", after ] fx.worker_session in
  check (list string) "discovery resumes after the last inspected name"
    seeded_names (to_string after :: names rest);
  check bool "the last page has no cursor" true (member "next_after" rest = `Null);
  List.iter (fun args ->
      check bool "a bad selection never becomes a fleet audit" true
        (Tool_result.is_failed (call fx.worker_session args)))
    [ [ "name", `String " " ]; [ "names", `List [`String "alpha"; `Int 2] ];
      [ "names", `List [] ]; [ "name", `String "alpha"; "after", after ];
      [ "limit", `Int 0 ]; [ "limit", `Int (-1) ]; [ "after", after; "limit", `Int 0 ];
      [ "name", `String "alpha"; "limit", `String "1" ] ];
  check (list string) "the Member gets the row of every Keeper" (row_names (rows whole))
    (row_names (rows cut));
  List.iter2
    (fun whole cut ->
       let name = cut |> member "name" |> to_string in
       check_withheld (name ^ "'s row") whole cut;
       check bool (name ^ "'s row says what is wrong") true
         (member "issues" whole = member "issues" cut))
    (rows whole) (rows cut);
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"keeper-of-a-member" ~engine_name:"beta";
  check (list string) "the owner of beta gets the files of beta alone" [ "beta" ]
    (audit fx.worker_session |> rows
     |> List.filter (fun row -> member "runtime_meta" row <> `Null)
     |> row_names);
  (* Exercise both public page boundaries through the same authenticated
     dispatch as the small, filtered and unreadable-directory cases. *)
  let extra = List.init (501 - List.length seeded_names)
      (fun n -> Printf.sprintf "roster-%03d" n) in
  List.iter (fun name -> seed_declaration ~base_path:config.base_path name) extra;
  let explicitly_named = List.take 101 extra in
  let requested = List.map (fun name -> `String name) (List.rev explicitly_named) in
  let explicit = audit ~args:["names", `List requested] fx.worker_session in
  check (list string) "explicit names exceed the default discovery size"
    explicitly_named (names explicit);
  check int "no uninspected explicit names" 0 (member "remaining_count" explicit |> to_int);
  let page = audit ~args:["limit", `Int 501] fx.worker_session in
  check int "discovery caps the first page" 500 (List.length (names page));
  check int "exactly one name is left" 1 (member "remaining_count" page |> to_int);
  let cursor = member "next_after" page in
  check string "resume after the last audited Keeper" (List.nth (names page) 499) (to_string cursor);
  let final_page = audit ~args:["after", cursor] fx.worker_session in
  check (list string) "the two pages cover the entire fleet once"
    (List.sort String.compare (seeded_names @ extra)) (names page @ names final_page);
  check bool "no cursor after the last name" true
    (member "next_after" final_page = `Null && (member "remaining_count" final_page |> to_int) = 0);
  let dir = Workspace.keepers_runtime_dir config in
  let saved = dir ^ ".saved" in
  Unix.rename dir saved;
  Fun.protect ~finally:(fun () -> Sys.remove dir; Unix.rename saved dir) (fun () ->
    write_file dir "blocked";
    let failed = call fx.worker_session [] in
    check bool "discovery cannot certify an unreadable store" true (Tool_result.is_failed failed);
    check bool "a storage failure keeps the host path private" false
      (mentions ~sub:config.base_path (Tool_result.message failed)))

(* --- Keeper.activeTurn ---------------------------------------------------- *)

let turn_selection =
  {|__typename
    ... on KeeperTurnReady {
      keeperName chatControlToken
      turn { lane turnRef startedAtUnix interruptToken ownerKey previewObservedThrough }
      waiting { state waitingCount stateHoldingCount sources { source count }
        dueAt waitingHeads { source what dueAt nextAction } } }
    ... on KeeperTurnUnavailable {
      keeperName detail waiting { state waitingCount } }
    ... on KeeperTurnRefused { keeperName }|}

let members_turn_query =
  "{ keepers(fresh: true) { members { name activeTurn { " ^ turn_selection ^ " } } } }"

let node_turn_query =
  "query Q($id: ID!) { node(id: $id) { ... on Keeper { activeTurn { " ^ turn_selection ^ " } } } }"

let counting_census calls ~caller config =
  incr calls;
  Server_keeper_waiting_inventory.keeper_turns_by_name ~caller config

(* The server connects the pending-confirm reader when the operator tools
   load; this suite does not load them, so the waiting census would report the
   reader as unconnected and every waiting summary would be [null]. An empty
   store gives each Keeper its summary, as test_graphql_keepers does. *)
let with_pending_confirms result f =
  let previous = Atomic.get Workspace_hooks.operator_pending_confirm_read_result_fn in
  Atomic.set Workspace_hooks.operator_pending_confirm_read_result_fn (fun _ -> result);
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.operator_pending_confirm_read_result_fn previous)
    f

let with_no_pending_confirms f = with_pending_confirms (Ok []) f

let install_owners ~sw config =
  match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
  | Ok (_ : int) -> ()
  | Error error -> fail (Keeper_owner_registry.install_error_to_string error)

let active_turns page =
  List.map
    (fun keeper ->
       let open Yojson.Safe.Util in
       (keeper |> member "name" |> to_string, keeper |> member "activeTurn"))
    (assoc_list "members" (data_member "keepers" page))

let error_messages json =
  match Yojson.Safe.Util.member "errors" json with
  | `List errors ->
      List.map (fun error -> Yojson.Safe.Util.(error |> member "message" |> to_string)) errors
  | _ -> []

let typename_of_turn turn = Yojson.Safe.Util.(turn |> member "__typename" |> to_string)

(* A readable Keeper's [activeTurn] is the entry [keeperTurns] gives it; a
   declared Keeper, which the census does not name, is unavailable. One page
   of several Keepers reads the census once, a page that does not select
   [activeTurn] reads it never, and [node(id:)] answers what the page does. *)
let test_active_turn_is_the_turns_entry () =
  with_workspace ~seed:seed_node_cases @@ fun ~env:_ ~sw ~config ~fx ~instance ~router:_ ->
  with_no_pending_confirms @@ fun () ->
  let caller = Masc_test_deps.operator_caller () in
  install_owners ~sw config;
  let calls = ref 0 in
  let keeper_turn_census = counting_census calls in
  let page = graphql_json ~config ~fx ~instance ~caller ~keeper_turn_census members_turn_query in
  check (list string) "no errors" [] (error_messages page);
  let turns = active_turns page in
  check bool "the page has several Keepers" true (List.length turns > 1);
  check int "a page of Keepers reads the census once" 1 !calls;
  let entries =
    assoc_list "keepers"
      (data_member "keeperTurns"
         (graphql_json ~config ~fx ~instance ~caller
            ("{ keeperTurns { keepers { " ^ turn_selection ^ " } } }")))
  in
  let entry_named name =
    List.find_opt
      (fun entry -> Yojson.Safe.Util.member "keeperName" entry = `String name)
      entries
  in
  List.iter
    (fun (name, turn) ->
       match entry_named name with
       | Some entry ->
           check string (name ^ " activeTurn is its keeperTurns entry")
             (Yojson.Safe.to_string entry) (Yojson.Safe.to_string turn)
       | None ->
           check string (name ^ " outside the census is unavailable")
             "KeeperTurnUnavailable" (typename_of_turn turn);
           check bool (name ^ " outside the census has no waiting summary") true
             (Yojson.Safe.Util.member "waiting" turn = `Null))
    turns;
  let turn_of name = List.assoc name turns in
  check string "alpha has an owner" "KeeperTurnReady" (typename_of_turn (turn_of "alpha"));
  check bool "no turn in flight is a null turn" true
    (Yojson.Safe.Util.member "turn" (turn_of "alpha") = `Null);
  check string "alpha's waiting summary is read" "IDLE"
    Yojson.Safe.Util.(turn_of "alpha" |> member "waiting" |> member "state" |> to_string);
  check string "declared gamma is unavailable" "KeeperTurnUnavailable"
    (typename_of_turn (turn_of "gamma"));
  check bool "gamma is not in keeperTurns" true (Option.is_none (entry_named "gamma"));
  calls := 0;
  ignore
    (graphql_json ~config ~fx ~instance ~caller ~keeper_turn_census
       "{ keepers(fresh: true) { members { name } } }");
  check int "a page without activeTurn reads no census" 0 !calls;
  List.iter
    (fun (name, turn) ->
       calls := 0;
       let node =
         graphql_json ~config ~fx ~instance ~caller ~keeper_turn_census
           ~variables_json:(`Assoc [ "id", `String (keeper_id_of name) ])
           node_turn_query
       in
       check string (name ^ " node activeTurn is the page's")
         (Yojson.Safe.to_string turn)
         (Yojson.Safe.to_string (Yojson.Safe.Util.member "activeTurn" (data_member "node" node)));
       check int (name ^ " node reads the census once") 1 !calls)
    turns

(* A Keeper [reads_keeper] refuses answers [KeeperTurnRefused] with its name
   alone and no error, and its turn is not read. A census that cannot be read
   is a field error on each [activeTurn], and the Keepers are still listed. *)
let test_active_turn_refusal_and_failures () =
  with_workspace ~seed:seed_node_cases @@ fun ~env:_ ~sw ~config ~fx ~instance ~router:_ ->
  let caller = Masc_test_deps.operator_caller () in
  install_owners ~sw config;
  let calls = ref 0 in
  let keeper_turn_census = counting_census calls in
  let refused name =
    `Assoc [ "__typename", `String "KeeperTurnRefused"; "keeperName", `String name ]
  in
  let not_alpha name = not (String.equal name "alpha") in
  let page =
    graphql_json ~config ~fx ~instance ~caller ~reads_keeper:not_alpha
      ~keeper_turn_census members_turn_query
  in
  check (list string) "a refusal is no error" [] (error_messages page);
  let turns = active_turns page in
  check string "refused alpha shows its name alone"
    (Yojson.Safe.to_string (refused "alpha"))
    (Yojson.Safe.to_string (List.assoc "alpha" turns));
  List.iter
    (fun (name, turn) ->
       if not_alpha name then
         check bool (name ^ " is read") true
           (not (String.equal (typename_of_turn turn) "KeeperTurnRefused")))
    turns;
  let node =
    graphql_json ~config ~fx ~instance ~caller ~reads_keeper:not_alpha
      ~variables_json:(`Assoc [ "id", `String (keeper_id_of "alpha") ])
      node_turn_query
  in
  check string "node refuses alpha the same way"
    (Yojson.Safe.to_string (refused "alpha"))
    (Yojson.Safe.to_string (Yojson.Safe.Util.member "activeTurn" (data_member "node" node)));
  calls := 0;
  let all_refused =
    graphql_json ~config ~fx ~instance ~caller ~reads_keeper:(Fun.const false)
      ~keeper_turn_census members_turn_query
  in
  List.iter
    (fun (name, turn) ->
       check string (name ^ " refused") (Yojson.Safe.to_string (refused name))
         (Yojson.Safe.to_string turn))
    (active_turns all_refused);
  check int "refused Keepers read no census" 0 !calls;
  let check_field_errors label ~expected page =
    let turns = active_turns page in
    check bool (label ^ ": the Keepers are still listed") true (List.length turns > 1);
    List.iter
      (fun (name, turn) -> check bool (label ^ ": " ^ name ^ " is null") true (turn = `Null))
      turns;
    check (list string) (label ^ ": one error for each Keeper")
      (List.map (fun _ -> expected) turns) (error_messages page)
  in
  calls := 0;
  let failing_census ~caller:(_ : Keeper_access.caller) (_ : Workspace.config) =
    incr calls; Error "census offline"
  in
  check_field_errors "unreadable census" ~expected:"keeper name census failed: census offline"
    (graphql_json ~config ~fx ~instance ~caller ~keeper_turn_census:failing_census
       members_turn_query);
  check int "a failed census is read once" 1 !calls

(* A waiting read that failed leaves no summary for an owner in place
   ([alpha]) and for none ([gamma]). The turn itself is still read, and
   [keeperTurns] names the store. *)
let test_active_turn_outlives_a_failed_waiting_read () =
  with_workspace ~seed:seed_node_cases @@ fun ~env:_ ~sw ~config ~fx ~instance ~router:_ ->
  with_pending_confirms (Error "confirm store offline") @@ fun () ->
  let caller = Masc_test_deps.operator_caller () in
  install_owners ~sw config;
  let answer =
    graphql_json ~config ~fx ~instance ~caller
      ("{ keepers(fresh: true) { members { name activeTurn { " ^ turn_selection
       ^ " } } } keeperTurns { waitingErrors { waitingOn } } }")
  in
  check (list string) "no field error" [] (error_messages answer);
  let open Yojson.Safe.Util in
  check (list string) "the fleet names the store it could not read"
    [ "operator_pending_confirm_store" ]
    (data_member "keeperTurns" answer |> member "waitingErrors" |> to_list
     |> List.map (fun row -> row |> member "waitingOn" |> to_string));
  let turns = active_turns answer in
  List.iter
    (fun (name, typename) ->
       let turn = List.assoc name turns in
       check string (name ^ " answers for its owner") typename (typename_of_turn turn);
       check bool (name ^ " has no waiting summary") true (member "waiting" turn = `Null))
    [ "alpha", "KeeperTurnReady"; "gamma", "KeeperTurnUnavailable" ]

(* The judge of the [/graphql] route refuses a Keeper no authorization record
   names, whoever asks. The fixture registers [alpha] and not [gamma], a
   declaration file, which answers for its missing owner once it is
   registered. *)
let test_active_turn_of_an_unregistered_keeper () =
  with_workspace @@ fun ~env:_ ~sw ~config ~fx ~instance ~router:_ ->
  install_owners ~sw config;
  let turns_for_admin () =
    let trusted =
      match Authz_zone.read fx.zone with
      | Ok snapshot -> snapshot
      | Error _ -> fail "Authz_zone.read failed"
    in
    let caller =
      session_caller ~trusted ~fx
        ~access:(Route_access.Permission Masc_domain.CanBroadcast) fx.admin_session
    in
    let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    let reads_keeper keeper =
      Server_auth_context.can_read_keeper_private ~state caller ~keeper in
    let page =
      graphql_json ~config ~fx ~instance ~caller ~reads_keeper
        members_turn_query
    in
    check (list string) "no field error" [] (error_messages page);
    active_turns page
  in
  let turn_of name turns = typename_of_turn (List.assoc name turns) in
  let before = turns_for_admin () in
  check string "registered alpha" "KeeperTurnReady" (turn_of "alpha" before);
  check string "unregistered gamma" "KeeperTurnRefused" (turn_of "gamma" before);
  Masc_test_rbac_fixture.register_operator_keeper fx "gamma";
  check string "registered gamma" "KeeperTurnUnavailable" (turn_of "gamma" (turns_for_admin ()))

(* The roster page may come from the roster cache; its [activeTurn] is read
   for the request. A Keeper declared after the first read is not on the
   cached page, and an owner installed after it is. *)
let test_active_turn_is_read_live () =
  with_workspace ~seed:seed_node_cases @@ fun ~env:_ ~sw ~config ~fx ~instance ~router:_ ->
  let caller = Masc_test_deps.operator_caller () in
  let query = "{ keepers { members { name activeTurn { __typename } } } }" in
  let before = active_turns (graphql_json ~config ~fx ~instance ~caller query) in
  check string "before owners alpha is unavailable" "KeeperTurnUnavailable"
    (typename_of_turn (List.assoc "alpha" before));
  seed_declaration ~base_path:config.Workspace.base_path "eta";
  install_owners ~sw config;
  let after = active_turns (graphql_json ~config ~fx ~instance ~caller query) in
  check (list string) "the second page is the cached one" (List.map fst before)
    (List.map fst after);
  check string "after owners alpha is ready" "KeeperTurnReady"
    (typename_of_turn (List.assoc "alpha" after))

(* [activeTurn] follows the owner, not the row. [delta]'s row is Unreadable,
   yet its owner is installed and holds a turn, so it answers Ready with that
   turn. [gamma] is declared and has no owner: Unavailable. [zeta]'s stored
   metadata names [alpha]: zeta's owner is fenced, so zeta is Unavailable
   under its own name, and alpha's owner, which holds a turn too, is never
   read for it. The field's description says this rule. *)
let test_active_turn_follows_the_owner () =
  with_workspace ~seed:seed_node_cases @@ fun ~env:_ ~sw ~config ~fx ~instance ~router:_ ->
  with_no_pending_confirms @@ fun () ->
  let caller = Masc_test_deps.operator_caller () in
  install_owners ~sw config;
  let base_path = config.Workspace.base_path in
  let release, allow_release = Eio.Promise.create () in
  let hold_turn keeper_name =
    let owner =
      match Keeper_owner_registry.get ~base_path ~keeper_name with
      | Ok owner -> owner
      | Error error -> fail (Keeper_owner_registry.lookup_error_to_string error)
    in
    let entered, enter = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      match
        Keeper_owner.run_maintenance_if_idle owner (fun () ->
          Eio.Promise.resolve enter ();
          Eio.Promise.await release)
      with
      | Ok (`Ran ()) -> ()
      | Ok (`Busy _) -> fail (keeper_name ^ " owner was busy")
      | Error error -> fail (Keeper_owner_error.error_to_string error));
    Eio.Promise.await entered;
    match Keeper_owner.turn_in_flight owner with
    | Some turn ->
        (Keeper_owner.chat_control_token owner,
         Keeper_interrupt_token.to_string turn.interrupt_token)
    | None -> fail (keeper_name ^ " holds no turn")
  in
  let delta_token, delta_turn = hold_turn "delta" in
  let alpha_token, alpha_turn = hold_turn "alpha" in
  Fun.protect ~finally:(fun () -> Eio.Promise.resolve allow_release ()) @@ fun () ->
  let page =
    graphql_json ~config ~fx ~instance ~caller
      ("{ keepers(fresh: true) { members { name observation { __typename } activeTurn { "
       ^ turn_selection ^ " } } } }")
  in
  check (list string) "no errors" [] (error_messages page);
  let members = assoc_list "members" (data_member "keepers" page) in
  let open Yojson.Safe.Util in
  let member_named name = row_named members name in
  let row_of name = member_named name |> member "observation" |> member "__typename" |> to_string in
  let turn_of name = member_named name |> member "activeTurn" in
  check string "delta's row is unreadable" "KeeperRosterUnreadable" (row_of "delta");
  check string "delta's owner answers" "KeeperTurnReady" (typename_of_turn (turn_of "delta"));
  check (option string) "with delta's chat control" (Some delta_token)
    (turn_of "delta" |> member "chatControlToken" |> to_string_option);
  check (option string) "and delta's turn" (Some delta_turn)
    (turn_of "delta" |> member "turn" |> member "interruptToken" |> to_string_option);
  check string "gamma is declared" "KeeperRosterDeclared" (row_of "gamma");
  check string "gamma has no owner" "Keeper owner not found: gamma"
    (turn_of "gamma" |> member "detail" |> to_string);
  check string "zeta's row is unreadable" "KeeperRosterUnreadable" (row_of "zeta");
  check string "zeta answers under its own name, without an owner"
    (Yojson.Safe.to_string
       (`Assoc
         [ "keeperName", `String "zeta"
         ; "detail", `String "Keeper owner unavailable: zeta"
         ]))
    (Yojson.Safe.to_string
       (`Assoc
         [ "keeperName", turn_of "zeta" |> member "keeperName"
         ; "detail", turn_of "zeta" |> member "detail"
         ]));
  let zeta = Yojson.Safe.to_string (turn_of "zeta") in
  List.iter
    (fun (label, text) ->
       check bool ("zeta does not carry alpha's " ^ label) false (mentions ~sub:text zeta))
    [ "chat control", alpha_token; "turn", alpha_turn ];
  check (option string) "alpha keeps its own turn" (Some alpha_turn)
    (turn_of "alpha" |> member "turn" |> member "interruptToken" |> to_string_option);
  List.iter
    (fun name ->
       let node =
         graphql_json ~config ~fx ~instance ~caller
           ~variables_json:(`Assoc [ "id", `String (keeper_id_of name) ])
           node_turn_query
       in
       check string (name ^ " node answers as the page")
         (Yojson.Safe.to_string (turn_of name))
         (Yojson.Safe.to_string (data_member "node" node |> member "activeTurn")))
    [ "delta"; "gamma"; "zeta" ];
  let description =
    graphql_json ~config ~fx ~instance ~caller
      {|{ __type(name: "Keeper") { fields { name description } } }|}
    |> data_member "__type" |> member "fields" |> to_list
    |> List.find (fun field -> member "name" field = `String "activeTurn")
    |> member "description" |> to_string
  in
  check bool "the description says the turn follows the owner" true
    (mentions ~sub:"follows the Keeper's owner, not its roster row" description)

let () =
  run "keeper_roster_wire"
    [ "wire", [ test_case "REST, MCP and GraphQL roster bytes" `Quick test_wire_bytes ]
    ; "uncovered branches",
      [ test_case "a cache hit answers its golden bytes" `Quick test_cache_hit_bytes
      ; test_case "a filled ready row answers its golden bytes" `Quick
          test_filled_ready_row_bytes ]
    ; "stored name",
      [ test_case "metadata naming another Keeper is an error row everywhere" `Quick
          test_stored_name_differs ]
    ; "not a keeper file",
      [ test_case "a file not named as a Keeper has no row anywhere" `Quick
          test_not_a_keeper_file_has_no_row ]
    ; "finite readings",
      [ test_case "a rest with an infinite release has no release time" `Quick
          test_infinite_release_time
      ; test_case "a pulse known since NaN is absent everywhere" `Quick test_non_finite_pulse ]
    ; "no runtime loaded",
      [ test_case "every Keeper is listed and says that none is loaded" `Quick
          test_rows_without_a_loaded_runtime ]
    ; "keeper node",
      [ test_case "node gives every listed Keeper the list's values" `Quick
          test_keeper_node_reads_like_the_list
      ; test_case "node refuses and admits as keepers does" `Quick
          test_keeper_node_permission_is_the_roster_root ]
    ; "readers",
      [ test_case "a Member gets no words of a fault" `Quick
          test_a_member_gets_no_words_of_a_fault
      ; test_case "a prepared list answers its own reader" `Quick
          test_a_prepared_list_answers_its_own_reader
      ; test_case "the audit keeps the host from a Member" `Quick
          test_the_audit_keeps_the_host_from_a_member ]
    ; "active turn",
      [ test_case "activeTurn is the keeperTurns entry, read once per page" `Quick
          test_active_turn_is_the_turns_entry
      ; test_case "a refusal is a member, an unreadable census is an error" `Quick
          test_active_turn_refusal_and_failures
      ; test_case "a failed waiting read leaves the turn" `Quick
          test_active_turn_outlives_a_failed_waiting_read
      ; test_case "the route's judge refuses a Keeper nobody registered" `Quick
          test_active_turn_of_an_unregistered_keeper
      ; test_case "activeTurn is read for the request, not the cached page" `Quick
          test_active_turn_is_read_live
      ; test_case "activeTurn follows the owner, not the row" `Quick
          test_active_turn_follows_the_owner ] ]
