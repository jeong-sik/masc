open Alcotest
open Masc

(* Test funding is a complete historical payout, not an orphan mint. *)
let funding_rows (at : Candle_time.t) (payment : Candle_payment.t) : Candle_event.t list =
  let identity = payment.identity in
  let keeper = match payment.allocations with
    | [allocation] -> allocation.Candle_payment.keeper
    | _ -> Alcotest.fail "funding fixture expects one Keeper" in
  let task_ids = List.map (fun (r : Candle_appraisal.task_relation) -> r.task_id) payment.relations in
  [ {Candle_event.at;body=Candle_event.Half_life_set Candle_decay.Off}
  ; {Candle_event.at;body=Candle_event.Snapshot
      {goal_id=identity.goal_id;request_id=identity.request_id;
       verification_run_id=identity.verification_run_id;criterion_revision="funding-proof";
       passed_at=at;goal_created_at=(match Candle_time.of_rfc3339 "1970-01-01T00:00:00Z" with
         | Ok value -> value | Error detail -> Alcotest.fail detail);
       due_date=None;title="Completed funding fixture";measure=Goal_measure_fixture.done_when "1";
       procedure="completed";linked_task_ids=task_ids}}
  ; {Candle_event.at;body=Candle_event.Payout_owed
      {goal_id=identity.goal_id;request_id=identity.request_id;
       verification_run_id=identity.verification_run_id;passed_at=at;confirmed_at=at}}
  ; {Candle_event.at;body=Candle_event.Candidates
      {goal_id=identity.goal_id;request_id=identity.request_id;
       verification_run_id=identity.verification_run_id;
       tasks=List.map (fun id -> id, Candle_event.Found
         {title="Completed contribution";assignee=Some keeper;
          status=Candle_event.Done {completed_at=(match Candle_time.of_rfc3339 "2026-09-20T00:00:00Z" with
            | Ok value -> value | Error detail -> Alcotest.fail detail)}}) task_ids;
       candidate_task_ids=task_ids;candidate_keepers=[keeper];
       candidate_task_keepers=List.map (fun id -> id, Some keeper) task_ids}}
  ; {Candle_event.at;body=Candle_event.Paid payment}
  ]
;;


module Http = Http_server_eio
module Api = Server_dashboard_http_keeper_portrait
module Items_api = Server_dashboard_http_keeper_items

let () = Mirage_crypto_rng_unix.use_default ()
let () = Server_startup_state.mark_state_ready ()

let keeper = "portrait-http-probe"
let png_signature = "\137PNG\r\n\026\n"

let require_ok error = function Ok value -> value | Error value -> fail (error value)

(* IHDR follows the signature: length(4) "IHDR"(4) width(4) height(4) depth colour ... *)
let ihdr png =
  check string "PNG signature" png_signature (String.sub png 0 8);
  check string "first chunk is IHDR" "IHDR" (String.sub png 12 4);
  let u32 at = Int32.to_int (String.get_int32_be png at) in
  u32 16, u32 20, Char.code png.[24], Char.code png.[25]

let present () = Ok true
let never_asked () = fail "keeper presence must not be read for a malformed request"
let holds_nothing _ = false
let a_build = Api.Executable "portrait-test-build-a"
let roomy_budget = 64 * 1024 * 1024

(* A fresh cache per call, so every answer below draws unless it says otherwise. *)
let answer ?(cache = Api.Cache.create ~byte_budget:roomy_budget) ?(build = a_build)
    ?(holds_tag = holds_nothing) ?equipment ?(preview = None) ?expected_equipment ~name ~size ~keeper_present () =
  let equipment = match equipment with
    | Some read -> read
    | None -> (fun () -> Ok (Keeper_portrait_look.equipment_of_name name)) in
  Api.answer ~cache ~build ~name ~size ~scene:None ~style:None ~preview ~expected_equipment:(Option.map (fun value -> Ok value) expected_equipment) ~keeper_present ~equipment ~holds_tag

let describe = function
  | Api.Png _ -> "Png"
  | Api.Not_modified tag -> "Not_modified " ^ tag
  | Api.Invalid_name -> "Invalid_name"
  | Api.Invalid_scene raw -> "Invalid_scene " ^ raw
  | Api.Invalid_scene_width raw -> "Invalid_scene_width " ^ raw
  | Api.Invalid_style raw -> "Invalid_style " ^ raw
  | Api.Invalid_size raw -> "Invalid_size " ^ raw
  | Api.Invalid_preview raw -> "Invalid_preview " ^ raw
  | Api.Invalid_equipment detail -> "Invalid_equipment " ^ detail
  | Api.Equipment_changed -> "Equipment_changed"
  | Api.Unknown_keeper -> "Unknown_keeper"
  | Api.Lookup_failed message -> "Lookup_failed " ^ message
  | Api.Encode_failed message -> "Encode_failed " ^ message

let expect_tagged_png = function
  | Api.Png { etag; png } -> etag, png
  | other -> fail (describe other)

let expect_png answer = snd (expect_tagged_png answer)

let test_route_is_exact () =
  check (option string) "portrait path" (Some keeper)
    (Api.route ("/api/v1/keepers/" ^ keeper ^ "/portrait.png"));
  List.iter (fun path -> check (option string) path None (Api.route path))
    [ "/api/v1/keepers//portrait.png"
    ; "/api/v1/keepers/" ^ keeper ^ "/portrait.png/extra"
    ; "/api/v1/keepers/" ^ keeper ^ "/portrait.jpg"
    ; "/api/v1/keepers/" ^ keeper
    ; "/api/v1/other/" ^ keeper ^ "/portrait.png" ];
  check (option string) "Item account path" (Some keeper)
    (Items_api.route ("/api/v1/keepers/" ^ keeper ^ "/items"));
  List.iter (fun path -> check (option string) path None (Items_api.route path))
    [ "/api/v1/keepers//items"
    ; "/api/v1/keepers/" ^ keeper ^ "/items/extra"
    ; "/api/v1/keepers/" ^ keeper ^ "/item" ]

let test_size_and_default () =
  let width, height, depth, colour =
    ihdr (expect_png (answer ~name:keeper ~size:None ~keeper_present:present ())) in
  check int "default width" Api.default_size width;
  check int "default height" Api.default_size height;
  check int "8-bit samples" 8 depth;
  check int "RGBA colour type keeps the transparent corners" 6 colour;
  let width, _, _, _ =
    ihdr (expect_png (answer ~name:keeper ~size:(Some "64") ~keeper_present:present ())) in
  check int "requested size" 64 width

let test_bad_sizes_are_refused_not_clamped () =
  List.iter (fun raw ->
    match answer ~name:keeper ~size:(Some raw) ~keeper_present:never_asked () with
    | Api.Invalid_size echoed -> check string "refusal names the value" raw echoed
    | other -> fail ("accepted size " ^ raw ^ ": " ^ describe other))
    [ ""; "0"; "15"; "513"; "0x40"; "+64"; "6_4"; " 64"; "64px"; "1e2"; "99999999999999999999" ]

let test_order_of_checks () =
  let holds_everything _ = true in
  (match answer ~name:"../escape" ~size:(Some "nonsense") ~keeper_present:never_asked () with
   | Api.Invalid_name -> ()
   | other -> fail ("a malformed name is refused before anything else: " ^ describe other));
  (match answer ~holds_tag:holds_everything ~name:keeper ~size:None ~keeper_present:(fun () -> Ok false) () with
   | Api.Unknown_keeper -> ()
   | other -> fail ("an absent keeper is not drawn, and its tag is never asked: " ^ describe other));
  match answer ~name:keeper ~size:None ~keeper_present:(fun () -> Error "store down") () with
  | Api.Lookup_failed message -> check string "store error kept" "store down" message
  | other -> fail ("a store failure is not an absent keeper: " ^ describe other)

let test_same_name_same_bytes () =
  let draw name = expect_png (answer ~name ~size:(Some "96") ~keeper_present:present ()) in
  check string "deterministic" (draw keeper) (draw keeper);
  check bool "another name draws another picture" false
    (String.equal (draw keeper) (draw "portrait-http-other"))

let test_a_held_tag_is_answered_without_drawing () =
  let cache = Api.Cache.create ~byte_budget:roomy_budget in
  let offered = ref [] in
  let holds_tag tag = offered := tag :: !offered; true in
  (match answer ~cache ~holds_tag ~name:keeper ~size:(Some "64") ~keeper_present:present () with
   | Api.Not_modified tag -> check (list string) "the tag it was asked about" [ tag ] !offered
   | other -> fail ("a held tag is a 304: " ^ describe other));
  check int "nothing was drawn, so nothing was cached" 0 (Api.Cache.length cache);
  (* The same tag comes back with the bytes when the client does not hold it. *)
  let etag, _ = expect_tagged_png (answer ~cache ~name:keeper ~size:(Some "64") ~keeper_present:present ()) in
  check (list string) "one tag for name, size and build" [ etag ] !offered

let test_tags_follow_build_name_and_size () =
  let tag ?(build = a_build) ?(name = keeper) size =
    fst (expect_tagged_png (answer ~build ~name ~size:(Some size) ~keeper_present:present ())) in
  let base = tag "64" in
  check string "stable" base (tag "64");
  check bool "another build" false (String.equal base (tag ~build:(Api.Executable "portrait-test-build-b") "64"));
  check bool "another size" false (String.equal base (tag "65"));
  check bool "another name" false (String.equal base (tag ~name:"portrait-http-other" "64"))

let test_unscoped_tags_follow_the_bytes () =
  let etag, png =
    expect_tagged_png (answer ~build:Api.Unscoped ~name:keeper ~size:(Some "48") ~keeper_present:present ()) in
  check string "tag from the PNG bytes" (Http.Response.etag_of_body png) etag;
  match answer ~build:Api.Unscoped ~holds_tag:(String.equal etag) ~name:keeper ~size:(Some "48")
          ~keeper_present:present () with
  | Api.Not_modified held -> check string "304 on that tag" etag held
  | other -> fail ("an unscoped build still answers 304: " ^ describe other)

let test_cache_keeps_drawings_within_its_budget () =
  let one = expect_png (answer ~name:keeper ~size:(Some "64") ~keeper_present:present ()) in
  let budget = (String.length one * 5) / 2 in
  let cache = Api.Cache.create ~byte_budget:budget in
  let draw name = expect_png (answer ~cache ~name ~size:(Some "64") ~keeper_present:present ()) in
  let first = draw keeper in
  check int "kept" 1 (Api.Cache.length cache);
  check string "a kept picture is served as drawn" first (draw keeper);
  check int "not kept twice" 1 (Api.Cache.length cache);
  List.iter (fun suffix -> ignore (draw ("portrait-http-crowd-" ^ suffix)))
    [ "a"; "b"; "c"; "d"; "e"; "f" ];
  check bool "never above the budget" true (Api.Cache.bytes cache <= budget);
  check bool "the oldest went first" true (Api.Cache.length cache < 7);
  let tiny = Api.Cache.create ~byte_budget:1 in
  ignore (expect_png (answer ~cache:tiny ~name:keeper ~size:(Some "64") ~keeper_present:present ()));
  check int "a picture larger than the budget is served, not kept" 0 (Api.Cache.length tiny)

let test_equipment_wire_and_cache () =
  let module Equipment = Keeper_portrait_equipment in
  let module Item = Keeper_portrait_item in
  let original = Keeper_portrait_look.bare in
  let crown = match Item.of_id "crown" with Some value -> value | None -> fail "catalog crown missing" in
  let equipped = Item.preview crown original in
  let received = require_ok Fun.id (Equipment.of_json (Equipment.to_json equipped)) in
  check bool "wire preserves complete rendered equipment" true (received = equipped);
  let fields = match Equipment.to_json equipped with `Assoc fields -> fields | _ -> fail "equipment object" in
  let rejects label json = match Equipment.of_json json with
    | Error _ -> () | Ok _ -> fail label in
  rejects "missing slot" (`Assoc (List.remove_assoc "head" fields));
  rejects "duplicate slot" (`Assoc (("head", `String "crown") :: fields));
  rejects "wrong slot" (`Assoc (("face", `String "crown") :: List.remove_assoc "face" fields));
  rejects "unknown item" (`Assoc (("head", `String "unknown") :: List.remove_assoc "head" fields));
  let cache = Api.Cache.create ~byte_budget:roomy_budget in
  let get ?(holds_tag = holds_nothing) equipment =
    answer ~cache ~holds_tag ~equipment:(fun () -> Ok equipment)
      ~name:keeper ~size:(Some "96") ~keeper_present:present () in
  let before_tag, before_png = expect_tagged_png (get original) in
  let after_tag, after_png = expect_tagged_png (get ~holds_tag:(String.equal before_tag) received) in
  check bool "new equipment invalidates old tag" false (before_tag = after_tag);
  check bool "new equipment changes actual PNG" false (before_png = after_png);
  check int "distinct equipment has distinct cache entries" 2 (Api.Cache.length cache);
  let restored_tag, restored_png = expect_tagged_png (get original) in
  check string "restore returns original bytes" before_png restored_png;
  check string "restore returns original tag" before_tag restored_tag;
  match answer ~cache ~holds_tag:(fun _ -> true) ~equipment:(fun () -> Error "ledger unavailable")
    ~name:keeper ~size:(Some "96") ~keeper_present:present () with
  | Api.Lookup_failed message -> check string "authority error kept" "ledger unavailable" message
  | other -> fail ("authority failure must not serve stale cached portrait: " ^ describe other)

let test_expected_equipment_precedes_tags_and_cache () =
  let original = Keeper_portrait_look.bare in
  let crown = match Keeper_portrait_item.of_id "crown" with Some item -> item | None -> fail "crown missing" in
  let changed = Keeper_portrait_item.preview crown original in
  let cache = Api.Cache.create ~byte_budget:roomy_budget in
  let reads = ref 0 in
  let equipment () = incr reads; Ok changed in
  (match answer ~cache ~expected_equipment:original ~equipment ~holds_tag:(fun _ -> fail "mismatch asked for a tag")
      ~name:keeper ~size:None ~keeper_present:present () with
   | Api.Equipment_changed -> ()
   | other -> fail ("expected snapshot mismatch: " ^ describe other));
  check int "one authoritative equipment read" 1 !reads;
  check int "mismatch cached no PNG" 0 (Api.Cache.length cache);
  (* Previewing the same changed slot must not hide a stale observed outfit. *)
  (match answer ~cache ~preview:(Some "crown") ~expected_equipment:original ~equipment
      ~holds_tag:(fun _ -> fail "preview mismatch asked for a tag")
      ~name:keeper ~size:None ~keeper_present:present () with
   | Api.Equipment_changed -> ()
   | other -> fail ("preview bypassed equipment authority: " ^ describe other));
  check int "preview compares the unmodified current equipment" 2 !reads;
  check int "preview mismatch cached no PNG" 0 (Api.Cache.length cache);
  (match Api.answer ~scene:None ~style:None ~preview:None ~cache ~build:a_build ~expected_equipment:(Some (Error "bad codec"))
      ~name:keeper ~size:None ~keeper_present:never_asked ~equipment ~holds_tag:holds_nothing with
   | Api.Invalid_equipment _ -> ()
   | other -> fail ("invalid expected equipment: " ^ describe other));
  check int "malformed expectation read no equipment" 2 !reads

let test_account_revision_binds_facts_not_decay_clock () =
  let at0 = require_ok Fun.id (Candle_time.of_rfc3339 "2026-09-29T00:00:00Z") in
  let at1 = require_ok Fun.id (Candle_time.of_rfc3339 "2026-09-29T00:00:01Z") in
  let payment name owner = require_ok Fun.id (Candle_payment.make ~distribution:{Candle_math.share_rounding=Candle_math.Largest_remainder;tie_break=Candle_math.Name_ascending;deduction_rounding=Candle_math.Floor}
    ~identity:{goal_id=name;request_id=name ^ "-request";verification_run_id=name ^ "-run"}
    ~grade:(Option.get (Candle_grade.of_string "trivial")) ~total_milli:1000
    ~grade_trace:{run_id="grade";slot_id="appraiser"}
    ~relations:[{task_id="task";relation=Candle_appraisal.Related;trace={run_id="relation";slot_id="appraiser"}}]
    ~weights_trace:{run_id="weights";slot_id="appraiser"}
    ~weight_max:1 ~deduction_rate:0 ~deduction_floor:1000 ~overdue_hours:0 ~weights:[owner,1]) in
  let policy = match Candle_config.of_toml_string {|half_life = 1
[payout]
weight_max = 1
deduction_rate = 0
deduction_floor = 1000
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
small = 1000
medium = 1000
large = 1000
epic = 1000
[shop.prices_milli]
crown = 0
|} with
    | Candle_config.Enabled policy -> policy
    | config -> fail (Candle_config.to_string config) in
  let events = funding_rows at0 (payment "own-credit" keeper) |> List.map (fun (event : Candle_event.t) ->
    match event.body with Candle_event.Half_life_set _ -> {event with body=Half_life_set (Candle_decay.Hours 1)}
    | _ -> event) in
  let project at events = require_ok Candle_balance.error_to_string (Candle_balance.of_events ~at events) in
  let revision ?(policy=policy) at events =
    Candle_observe.ready_account_revision ~events ~policy ~balance:(project at events) ~keeper in
  check int "funded at initial instant" 1000 (Candle_balance.balance (project at0 events) ~keeper);
  check int "natural one-second decay remains observable" 999 (Candle_balance.balance (project at1 events) ~keeper);
  let initial = revision at0 events in
  check string "pure decay does not invalidate durable account revision" initial (revision at1 events);
  let other = funding_rows at1 (payment "other-credit" "other-keeper") |> List.filter (fun (event : Candle_event.t) ->
    match event.body with Candle_event.Half_life_set _ -> false | _ -> true) in
  check string "unrelated preparation and payment do not invalidate this account" initial (revision at1 (events @ other));
  let own = funding_rows at1 (payment "next-own-credit" keeper) |> List.filter (fun (event : Candle_event.t) ->
    match event.body with Candle_event.Half_life_set _ -> false | _ -> true) in
  check bool "relevant new credit invalidates the old revision" false (initial = revision at1 (events @ own));
  let crown = match Keeper_portrait_item.of_id "crown" with Some item -> item | None -> fail "crown missing" in
  let bought = events @ [{Candle_event.at=at1;body=Purchased {keeper;item=crown;amount_milli=0; equipped = false}}] in
  check bool "free purchase invalidates despite no debit" false (initial = revision at1 bought);
  let equipped = bought @ [{Candle_event.at=at1;body=Equipped {keeper;slot=Keeper_portrait_item.Head;choice=Item crown}}] in
  check bool "equipment fact invalidates unchanged money/ownership" false (revision at1 bought = revision at1 equipped);
  let other_equipped = events @ other @ [{Candle_event.at=at1;body=Purchased {keeper="other-keeper";item=crown;amount_milli=0; equipped = false}};
    {Candle_event.at=at1;body=Equipped {keeper="other-keeper";slot=Keeper_portrait_item.Head;choice=Item crown}}] in
  check string "unrelated purchase/equipment do not invalidate this account" initial (revision at1 other_equipped);
  let boundary = events @ [{Candle_event.at=at1;body=Half_life_set (Candle_decay.Hours 2)}] in
  check bool "durable policy boundary invalidates" false (initial = revision at1 boundary)

(* ---- the real router, over an in-memory HTTP/1.1 connection ---- *)

let with_router_env ?(install_owners = false)
    ?(add_gate_routes = Server_routes_http_routes_channel_gate.add_routes) f =
  let base_path = Filename.temp_dir "keeper-portrait-http" "" in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base_path)
    (fun () -> Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ keeper ] @@ fun fx ->
      Eio.Switch.run @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      let config = Mcp_server.workspace_config state in
      ignore (Workspace.init config ~agent_name:None);
      Server_auth.For_testing.restore_server_state (Some state);
      let meta = require_ok Fun.id
        (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper ])) in
      require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta);
      if install_owners then begin
        ignore (require_ok Keeper_owner_registry.install_error_to_string
          (Keeper_owner_registry.install_from_store ~sw ~operation_runner:None
             config));
        ignore (Keeper_registry.For_testing.register ~base_path:config.base_path keeper meta);
        Eio.Switch.on_release sw (fun () ->
          Keeper_registry.For_testing.unregister ~base_path:config.base_path keeper)
      end;
      let router = Server_routes_http_routes_dashboard.add_routes ~sw
        ~clock:(Eio.Stdenv.clock env) (Http.Router.create ())
        |> add_gate_routes ~sw
          ~clock:(Eio.Stdenv.clock env) in
      f ~env ~config ~fx router)

let with_router ?install_owners ?add_gate_routes f =
  with_router_env ?install_owners ?add_gate_routes (fun ~env:_ -> f)

type reply = { status : int; headers : (string * string) list; body : string }

let request ~router ?if_none_match ?(headers = []) ~meth ~body path =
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
  let optional name = Option.fold ~none:"" ~some:(fun value -> name ^ ": " ^ value ^ "\r\n") in
  let extra_headers =
    List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
    |> String.concat ""
  in
  let raw_request =
    Printf.sprintf "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%s%sContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s" meth path
      (optional "If-None-Match" if_none_match)
      extra_headers
      (String.length body) body in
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
  let lines = String.split_on_char '\n' (String.sub raw 0 stop) in
  let status = int_of_string (List.nth (String.split_on_char ' ' (List.hd lines)) 1) in
  let headers = List.filter_map (fun line ->
    match String.index_opt line ':' with
    | None -> None
    | Some at ->
      Some (String.lowercase_ascii (String.sub line 0 at),
            String.trim (String.sub line (at + 1) (String.length line - at - 1))))
    (List.tl lines) in
  { status; headers; body = String.sub raw (stop + 4) (String.length raw - stop - 4) }

let get ~router ?if_none_match ?headers path =
  request ~router ?if_none_match ?headers ~meth:"GET" ~body:"" path

let post ~router ~headers path body =
  request ~router ~headers ~meth:"POST" ~body:(Yojson.Safe.to_string body) path

let header reply name =
  match List.assoc_opt name reply.headers with
  | Some value -> value
  | None -> fail ("missing header " ^ name)

let path ?size ?style ?scene ?preview ?expected_equipment name =
  let query = (match size with None -> [] | Some value -> ["size", [value]])
    @ (match style with None -> [] | Some value -> ["style", [value]])
    @ (match scene with None -> [] | Some value -> ["scene", [value]])
    @ (match preview with None -> [] | Some value -> ["preview", [value]])
    @ (match expected_equipment with None -> [] | Some value -> ["expected_equipment", [value]]) in
  Uri.to_string (Uri.make ~path:("/api/v1/keepers/" ^ name ^ "/portrait.png") ~query ())

let bound_path ?size equipment name =
  path ?size ~expected_equipment:(Yojson.Safe.to_string (Keeper_portrait_equipment.to_json equipment)) name

let item_path name = "/api/v1/keepers/" ^ name ^ "/items"

let item_account reply =
  check int "Item account HTTP response" 200 reply.status;
  let json = Yojson.Safe.from_string reply.body in
  check string "Item account keeper matches" keeper
    Yojson.Safe.Util.(json |> member "keeper" |> to_string);
  json

let test_router_preview_is_read_only () =
  with_router (fun ~config ~fx router ->
    let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let current = get ~router ~headers (path ~size:"72" keeper) in
    let equipment () = require_ok Fun.id
      (Candle_equipment.reader ~now:Time_compat.now ~base_path:config.Workspace.base_path () ~keeper) in
    let before = equipment () in
    let preview_id = match before.Keeper_portrait_look.face with
      | Keeper_portrait_look.Glasses -> "shades"
      | _ -> "glasses" in
    let preview_path = path ~size:"72" keeper ^ "&preview=" ^ preview_id in
    let preview = get ~router ~headers preview_path in
    check int "preview served" 200 preview.status;
    let item = match Keeper_portrait_item.of_id preview_id with
      | Some item -> item | None -> fail "preview item missing from catalog" in
    let expected = answer ~equipment:(fun () -> Ok (Keeper_portrait_item.preview item before))
        ~name:keeper ~size:(Some "72") ~keeper_present:present () |> expect_png in
    check string "only the selected slot changes the picture" expected preview.body;
    check bool "preview changes actual pixels" false (String.equal current.body preview.body);
    check string "equipment unchanged" (Keeper_portrait_equipment.key before)
      (Keeper_portrait_equipment.key (equipment ()));
    check int "unknown item rejected" 400
      (get ~router ~headers (path ~size:"72" keeper ^ "&preview=unknown-item")).status;
    let cached = get ~router ~headers ~if_none_match:(header preview "etag") preview_path in
    check int "preview revalidates" 304 cached.status;
    check string "current picture preserved" current.body
      (get ~router ~headers (path ~size:"72" keeper)).body)

let test_router_serves_png_with_a_strong_tag () =
  with_router (fun ~config:_ ~fx router ->
    let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let first = get ~router ~headers (path ~size:"72" keeper) in
    check int "200 with read credential" 200 first.status;
    check string "content type" "image/png" (header first "content-type");
    check string "private avatar cache" "private, max-age=60, stale-while-revalidate=300"
      (header first "cache-control");
    check string "200 varies on credentials" "Cookie, Authorization" (header first "vary");
    let tag = header first "etag" in
    check bool "strong tag" false (String.starts_with ~prefix:"W/" tag);
    let width, height, _, _ = ihdr first.body in
    check int "width" 72 width;
    check int "height" 72 height;
    let again = get ~router ~headers (path ~size:"72" keeper) in
    check string "same bytes" first.body again.body;
    check string "same tag" tag (header again "etag");
    let cached = get ~router ~headers ~if_none_match:tag (path ~size:"72" keeper) in
    check int "304 on the tag" 304 cached.status;
    check string "no body on 304" "" cached.body;
    check string "304 repeats the tag" tag (header cached "etag");
    check string "304 repeats private cache policy" "private, max-age=60, stale-while-revalidate=300"
      (header cached "cache-control");
    check string "304 varies on credentials" "Cookie, Authorization" (header cached "vary");
    let listed = get ~router ~headers ~if_none_match:("\"stale\", " ^ tag) (path ~size:"72" keeper) in
    check int "304 when the tag is in a list" 304 listed.status;
    let weak = get ~router ~headers ~if_none_match:("W/" ^ tag) (path ~size:"72" keeper) in
    check int "304 on the weak form of the tag" 304 weak.status;
    check int "304 on any tag" 304 (get ~router ~headers ~if_none_match:"*" (path ~size:"72" keeper)).status;
    let other_size = get ~router ~headers ~if_none_match:tag (path ~size:"96" keeper) in
    check int "a different size is a different image" 200 other_size.status)

let test_router_art_styles () =
  with_router (fun ~config:_ ~fx router ->
    let headers = Masc_test_rbac_fixture.admin_headers fx in
    let draw ?style ?if_none_match () = get ~router ~headers ?if_none_match (path ~size:"72" ?style keeper) in
    let classic = draw ~style:"classic" () in
    let gothic = draw ~style:"gothic" ~if_none_match:(header classic "etag") () in
    let gore = draw ~style:"gore" ~if_none_match:(header gothic "etag") () in
    List.iter (fun reply -> check int "new style has a fresh image" 200 reply.status)
      [classic; gothic; gore];
    check bool "style changes the returned artwork" true
      (classic.body <> gothic.body && gothic.body <> gore.body && classic.body <> gore.body);
    check int "Gothic validates its own cached image" 304
      (draw ~style:"gothic" ~if_none_match:(header gothic "etag") ()).status;
    let automatic = Keeper_portrait_style.(to_string (of_name keeper)) in
    check int "automatic and explicit style share a tag" 304
      (draw ~if_none_match:(header (draw ~style:automatic ()) "etag") ()).status;
    check int "unknown style refused" 400 (draw ~style:"unknown" ()).status)

let test_router_landscapes () =
  with_router (fun ~config ~fx router ->
    let headers = Masc_test_rbac_fixture.admin_headers fx in
    let request ?(name = keeper) ?scene ?style ?preview ?expected_equipment ?if_none_match size =
      get ~router ~headers ?if_none_match (path ?size ?scene ?style ?preview ?expected_equipment name) in
    let size = Some "128" in
    let portrait = request size in
    let chapel = request ~scene:"chapel" ~if_none_match:(header portrait "etag") size in
    let tag = header chapel "etag" in
    check int "square tag does not identify the chapel" 200 chapel.status;
    check int "chapel revalidates" 304 (request ~scene:"chapel" ~if_none_match:tag size).status;
    let guest = "portrait-landscape-guest" in
    let meta = require_ok Fun.id
      (Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String guest])) in
    require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta);
    let guest_chapel = request ~name:guest ~scene:"chapel" ~if_none_match:tag size in
    check int "another Keeper needs its own painted version" 200 guest_chapel.status;
    check bool "the guest gets its own picture" true (guest_chapel.body <> chapel.body);
    check int "the guest can revalidate its own picture" 304
      (request ~name:guest ~scene:"chapel" ~if_none_match:(header guest_chapel "etag") size).status;
    let eclipse = request ~scene:"eclipse" ~if_none_match:tag size in
    check int "eclipse has its own validator" 200 eclipse.status;
    List.iter (fun png ->
      let width, height, _, _ = ihdr png in
      check (pair int int) "full composition" (128, 72) (width, height)) [chapel.body; eclipse.body];
    check bool "different painted environments" true (chapel.body <> eclipse.body);
    let gothic = request ~scene:"chapel" ~style:"gothic" size in
    let gore = request ~scene:"chapel" ~style:"gore" size in
    check bool "the foreground follows art style" true (gothic.body <> gore.body);
    let equipment = require_ok Fun.id
      (Candle_equipment.read_persisted ~now:Time_compat.now ~base_path:config.Workspace.base_path ~keeper) in
    let item = List.find (fun item -> Keeper_portrait_item.preview item equipment <> equipment)
        Keeper_portrait_item.all in
    let preview = Keeper_portrait_item.id item in
    let bound outfit = Yojson.Safe.to_string (Keeper_portrait_equipment.to_json outfit) in
    let fitted = request ~scene:"chapel" ~preview ~if_none_match:tag
      ~expected_equipment:(bound equipment) size in
    check int "try-on has its own validator" 200 fitted.status;
    check bool "try-on changes the rendered outfit" true (fitted.body <> chapel.body);
    check int "preview never changed the worn outfit" 304 (request ~scene:"chapel" ~if_none_match:tag size).status;
    check int "stale outfit is rejected before cached landscape" 409
      (request ~scene:"chapel" ~if_none_match:tag
         ~expected_equipment:(bound (Keeper_portrait_item.preview item equipment)) size).status;
    check int "unknown scene is rejected" 400 (request ~scene:"unmapped" size).status;
    List.iter (fun raw -> check int "invalid landscape width" 400
      (request ~scene:"chapel" (Some raw)).status) ["63"; "961"; "0x80"];
    let full = request ~scene:"eclipse" None in
    let width, height, _, _ = ihdr full.body in
    check (pair int int) "default scene is wallpaper resolution" (960, 540) (width, height))

let test_router_refusals () =
  with_router (fun ~config:_ ~fx router ->
    let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    check int "unknown keeper" 404 (get ~router ~headers (path "portrait-http-nobody")).status;
    check int "size out of range" 400 (get ~router ~headers (path ~size:"4096" keeper)).status;
    check int "size not a number" 400 (get ~router ~headers (path ~size:"big" keeper)).status;
    check int "malformed name" 400 (get ~router ~headers (path "Not_A_Keeper!")).status;
    List.iter (fun raw ->
      check int "malformed expected equipment is not an unbound read" 400
        (get ~router ~headers (path ~expected_equipment:raw keeper)).status)
      ["{partial"; "null"; {|{"head":"crown"}|};
       {|{"face":"bare_face","neck":"bare_neck","head":"crown","hand":"empty_hand","base":"no_dish","extra":true}|}])

let test_gate_uses_one_candle_observation_per_admin_response () =
  let reads = Atomic.make 0 in
  let read_candle ~base_path =
    let observed = Candle_observe.read ~now:Time_compat.now ~base_path in
    if Atomic.fetch_and_add reads 1 = 0 then (
      let path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path in
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_bin path (fun oc -> output_string oc "[broken\n"));
    observed
  in
  let add_gate_routes ~sw:_ ~clock:_ router =
    Server_routes_http_routes_channel_gate.Gate_roster_for_testing.add_route ~read_candle router
  in
  with_router ~add_gate_routes (fun ~config ~fx router ->
    let operator = Masc_test_rbac_fixture.admin_headers fx in
    let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let url = "/api/v1/gate/keepers?detailed=true&fresh=true" in
    let check_observation response ~status ~portrait =
      check int "discovery returned the roster" 200 response.status;
      let open Yojson.Safe.Util in
      let json = Yojson.Safe.from_string response.body in
      check string "Candle status" status (json |> member "candle" |> member "status" |> to_string);
      let row = List.hd (json |> member "keepers" |> to_list) in
      check string "portrait uses the same observation" portrait
        (row |> member "portrait" |> member "state" |> to_string)
    in
    let first = get ~router ~headers:operator url in
    check_observation first ~status:"off" ~portrait:"ready";
    check int "one capture despite the policy edit" 1 (Atomic.get reads);
    let second = get ~router ~headers:operator ~if_none_match:(header first "etag") url in
    check_observation second ~status:"disabled" ~portrait:"unavailable";
    check int "next request reads the changed policy once" 2 (Atomic.get reads);
    let unchanged = get ~router ~headers:operator ~if_none_match:(header second "etag") url in
    check int "same fresh observation keeps its ETag" 304 unchanged.status;
    let read_metadata_cache () =
      let candle = lazy (Candle_observe.read ~now:Time_compat.now ~base_path:config.base_path) in
      (match Keeper_tool_surface.observer_list ~candle ~instance:"candle-test"
               ~reads:(Fun.const true) ~config (`Assoc ["detailed", `Bool true]) with
       | Tool_result.Completed _ -> ()
       | (Tool_result.Failed _ | Tool_result.Deferred _) as error -> fail (Tool_result.message error));
      check bool "the row forces this request's observation" true (Lazy.is_val candle)
    in
    read_metadata_cache ();
    read_metadata_cache ();
    let shared = get ~router ~headers:worker url in
    check int "worker can read the shared roster" 200 shared.status;
    check bool "worker does not receive account data" true
      (Json_util.assoc_member_opt "candle" (Yojson.Safe.from_string shared.body) = None);
    check int "worker never opens an admin observation" 3 (Atomic.get reads);
    let rejected = get ~router ~headers:operator "/api/v1/gate/keepers?fresh=invalid" in
    check int "invalid request is rejected" 400 rejected.status;
    check int "refusal never opens an observation" 3 (Atomic.get reads))
let test_gate_fresh_roster_bypasses_cache_with_auth_and_workspace () =
  Masc_test_deps.with_process_env "MASC_KEEPER_LIST_CACHE_TTL_S" (Some "3600") @@ fun () ->
  with_router (fun ~config ~fx router ->
    let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
    Fun.protect ~finally:Keeper_tool_surface.For_testing.reset_keeper_list_cache (fun () ->
      let identity = Server_base_path_diagnostics.detect
        ~effective_base_path:config.Workspace.base_path ~effective_masc_root:(Workspace.masc_dir config) () in
      let url ~fresh ~base =
        "/api/v1/gate/keepers?detailed=false&fresh=" ^ string_of_bool fresh
        ^ "&expected_workspace=" ^ Uri.pct_encode ~component:`Query_value base
        ^ "&expected_masc_root=" ^ Uri.pct_encode ~component:`Query_value identity.effective_masc_root in
      let read ~fresh =
        let response = get ~router ~headers:worker (url ~fresh ~base:identity.effective_base_path) in
        check int "authorized roster succeeds" 200 response.status;
        Yojson.Safe.from_string response.body in
      let total json = Yojson.Safe.Util.(json |> member "total" |> to_int) in
      let before = total (read ~fresh:false) in
      let added = "fresh-roster-new-keeper" in
      let meta = require_ok Fun.id
        (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String added ])) in
      require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta);
      let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
      Fs_compat.mkdir_p keepers_dir;
      Out_channel.with_open_bin (Filename.concat keepers_dir (added ^ ".toml")) (fun oc ->
        output_string oc "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n");
      check int "ordinary HTTP read still uses its cached census" before (total (read ~fresh:false));
      let fresh = read ~fresh:true in
      check int "fresh HTTP read observes new persisted metadata" (before + 1) (total fresh);
      check bool "fresh HTTP response certifies projection-cache bypass" true
        (Json_util.assoc_member_opt "projection_cache_bypassed" fresh = Some (`Bool true));
      let cached = read ~fresh:false in
      check int "fresh HTTP read leaves ordinary cache untouched" before (total cached);
      check bool "cached HTTP response does not claim bypass" true
        (Json_util.assoc_member_opt "projection_cache_bypassed" cached = None);
      check int "fresh roster still requires a read token" 401
        (get ~router (url ~fresh:true ~base:identity.effective_base_path)).status;
      check int "fresh roster still refuses another workspace" 409
        (get ~router ~headers:worker (url ~fresh:true ~base:(identity.effective_base_path ^ "/other"))).status;
      List.iter (fun suffix ->
        check int "malformed fresh request cannot silently use cached data" 400
          (get ~router ~headers:worker ("/api/v1/gate/keepers?" ^ suffix)).status)
        [ "fresh=tru"; "fresh="; "fresh=true&fresh=false"; "fresh" ]))

let test_gate_roster_continuation () =
  with_router (fun ~config ~fx router ->
    let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let operator = Masc_test_rbac_fixture.admin_headers fx in
    let add name =
      let meta = require_ok Fun.id
        (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ])) in
      require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta)
    in
    add "z-roster-last";
    let url = "/api/v1/gate/keepers?detailed=true&limit=1" in
    let read headers path =
      let response = get ~router ~headers path in
      check int "authorized roster page" 200 response.status;
      Yojson.Safe.from_string response.body
    in
    let revision page = Yojson.Safe.Util.(page |> member "roster_revision" |> to_string) in
    let names page = Yojson.Safe.Util.(page |> member "keepers" |> to_list
      |> List.map (fun row -> row |> member "name" |> to_string)) in
    let first = read worker url in
    let second_url = url ^ "&offset=1" in
    let second = read worker second_url in
    check (list string) "the next page uses the following name"
      [ keeper; "z-roster-last" ] (names first @ names second);
    check int "next position counts names" 1 Yojson.Safe.Util.(first |> member "next_offset" |> to_int);
    check int "the full count survives the offset" 2 Yojson.Safe.Util.(second |> member "total" |> to_int);
    check bool "a last page has no successor" true
      (Json_util.assoc_member_opt "next_offset" second = None
       && Json_util.assoc_member_opt "truncated" second = Some (`Bool false));
    check string "unchanged membership across pages" (revision first) (revision second);
    check (list string) "continuations do not replace the cached first page" (names first) (names (read worker url));
    check bool "administrative projection has its own revision" false
      (String.equal (revision first) (revision (read operator second_url)));
    check int "a continuation still requires authorization" 401 (get ~router second_url).status;
    add "a-roster-first";
    check bool "a changed census cannot be joined to the previous response" false
      (String.equal (revision first) (revision (read worker second_url)));
    List.iter (fun suffix ->
      check int ("invalid continuation " ^ suffix) 400
        (get ~router ~headers:worker ("/api/v1/gate/keepers?" ^ suffix)).status)
      [ "offset"; "offset="; "offset=-1"; "offset=1.5"; "offset=1&offset=2";
        "offset=1&name=art"; "offset=1&detailed=false" ])

(* [name] narrows the Gate roster to one Keeper through the
   same route, so its authentication and Candle projection stay the roster's. *)
let test_gate_named_roster_reads_one_keeper_with_auth () =
  Masc_test_deps.with_process_env "MASC_KEEPER_LIST_CACHE_TTL_S" (Some "3600") @@ fun () ->
  with_router (fun ~config ~fx router ->
    let operator = Masc_test_rbac_fixture.admin_headers fx in
    let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
    Fun.protect ~finally:Keeper_tool_surface.For_testing.reset_keeper_list_cache (fun () ->
      let url name =
        "/api/v1/gate/keepers?detailed=true&name="
        ^ Uri.pct_encode ~component:`Query_value name in
      let instance_of response =
        Yojson.Safe.Util.(Yojson.Safe.from_string response.body |> member "observer_instance_id" |> to_string) in
      let whole () = get ~router ~headers:worker "/api/v1/gate/keepers?detailed=true" in
      let current = whole () in
      check int "the whole roster is read and cached" 200 current.status;
      let instance = instance_of current in
      let one_row ~headers name =
        let response = get ~router ~headers (url name) in
        check string "a named row names the instance of the listing" instance (instance_of response);
        check int "authorized named read succeeds" 200 response.status;
        match Yojson.Safe.Util.(Yojson.Safe.from_string response.body |> member "keepers" |> to_list) with
        | [ row ] -> row
        | rows -> failf "expected one row for %s, got %d" name (List.length rows) in
      let added = "named-roster-new-keeper" in
      let meta = require_ok Fun.id
        (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String added ])) in
      require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta);
      let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
      Fs_compat.mkdir_p keepers_dir;
      Out_channel.with_open_bin (Filename.concat keepers_dir (added ^ ".toml")) (fun oc ->
        output_string oc "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n");
      let shared = one_row ~headers:worker added in
      check string "the named read answers the Keeper the cached roster predates" added
        Yojson.Safe.Util.(shared |> member "name" |> to_string);
      check bool "a shared named read carries no account revision" true
        (Json_util.assoc_member_opt "candle_account_revision" shared = None);
      check bool "an operator named read carries the account revision" true
        (Json_util.assoc_member_opt "candle_account_revision" (one_row ~headers:operator added) <> None);
      check int "a named read still requires a read token" 401 (get ~router (url added)).status;
      let carries_candle response =
        Json_util.assoc_member_opt "candle" (Yojson.Safe.from_string response.body) <> None in
      check bool "the operator's full listing carries Candle" true
        (carries_candle (get ~router ~headers:operator "/api/v1/gate/keepers?detailed=true"));
      check bool "the worker's full listing does not" false (carries_candle (whole ()));
      List.iter (fun suffix ->
        check int ("a malformed name is refused: " ^ suffix) 400
          (get ~router ~headers:worker ("/api/v1/gate/keepers?" ^ suffix)).status)
        [ "name="; "name"; "name=%20"; "name=a&name=b"; "name=a,b"; "name=a%2Fb"; "name=.." ]))

(* Under unified multi-account RBAC, portrait reads require CanReadState while
   operator Gate observations and Operator Keeper Item accounts require an Admin session. *)
let test_gate_account_revision_uses_current_candle_reading () =
  with_router (fun ~config ~fx router ->
    let operator = Masc_test_rbac_fixture.admin_headers fx in
    let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let read ?(headers=operator) ?(fresh=false) () =
      let response = get ~router ~headers
        ("/api/v1/gate/keepers?detailed=true&fresh=" ^ string_of_bool fresh) in
      check int "authorized Gate discovery succeeds" 200 response.status;
      Yojson.Safe.from_string response.body in
    let compact = get ~router ~headers:operator "/api/v1/gate/keepers?detailed=false" in
    check int "operator compact roster succeeds" 200 compact.status;
    let compact = Yojson.Safe.from_string compact.body in
    let compact_fresh = get ~router ~headers:operator "/api/v1/gate/keepers?detailed=false&fresh=true" in
    check int "operator fresh compact roster succeeds" 200 compact_fresh.status;
    check bool "operator compact projection retains cache-bypass proof" true
      (Json_util.assoc_member_opt "projection_cache_bypassed"
        (Yojson.Safe.from_string compact_fresh.body) = Some (`Bool true));
    check bool "operator detailed projection retains cache-bypass proof" true
      (Json_util.assoc_member_opt "projection_cache_bypassed" (read ~fresh:true ()) = Some (`Bool true));
    (match compact with
     | `Assoc fields ->
       List.iter (fun key -> check int (key ^ " appears once") 1
         (List.length (List.filter (fun (name, _) -> name = key) fields))) ["keepers"; "items"]
     | _ -> fail "compact roster is not an object");
    check (list string) "compact name list survives projection" [keeper]
      Yojson.Safe.Util.(compact |> member "keepers" |> to_list |> List.map to_string);
    let compact_rows = Yojson.Safe.Util.(compact |> member "items" |> to_list) in
    check int "compact row survives projection" 1 (List.length compact_rows);
    check bool "compact row receives account revision" true
      (Json_util.assoc_member_opt "candle_account_revision" (List.hd compact_rows) = Some `Null);
    let broken = require_ok Fun.id
      (Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String "broken"])) in
    require_ok Fun.id (Keeper_meta_store.replace_snapshot config broken);
    let broken_path = Filename.concat (Config_dir_resolver.keepers_dir_for_base_path
      ~base_path:config.base_path) "broken.toml" in
    Fs_compat.mkdir_p (Filename.dirname broken_path);
    Out_channel.with_open_bin broken_path (fun oc -> output_string oc "invalid keeper TOML");
    Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
    let assert_revision json =
      let candle = Candle_observe.read ~now:Time_compat.now ~base_path:config.base_path in
      let rows = Yojson.Safe.Util.(json |> member "keepers" |> to_list) in
      List.iter (fun row ->
        let name = Yojson.Safe.Util.(row |> member "name" |> to_string) in
        let expected = Json_encode.option (fun value -> `String value)
          (Candle_observe.account_revision candle ~keeper:name) in
        check bool "HTTP operator roster revision matches its current observation" true
          (Yojson.Safe.Util.member "candle_account_revision" row = expected);
        match row with
        | `Assoc fields -> check int "revision appears once" 1
            (List.length (List.filter (fun (key,_) -> key="candle_account_revision") fields))
        | _ -> fail "Gate row is not an object") rows;
      rows in
    ignore (assert_revision (read ()));
    let policy = Config_dir_resolver.candle_toml_path_for_base_path ~base_path:config.base_path in
    Fs_compat.mkdir_p (Filename.dirname policy);
    Out_channel.with_open_bin policy (fun oc -> output_string oc "invalid Candle policy");
    let disabled = read () in
    let rows = assert_revision disabled in
    check bool "directory-error row retains operator account revision" true
      (List.exists (fun row -> Yojson.Safe.Util.member "status" row = `String "error") rows);
    let item = get ~router ~headers:operator (item_path keeper) in
    check int "disabled Item response succeeds" 200 item.status;
    let item_revision = Yojson.Safe.Util.member "account_revision" (Yojson.Safe.from_string item.body) in
    let keeper_row = List.find (fun row -> Yojson.Safe.Util.member "name" row = `String keeper) rows in
    check bool "disabled Item and roster share account authority" true
      (item_revision = Yojson.Safe.Util.member "candle_account_revision" keeper_row);
    let shared = read ~headers:worker ~fresh:true () in
    check bool "Worker discovery omits currency" true (Json_util.assoc_member_opt "candle" shared = None);
    List.iter (fun row ->
      check bool "Worker discovery omits balance" true (Json_util.assoc_member_opt "candle_balance_milli" row = None);
      check bool "Worker discovery omits account revision" true (Json_util.assoc_member_opt "candle_account_revision" row = None))
      Yojson.Safe.Util.(shared |> member "keepers" |> to_list);
    Sys.remove policy;
    ignore (assert_revision (read ())))

let test_gift_windows () =
  let module E = Candle_event in
  with_router (fun ~config ~fx router ->
    let other = "window-recipient" in
    Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
      ~keeper_id:"recipient" ~engine_name:other;
    let outsider = "unrelated-window-keeper" in
    Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
      ~keeper_id:"unrelated" ~engine_name:outsider;
    let base_path = config.Workspace.base_path in
    let item = Option.get (Keeper_portrait_item.of_id "crown") in
    let at = require_ok Fun.id (Candle_time.of_rfc3339 "2026-10-01T12:00:00Z") in
    let spend = E.Purchased { keeper; item; amount_milli = 10; equipped = false } in
    let transfer from_keeper to_keeper = E.Gifted_item { from_keeper; to_keeper; item } in
    let append bodies =
      let events = List.map (fun body -> { E.at; body }) bodies in
      require_ok (Candle_ledger.update_error_to_string Fun.id)
        (Candle_ledger.update ~base_path (fun _ -> Ok (events, ())))
    in
    append [ E.Half_life_set Candle_decay.Off
           ; E.Granted { keeper; amount_milli = 100; reason = "seed" }; spend
           ; transfer keeper other; transfer other keeper; transfer keeper other
           ; E.Gifted { from_keeper = keeper; to_keeper = other; amount_milli = 1; reason = "thanks" } ];
    let path name = "/api/v1/keepers/" ^ name ^ "/gift-windows" in
    let figure name seq = path name ^ "/" ^ string_of_int seq ^ "/figure.png" in
    let operator = Masc_test_rbac_fixture.admin_headers fx in
    let person = Masc_test_rbac_fixture.worker_headers fx in
    let gifts headers url =
      let reply = get ~router ~headers url in
      check int "private collection" 200 reply.status;
      check string "uncached" "no-store" (header reply "cache-control");
      Yojson.Safe.Util.(Yojson.Safe.from_string reply.body |> member "gifts" |> to_list)
    in
    let rows headers name = gifts headers (path name) |> List.map (fun row ->
      let open Yojson.Safe.Util in
      (row |> member "seq" |> to_int, row |> member "role" |> to_string))
    in
    check (list (pair int string)) "every gift, newest first"
      [6,"giver"; 5,"recipient"; 4,"giver"] (rows operator keeper);
    check (list (pair int string)) "opposite side of the same events"
      [6,"recipient"; 5,"giver"; 4,"recipient"] (rows person other);
    check bool "nonparticipant sees no gifts" true (rows person outsider = []);
    let expected = `Assoc ["seq",`Int 6; "role",`String "recipient"; "from_keeper",`String keeper;
                          "to_keeper",`String other; "item",`String "crown"; "at",Candle_time.to_yojson at] in
    check bool "exact transfer query" true (gifts person (path other ^ "?seq=6") = [expected]);
    check int "invalid sequence" 400 (get ~router ~headers:operator (path keeper ^ "?seq=0")).status;
    check int "unrelated keeper cannot fetch a known gift figure" 404
      (get ~router ~headers:person (figure outsider 6)).status;
    check int "money has no gift window" 404 (get ~router ~headers:person (figure other 7)).status;
    check int "operator cannot open person's gift half" 403
      (get ~router ~headers:operator (figure other 6)).status;
    check int "person cannot open operator collection" 403 (get ~router ~headers:person (path keeper)).status;
    let left = get ~router ~headers:operator (figure keeper 6) in
    let right = get ~router ~headers:person (figure other 6) in
    List.iter (fun reply ->
      check int "authorized gift figure" 200 reply.status;
      check string "gift image MIME" "image/png" (header reply "content-type");
      check bool "PNG body" true (String.starts_with ~prefix:png_signature reply.body);
      check string "private image cache policy" "no-store" (header reply "cache-control")) [left; right];
    check bool "reopening preserves bytes" true
      ((get ~router ~headers:person (figure other 6)).body = right.body);
    append [ transfer keeper other ];
    check int "invalid historical ownership remains an error" 503
      (get ~router ~headers:person (path other)).status)

let test_router_needs_a_read_token () =
  with_router (fun ~config ~fx router ->
    let operator = Masc_test_rbac_fixture.admin_headers fx in
    let reader = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
    let url = path ~size:"64" keeper in
    let anonymous = get ~router url in
    check int "no token" 401 anonymous.status;
    check bool "no picture without a token" false (String.starts_with ~prefix:png_signature anonymous.body);
    let read = get ~router ~headers:reader url in
    check int "a reader's token" 200 read.status;
    check string "a PNG" "image/png" (header read "content-type");
    check int "a player's token" 403 (get ~router ~headers:player url).status;
    let landscape = path ~scene:"chapel" ~size:"64" keeper in
    check int "anonymous cannot read scenes" 401 (get ~router landscape).status;
    check int "player cannot read scenes" 403 (get ~router ~headers:player landscape).status;
    check int "a portrait reader can read scenes" 200 (get ~router ~headers:reader landscape).status;
    let items = item_path keeper in
    check int "Item account rejects anonymous" 401 (get ~router items).status;
    check int "Item account rejects worker on Operator Keeper (D4)" 403
      (get ~router ~headers:reader items).status;
    let off = get ~router ~headers:operator items in
    let expected_workspace = Server_base_path_diagnostics.detect
      ~effective_base_path:config.Workspace.base_path ~effective_masc_root:(Workspace.masc_dir config) () in
    let roster_bound base root = "/api/v1/gate/keepers?detailed=true&expected_workspace="
      ^ Uri.pct_encode ~component:`Query_value base
      ^ "&expected_masc_root=" ^ Uri.pct_encode ~component:`Query_value root in
    let base = expected_workspace.effective_base_path
    and root = expected_workspace.effective_masc_root in
    check int "roster admits both matching paths" 200
      (get ~router ~headers:reader (roster_bound base root)).status;
    check int "roster refuses changed base before dispatch" 409
      (get ~router ~headers:reader (roster_bound (base ^ "/other") root)).status;
    check int "same base with a different MASC root is refused" 409
      (get ~router ~headers:reader (roster_bound base (root ^ "/other-store"))).status;
    check int "roster refuses blank workspace authority" 400
      (get ~router ~headers:reader (roster_bound " " root)).status;
    check int "roster refuses incomplete workspace identity" 400
      (get ~router ~headers:reader ("/api/v1/gate/keepers?expected_workspace="
        ^ Uri.pct_encode ~component:`Query_value base)).status;
    check int "roster refuses duplicate identity components" 400
      (get ~router ~headers:reader (roster_bound base root ^ "&expected_masc_root="
        ^ Uri.pct_encode ~component:`Query_value root)).status;
    let bound suffix = items ^ "?expected_workspace=" ^ Uri.pct_encode ~component:`Query_value suffix in
    check int "matching health workspace binding admits the current account" 200
      (get ~router ~headers:operator (bound expected_workspace.effective_base_path)).status;
    check int "a different served workspace is refused before its account is read" 409
      (get ~router ~headers:operator (bound (expected_workspace.effective_base_path ^ "/another-workspace"))).status;
    check int "blank workspace binding is malformed" 400
      (get ~router ~headers:operator (bound " ")).status;
    check string "operator sees explicit Candle off" "off"
      Yojson.Safe.Util.(item_account off |> member "status" |> to_string);
    check bool "Off has explicit null revision" true
      (Yojson.Safe.Util.member "account_revision" (Yojson.Safe.from_string off.body) = `Null);
    check int "Item account rejects player" 403
      (get ~router ~headers:player items).status;
    check int "Item account denies unregistered Keeper (D4)" 403
      (get ~router ~headers:operator (item_path "portrait-http-nobody")).status;
    Masc_test_rbac_fixture.register_operator_keeper fx "portrait-http-absent";
    check int "Item account refuses an absent registered Keeper" 404
      (get ~router ~headers:operator (item_path "portrait-http-absent")).status;
    check int "Item account denies malformed Keeper name" 403
      (get ~router ~headers:operator (item_path "Not_A_Keeper!")).status;
    let candle_path =
      Config_dir_resolver.candle_toml_path_for_base_path
        ~base_path:config.Workspace.base_path in
    Fs_compat.mkdir_p (Filename.dirname candle_path);
    Fs_compat.save_file candle_path "[shop]\nprices_milli = \"bad\"\n";
    let disabled = get ~router ~headers:operator items in
    let observed_revision = Candle_observe.account_revision
      (Candle_observe.read ~now:Time_compat.now ~base_path:config.Workspace.base_path) ~keeper in
    let disabled_json = item_account disabled in
    check (option string) "stable Disabled revision agrees with the actual roster helper"
      observed_revision (Some Yojson.Safe.Util.(disabled_json |> member "account_revision" |> to_string));
    check string "invalid Candle policy reports disabled" "disabled"
      Yojson.Safe.Util.(disabled_json |> member "status" |> to_string);
    check bool "disabled names a reason" true
      (String.length Yojson.Safe.Util.(disabled_json |> member "reason" |> to_string) > 0))

let file_state file =
  let stats = Unix.stat file in
  In_channel.with_open_bin file In_channel.input_all, stats.Unix.st_mtime, stats.Unix.st_ino

(* The presence check looks at the file system entry only. A GET leaves the
   metadata file as it was, and a file that does not even decode still counts
   as a Keeper rather than being repaired or quarantined. *)
let test_shop_receipt_history () =
  let module E = Candle_event in
  with_router (fun ~config ~fx router ->
    let base_path = config.Workspace.base_path in
    let other = "receipt-shopper" in
    Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
      ~keeper_id:"shopper" ~engine_name:other;
    let crown = Option.get (Keeper_portrait_item.of_id "crown") in
    let lantern = Option.get (Keeper_portrait_item.of_id "lantern") in
    let at = require_ok Fun.id (Candle_time.of_rfc3339 "2026-10-01T12:00:00Z") in
    let purchase keeper item amount_milli =
      E.Purchased { keeper; item; amount_milli; equipped = true } in
    let append bodies =
      let events = List.map (fun body -> { E.at; body }) bodies in
      require_ok (Candle_ledger.update_error_to_string Fun.id)
        (Candle_ledger.update ~base_path (fun _ -> Ok (events, ()))) in
    let receipt_path name = "/api/v1/keepers/" ^ name ^ "/shop-receipts" in
    let operator = Masc_test_rbac_fixture.admin_headers fx in
    let person = Masc_test_rbac_fixture.worker_headers fx in
    let receipt_page ?before headers name =
      let query =
        match before with
        | None -> receipt_path name
        | Some seq -> receipt_path name ^ "?before_seq=" ^ string_of_int seq
      in
      let response = Candle_shop_receipts.For_testing.with_refreshed ~base_path
          (fun () -> get ~router ~headers query) in
      check int "authorized historical read" 200 response.status;
      check string "private receipt cache policy" "no-store" (header response "cache-control");
      let open Yojson.Safe.Util in
      let payload = Yojson.Safe.from_string response.body in
      check string "buyer" name (payload |> member "keeper" |> to_string);
      payload in
    let receipts headers name =
      Yojson.Safe.Util.(receipt_page headers name |> member "receipts" |> to_list) in
    let cold = get ~router ~headers:operator (receipt_path keeper) in
    check int "cold projection is unavailable" 503 cold.status;
    check string "cold cannot look like an empty history" "candle_receipts_rebuilding"
      Yojson.Safe.Util.(Yojson.Safe.from_string cold.body |> member "error" |> to_string);
    check bool "no ledger means no purchases" true (receipts operator keeper = []);
    Candle_shop_receipts.For_testing.with_refreshed ~base_path (fun () ->
      append ([ E.Half_life_set Candle_decay.Off
              ; E.Granted { keeper; amount_milli = 100; reason = "receipt fixture" }
              ; purchase keeper crown 10
              ; E.Gifted_item { from_keeper = keeper; to_keeper = other; item = crown }
              ; purchase keeper crown 7
              ; E.Equipped { keeper; slot = Keeper_portrait_item.Head; choice = E.Item crown }
              ; purchase other lantern 0 ]
              @ List.init 501 (fun _ -> E.Half_life_set Candle_decay.Off));
      (* A writer may have committed without this reader's append observer. *)
      let stale = get ~router ~headers:operator (receipt_path keeper) in
      check int "new ledger rows make the old empty projection stale" 503 stale.status;
      check string "a stale projection signals catch-up" "candle_receipts_rebuilding"
        Yojson.Safe.Util.(Yojson.Safe.from_string stale.body |> member "error" |> to_string));
    let row seq item amount =
      `Assoc ["seq", `Int seq; "at", Candle_time.to_yojson at; "item", `String item;
               "amount_milli", `String amount] in
    check bool "same-second repurchase keeps each debit beyond the recent history window" true
      (receipts operator keeper = [ row 5 "crown" "7"; row 3 "crown" "10" ]);
    check bool "free purchase is a receipt; receiving a gift is not" true
      (receipts person other = [ row 7 "lantern" "0" ]);
    check int "operator cannot read private person's purchases" 403
      (get ~router ~headers:operator (receipt_path other)).status;
    check int "person cannot read operator's purchases" 403
      (get ~router ~headers:person (receipt_path keeper)).status;
    check int "precondition rejects another workspace" 409
      (get ~router ~headers:operator
         (receipt_path keeper ^ "?expected_base_path=/elsewhere&expected_masc_root=/elsewhere/.masc")).status;
    append
      (List.init 45 (fun i ->
         [ E.Gifted_item { from_keeper = keeper; to_keeper = "gift-" ^ string_of_int i; item = crown }
         ; purchase keeper crown 0 ])
       |> List.concat);
    let open Yojson.Safe.Util in
    let purchase_rows page = page |> member "receipts" |> to_list in
    let seq row = row |> member "seq" |> to_int in
    let first = receipt_page operator keeper in
    let cursor = first |> member "next_before_seq" |> to_int in
    let second = receipt_page ~before:cursor operator keeper in
    check int "first page is bounded" 40 (List.length (purchase_rows first));
    check (list int) "the exclusive cursor returns the seven older purchases"
      [518; 516; 514; 512; 510; 5; 3] (List.map seq (purchase_rows second));
    check bool "last page has no cursor" true (second |> member "next_before_seq" = `Null);
    check int "invalid cursor is refused before a ledger read" 400
      (get ~router ~headers:operator (receipt_path keeper ^ "?before_seq=0")).status;
    check int "ambiguous continuation is refused" 400
      (get ~router ~headers:operator (receipt_path keeper ^ "?before_seq=9&before_seq=7")).status;
    append [ purchase keeper crown 1 ];
    check int "impossible duplicate ownership is not a receipt" 503
      (Candle_shop_receipts.For_testing.with_refreshed ~base_path
         (fun () -> get ~router ~headers:operator (receipt_path keeper))).status)
;;

let test_router_leaves_keeper_metadata_untouched () =
  with_router (fun ~config ~fx router ->
    let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let meta = Keeper_types_profile.keeper_meta_path config keeper in
    let before = file_state meta in
    check int "drawn" 200 (get ~router ~headers (path ~size:"64" keeper)).status;
    check int "drawn again" 200 (get ~router ~headers (path ~size:"80" keeper)).status;
    check bool "metadata bytes, time and inode unchanged" true (before = file_state meta);
    let unreadable = "portrait-http-garbled" in
    let garbled = Keeper_types_profile.keeper_meta_path config unreadable in
    Out_channel.with_open_bin garbled (fun channel -> Out_channel.output_string channel "{ not json");
    let garbled_before = file_state garbled in
    check int "a file that does not decode is still present" 200
      (get ~router ~headers (path ~size:"64" unreadable)).status;
    check bool "and is not rewritten" true (garbled_before = file_state garbled))

let test_directives_bind_full_workspace_before_effects () =
  with_router ~install_owners:true (fun ~config ~fx router ->
    let headers =
      Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
    in
    let foreign_base = Filename.temp_dir "aaa-foreign-directive-workspace" "" in
    let foreign_meta = require_ok Fun.id
      (Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String keeper])) in
    let foreign = Keeper_registry.For_testing.register ~base_path:foreign_base keeper foreign_meta in
    Fun.protect ~finally:(fun () ->
      Keeper_registry.For_testing.unregister ~base_path:foreign_base keeper;
      Fs_compat.remove_tree foreign_base) (fun () ->
    let base = Unix.realpath config.base_path
    and root = Unix.realpath (Workspace.masc_dir config) in
    let expected base root = `Assoc ["base_path", `String base; "masc_root", `String root] in
    let directive = "/api/v1/keepers/" ^ keeper ^ "/directive" in
    let body action fields = `Assoc
      (["action", `String action]
       @ (if action = "resume" then ["operator_operation_id", `String "workspace-bound-resume"]
          else []) @ fields) in
    let meta_path = Keeper_types_profile.keeper_meta_path config keeper in
    let before = file_state meta_path in
    (* These requests must be refused before owner messages, durable pause
       or resume receipts can happen. *)
    let before_files = Sys.readdir (Filename.dirname meta_path) |> Array.to_list |> List.sort String.compare in
    check int "non-object directive request refused" 400
      (post ~router ~headers directive (`List [])).status;
    List.iter (fun action ->
      List.iter (fun (label, status, fields) ->
        let response = post ~router ~headers directive (body action fields) in
        check int (label ^ " " ^ action) status response.status;
        check bool "workspace refusal leaves metadata unchanged" true
          (before = file_state meta_path))
        [ "changed root", 409, ["expected_workspace", expected base (root ^ "/other-store")]
        ; "changed base", 409, ["expected_workspace", expected (base ^ "/other") root]
        ; "partial identity", 400, ["expected_workspace", `Assoc ["base_path", `String base]]
        ; "duplicate identity", 400, ["expected_workspace", expected base root; "expected_workspace", expected base root]
        ; "non-object identity", 400, ["expected_workspace", `Null] ])
      ["pause"; "resume"; "wakeup"];
    check (list string) "workspace refusals create no Keeper files" before_files
      (Sys.readdir (Filename.dirname meta_path) |> Array.to_list |> List.sort String.compare);
    check bool "refused directives never wake a same-name foreign lane" false
      (Keeper_wake_flag.get foreign.fiber_wakeup);
    (* The matching pair still reaches the existing pause/resume owner path. *)
    let matching = ["expected_workspace", expected base root] in
    let module Reservation = Keeper_lifecycle_reservation in
    let token =
      match Reservation.acquire ~base_path:config.base_path ~keeper_name:keeper ~purpose:Paused_work_disposition with
      | Ok token -> token
      | Error _ -> fail "could not reserve the test lane"
    in
    Fun.protect ~finally:(fun () -> check bool "released lane" true (Reservation.release token = Released)) (fun () ->
      List.iter (fun action ->
        check int "another lifecycle writer holds this lane" 409
          (post ~router ~headers directive (body action matching)).status)
        [ "pause"; "wakeup" ];
      check bool "no pause was written under another reservation" true (file_state meta_path = before);
      match require_ok Fun.id (Keeper_meta_store.read_meta config keeper) with
      | Some meta -> check bool "reservation protects the owner pause" false meta.paused
      | None -> fail "missing owner during reservation");
    let pause = post ~router ~headers directive (body "pause" matching) in
    check int "matching pause applies" 200 pause.status;
    let pause = Yojson.Safe.from_string pause.body in
    check bool "the pause reached the owner" true Yojson.Safe.Util.(pause |> member "committed" |> to_bool);
    check string "the lane is paused" "paused" Yojson.Safe.Util.(pause |> member "projection" |> to_string);
    let paused () =
      match require_ok Fun.id (Keeper_meta_store.read_meta config keeper) with
      | Some meta -> meta.paused
      | None -> fail "fixture Keeper disappeared" in
    check bool "owner was paused" true (paused ());
    let denied = post ~router ~headers directive (body "wakeup" matching) in
    check int "a paused Keeper reports no wake" 409 denied.status;
    check bool "denial did not signal the lane" false
      Yojson.Safe.Util.(Yojson.Safe.from_string denied.body |> member "signalled" |> to_bool);
    check bool "a wake cannot replace a resume" true (paused ());
    let foreign_paused = match Keeper_registry.get ~base_path:foreign_base keeper with
      | Some entry -> entry.meta.paused | None -> fail "foreign Keeper disappeared" in
    check bool "same-name foreign lane was not paused" false foreign_paused;
    check int "matching resume applies" 200
      (post ~router ~headers directive (body "resume" matching)).status;
    check bool "owner resumed" false (paused ());
    let local = match Keeper_registry.get ~base_path:config.base_path keeper with
      | Some entry -> entry | None -> fail "local Keeper registry entry disappeared" in
    Keeper_wake_flag.set local.fiber_wakeup false;
    Keeper_wake_flag.set foreign.fiber_wakeup false;
    let wake = post ~router ~headers directive (body "wakeup" matching) in
    check int "matching wakeup applies" 200 wake.status;
    check bool "the receipt confirms a signal" true
      Yojson.Safe.Util.(Yojson.Safe.from_string wake.body |> member "signalled" |> to_bool);
    check bool "wake signal reaches the requested workspace" true
      (Keeper_wake_flag.get local.fiber_wakeup);
    Keeper_registry.For_testing.unregister ~base_path:config.base_path keeper;
    let missing = post ~router ~headers directive (body "wakeup" matching) in
    check int "an unregistered Keeper cannot receive a wake" 404 missing.status;
    check bool "absence is not a scheduling success" false
      Yojson.Safe.Util.(Yojson.Safe.from_string missing.body |> member "ok" |> to_bool);
    let stored = post ~router ~headers directive (body "pause" matching) in
    check int "can still pause the owner without a lane" 200 stored.status;
    check string "the response distinguishes a durable pause from a live lane" "unregistered"
      Yojson.Safe.Util.(Yojson.Safe.from_string stored.body |> member "projection" |> to_string);
    check bool "owner remains paused until the next resume" true (paused ());
    check bool "same-name foreign lane is never signalled" false
      (Keeper_wake_flag.get foreign.fiber_wakeup)))

let test_pause_keeps_concurrent_phase () =
  let module Ksm = Keeper_state_machine in
  let verify (conditions : Ksm.conditions) =
    with_router ~install_owners:true (fun ~config ~fx router ->
      let headers = Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx in
      let base_path = config.Workspace.base_path in
      let entry = Option.get (Keeper_registry.get ~base_path keeper) in
      let phase = Ksm.derive_phase conditions in
      (match Keeper_registry.put_entry ~base_path keeper { entry with phase; conditions } with
       | Ok () -> ()
       | Error detail -> fail (Keeper_registry.registry_entry_validation_error_to_string detail));
      let response = post ~router ~headers ("/api/v1/keepers/" ^ keeper ^ "/directive")
        (`Assoc ["action", `String "pause"]) in
      check int "the pause reached the lane" 200 response.status;
      let body = Yojson.Safe.from_string response.body in
      check string "the receipt reports the simultaneous phase" (Ksm.phase_to_string phase)
        Yojson.Safe.Util.(body |> member "projection" |> to_string);
      let current = Option.get (Keeper_registry.get ~base_path keeper) in
      check bool "both the owner and lane retained the pause" true
        (current.meta.paused && current.conditions.operator_paused && current.phase = phase))
  in
  verify { Ksm.default_conditions with fiber_alive = true; stop_requested = true };
  verify { Ksm.default_conditions with restart_requested = true }

(* Hold the registered lane while the owner is joining it. A retry in
   this interval is the same durable operation as the initial request. *)
let test_lifecycle_workspace_before_dispatch () =
  with_router ~install_owners:true (fun ~config ~fx router ->
    let headers = Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx in
    let base_path = config.Workspace.base_path in
    let entry, read_current =
      match Keeper_registry.observe_current_owner ~base_path keeper with
      | Some observed -> observed
      | None -> fail "expected a healthy owner before testing workspace admission"
    in
    Keeper_wake_flag.set entry.fiber_wakeup false;
    let meta_path = Keeper_types_profile.keeper_meta_path config keeper in
    let before = file_state meta_path in
    let root = Unix.realpath (Workspace.masc_dir config)
    and base = Unix.realpath base_path in
    let workspace b r = "expected_workspace", `Assoc ["base_path", `String b; "masc_root", `String r] in
    let bound = workspace base root in
    let url action = "/api/v1/keepers/" ^ keeper ^ "/" ^ action in
    List.iter (fun action ->
      let payload = if action = "clear" then ["reason", `String "operator requested"] else [] in
      let send fields = post ~router ~headers (url action) (`Assoc (payload @ fields)) in
      List.iter (fun (label, status, fields) ->
        let reply = send fields in
        check int (action ^ " " ^ label) status reply.status;
        check bool "rejection has no positive receipt" false
          Yojson.Safe.Util.(Yojson.Safe.from_string reply.body |> member "ok" |> to_bool))
        [ "changed root", 409, [workspace base (root ^ "/changed")]
        ; "changed base", 409, [workspace (base ^ "/changed") root]
        ; "partial identity", 400, ["expected_workspace", `Assoc ["base_path", `String base]]
        ; "duplicate identity", 400, [bound; bound]
        ; "conflicting Keeper", 400, [bound; "name", `String "other"]
        ; "duplicate Keeper", 400, ["name", `String keeper; "name", `String keeper] ];
      check int "an invalid body is never treated as an omitted condition" 400
        (request ~router ~headers ~meth:"POST" ~body:"{" (url action)).status;
      check int "non-object input is not a command" 400
        (post ~router ~headers (url action) (`List [])).status;
      check bool "refusal leaves the same owner" true
        (Option.is_some (read_current ()));
      check bool "refusal leaves the owner state alone" true (file_state meta_path = before);
      check bool "refusal does not wake a turn" false (Keeper_wake_flag.get entry.fiber_wakeup))
      ["boot"; "shutdown"; "reset"; "clear"; "up"];
    (match Keeper_shutdown_store.list_for_keeper ~config ~keeper_name:keeper with
     | Ok operations -> check int "no shutdown admitted" 0 (List.length operations)
     | Error error -> fail (Keeper_shutdown_store.error_to_string error));
    check int "a matching condition does not bypass validation of clear options" 400
      (post ~router ~headers (url "clear")
        (`Assoc [bound; "reason", `String "new"; "preserve_system_prompt", `String "yes"])).status;
    check bool "a malformed clear cannot change metadata" true (file_state meta_path = before);
    let boot = post ~router ~headers (url "boot") (`Assoc [bound; "name", `String keeper]) in
    check int "correct workspace admits a live boot" 200 boot.status;
    check bool "the bound Keeper was actually woken" true (Keeper_wake_flag.get entry.fiber_wakeup))

let test_pending_shutdown_is_not_a_second_submission () =
  with_router ~install_owners:true (fun ~config ~fx router ->
    let headers = Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx in
    let base_path = config.Workspace.base_path in
    let entry = Option.get (Keeper_registry.get ~base_path keeper) in
    let previous = Keeper_process_switch.get () in
    Fun.protect ~finally:(fun () -> match previous with
      | None -> Keeper_process_switch.For_testing.clear ()
      | Some sw -> Keeper_process_switch.set sw) @@ fun () ->
    Eio.Switch.run @@ fun sw ->
    Masc_test_deps.with_server_root_switch ~sw @@ fun () ->
    Keeper_process_switch.set sw;
    let gate, release = Eio.Promise.create () in
    let cleanup _ =
      let dispatch event = match Keeper_registry.dispatch_event_exact entry event with
        | Ok _ -> ()
        | Error error -> fail (Keeper_state_machine.transition_error_to_string error)
      in
      dispatch Keeper_state_machine.Stop_requested;
      dispatch Keeper_state_machine.Drain_complete;
      match Keeper_registry.resolve_done entry ~source:"pending_shutdown_test" `Stopped with
      | Done_resolved _ -> Ok ()
      | Done_already_resolved _ -> Error "terminal delivered twice"
    in
    Fun.protect ~finally:(fun () -> Eio.Promise.resolve release ()) @@ fun () ->
    (match Keeper_lane.fork ~sw entry.lane ~cleanup
       ~run:(fun _ -> Eio.Cancel.protect (fun () -> Eio.Promise.await gate)) with
     | Ok () -> ()
     | Error error -> fail (Keeper_lane.start_error_to_string error));
    let stop expected body =
      let response = request ~router ~headers ~meth:"POST" ~body ("/api/v1/keepers/" ^ keeper ^ "/shutdown") in
      check int "shutdown accepted" 200 response.status;
      let body = Yojson.Safe.from_string response.body in
      check string "admission of this request" expected
        Yojson.Safe.Util.(body |> member "shutdown_status" |> to_string);
      Yojson.Safe.Util.(body |> member "operation_id" |> to_string)
    in
    let condition = `Assoc [
      "base_path", `String (Unix.realpath base_path);
      "masc_root", `String (Unix.realpath (Workspace.masc_dir config)) ] in
    let id = stop "submitted" (Yojson.Safe.to_string (`Assoc ["expected_workspace", condition])) in
    check bool "the first lane is still registered" true (Option.is_some (Keeper_registry.get ~base_path keeper));
    check string "a bodyless retry sees the same shutdown" id (stop "already_pending" "");
    match Keeper_shutdown_store.list_for_keeper ~config ~keeper_name:keeper with
    | Ok [operation] ->
      check string "the one committed operation" id
        (Keeper_shutdown_types.Operation_id.to_string operation.operation_id)
    | Ok _ -> fail "expected exactly one shutdown record"
    | Error error -> fail (Keeper_shutdown_store.error_to_string error))

let test_purchase_equip_and_remote_portrait () =
  with_router (fun ~config ~fx router ->
    let reader = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let operator = Masc_test_rbac_fixture.admin_headers fx in
    let base_path = config.Workspace.base_path in
    let runtime_path = Filename.concat base_path "portrait-test-runtime.toml" in
    Fs_compat.save_file runtime_path {|[runtime]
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
|};
    require_ok Fun.id (Runtime.init_default ~config_path:runtime_path);
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    if not (String.starts_with ~prefix:(base_path ^ Filename.dir_sep) keepers_dir) then fail "Keeper fixture escaped workspace";
    Fs_compat.mkdir_p keepers_dir;
    Fs_compat.save_file (Filename.concat keepers_dir (keeper ^ ".toml"))
      "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\ninstructions = \"portrait integration fixture\"\n";
    Candle_status.install_appraiser_check (fun () -> Ok ());
    let policy_path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path in
    if not (String.starts_with ~prefix:base_path policy_path) then fail "policy escaped fixture";
    Fs_compat.mkdir_p (Filename.dirname policy_path);
    let policy_text price = Printf.sprintf {|half_life = "off"
[payout]
weight_max = 1
deduction_rate = 0
deduction_floor = 1000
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
small = 1000
medium = 1000
large = 1000
epic = 1000
[shop.prices_milli]
crown = %d
beanie = %d
|} price price in
    Fs_compat.save_file policy_path (policy_text 200);
    let owner = require_ok Fun.id (Keeper_id.Keeper_name.of_string keeper) in
    let at = require_ok Fun.id (Candle_time.of_rfc3339 "2026-09-29T00:00:00Z") in
    let payment = require_ok Fun.id (Candle_payment.make ~distribution:{Candle_math.share_rounding=Candle_math.Largest_remainder;tie_break=Candle_math.Name_ascending;deduction_rounding=Candle_math.Floor}
      ~identity:{goal_id="portrait-goal";request_id="proof-request";verification_run_id="proof-run"}
      ~grade:(Option.get (Candle_grade.of_string "trivial")) ~total_milli:1000
      ~grade_trace:{run_id="grade";slot_id="appraiser"}
      ~relations:[{task_id="task";relation=Candle_appraisal.Related;trace={run_id="relation";slot_id="appraiser"}}]
      ~weights_trace:{run_id="weights";slot_id="appraiser"}
      ~weight_max:1 ~deduction_rate:0 ~deduction_floor:1000 ~overdue_hours:0 ~weights:[keeper,1]) in
    require_ok (Candle_ledger.update_error_to_string Fun.id)
      (Candle_ledger.update ~base_path (fun _ -> Ok (funding_rows at payment, ())));
    let starting = Keeper_portrait_look.equipment_of_name keeper in
    let id = match starting.head with
      | Keeper_portrait_look.Crown -> "beanie"
      | Keeper_portrait_look.Bare_head | Keeper_portrait_look.Bow
      | Keeper_portrait_look.Beanie | Keeper_portrait_look.Beret
      | Keeper_portrait_look.Sprout -> "crown" in
    let item = match Keeper_portrait_item.of_id id with Some item -> item | None -> fail "catalog item missing" in
    let expected = Keeper_portrait_item.preview item starting in
    let call ?(slot="head") item = Keeper_candle_tools.handle ~operation:Keeper_candle_tools.Equip
      ~base_path ~keeper_name:keeper ~keeper_names:(Ok []) ~tool_name:"keeper_candle_equip" ~start_time:(Tool_timing.start ())
      ~args:(`Assoc ["slot", `String slot;"item",`String item]) in
    let accepted = function Tool_result.Completed _ as result -> Tool_result.data result
      | other -> fail (Tool_result.message other) in
    let refused code = function
      | Tool_result.Failed _ as result ->
        check string "typed equip refusal code" code
          Yojson.Safe.Util.(Tool_result.data result |> member "error_code" |> to_string)
      | other -> fail ("expected refusal " ^ code ^ ": " ^ Tool_result.message other) in
    (* The tool reports every refusal as [equipment_refused]; the library call
       the tool makes names which rule refused it. *)
    let equip_directly slot = Candle_equipment.equip ~now:Time_compat.now ~base_path
      ~keeper:owner ~slot ~choice:(Candle_event.Item item) in
    let ledger_bytes () = Fs_compat.load_file (Candle_ledger.path ~base_path) in
    let initial = ledger_bytes () in
    refused "equipment_refused" (call id);
    (match equip_directly (Keeper_portrait_item.slot item) with
     | Error (Candle_equipment.Refused (Candle_balance.Unowned_equipment _)) -> ()
     | Error error -> fail ("unowned item refused for another reason: " ^ Candle_equipment.error_to_string error)
     | Ok _ -> fail "equipped without purchase");
    check string "refusal did not mutate ledger" initial (ledger_bytes ());
    check int "expected equipment does not authorize an unowned outfit" 409
      (get ~router ~headers:reader (bound_path ~size:"96" expected keeper)).status;
    check string "bound refusal does not equip or append" initial (ledger_bytes ());
    let before = get ~router ~headers:reader (path ~size:"160" keeper) in
    check int "starting portrait" 200 before.status;
    let before96 = get ~router ~headers:reader (path ~size:"96" keeper) in
    check int "starting 96px portrait" 200 before96.status;
    let credited = get ~router ~headers:operator (item_path keeper) in
    let credited_json = Yojson.Safe.from_string credited.body in
    check (option string) "ready HTTP account is bound to its authoritative Candle revision"
      (Candle_observe.account_revision (Candle_observe.read ~now:Time_compat.now ~base_path) ~keeper)
      (Some Yojson.Safe.Util.(credited_json |> member "account_revision" |> to_string));
    check string "Item balance is an exact decimal string" "1000"
      Yojson.Safe.Util.(credited_json |> member "balance_milli" |> to_string);
    let original_revision = Yojson.Safe.Util.(credited_json |> member "account_revision" |> to_string) in
    Fs_compat.save_file policy_path (policy_text 400);
    let changed_json = Yojson.Safe.from_string (get ~router ~headers:operator (item_path keeper)).body in
    let changed_revision = Yojson.Safe.Util.(changed_json |> member "account_revision" |> to_string) in
    check bool "price B changes actual response revision" false (original_revision = changed_revision);
    check (option string) "price B response uses the same current Candle view identity"
      (Candle_observe.account_revision (Candle_observe.read ~now:Time_compat.now ~base_path) ~keeper)
      (Some changed_revision);
    let changed_catalog = Yojson.Safe.Util.(changed_json |> member "catalog" |> to_list) in
    let changed_price = List.find (fun entry -> Yojson.Safe.Util.(entry |> member "id" |> to_string) = id) changed_catalog in
    check string "price B body is not mislabeled A" "400"
      Yojson.Safe.Util.(changed_price |> member "price_milli" |> to_string);
    Fs_compat.save_file policy_path (policy_text 200);
    let restored_json = Yojson.Safe.from_string (get ~router ~headers:operator (item_path keeper)).body in
    check string "price A after B restores only A revision" original_revision
      Yojson.Safe.Util.(restored_json |> member "account_revision" |> to_string);
    let catalog_json = Yojson.Safe.Util.(credited_json |> member "catalog" |> to_list) in
    let priced = List.find (fun entry ->
      Yojson.Safe.Util.(entry |> member "id" |> to_string) = id) catalog_json in
    check string "Item price is an exact decimal string" "200"
      Yojson.Safe.Util.(priced |> member "price_milli" |> to_string);
    (let account_json = item_account credited in
     let open Yojson.Safe.Util in
     check string "Item view status is ready" "ready" (account_json |> member "status" |> to_string);
     check string "Item view reads credited balance" "1000"
       (account_json |> member "balance_milli" |> to_string);
     check int "Item view reads full catalog" (List.length Keeper_portrait_item.all)
       (account_json |> member "catalog" |> to_list |> List.length);
     check int "Item view starts without purchases" 0
       (account_json |> member "owned_items" |> to_list |> List.length));
    let roster_portrait () =
      let roster = Gate_roster_observations.add
        ~candle:(Candle_observe.read ~now:Time_compat.now ~base_path) ~config
        (`Assoc ["keepers", `List [`Assoc ["name", `String keeper]]]) in
      let rows = Yojson.Safe.Util.(roster |> member "keepers" |> to_list) in
      match rows with
      | [row] -> require_ok Fun.id (Keeper_portrait_equipment.reading_of_json
          Yojson.Safe.Util.(member "portrait" row))
      | _ -> fail "the gate roster lost the Keeper row" in
    check bool "the gate roster supplies the starting portrait" true
      (roster_portrait () = Keeper_portrait_equipment.Ready starting);
    ignore (require_ok Candle_shop.error_to_string
      (Candle_shop.purchase ~now:(fun () -> 1790640000.) ~base_path ~keeper:owner ~item));
    let receipts_path = "/api/v1/keepers/" ^ keeper ^ "/shop-receipts" in
    let fetch_receipts () =
      Candle_shop_receipts.For_testing.with_refreshed ~base_path
        (fun () -> get ~router ~headers:operator receipts_path)
    in
    let first_receipts = fetch_receipts () in
    check int "bought receipt available" 200 first_receipts.status;
    check bool "exactly one charge in confirmed history" true
      (Yojson.Safe.Util.(Yojson.Safe.from_string first_receipts.body |> member "receipts" |> to_list)
       |> List.length = 1);
    check bool "a repeated purchase is refused" true
      (Result.is_error (Candle_shop.purchase ~now:(fun () -> 1790640000.) ~base_path ~keeper:owner ~item));
    check string "failed retry leaves receipt bytes unchanged" first_receipts.body
      (fetch_receipts ()).body;
    check string "purchase alone does not equip" before.body (get ~router ~headers:reader (path ~size:"160" keeper)).body;
    (let purchased_json = item_account (get ~router ~headers:operator (item_path keeper)) in
     let open Yojson.Safe.Util in
     check string "purchased account status is ready" "ready"
       (purchased_json |> member "status" |> to_string);
     check string "Item view reads debit" "800"
       (purchased_json |> member "balance_milli" |> to_string);
     check bool "Item view reads purchase" true
       (List.mem id (purchased_json |> member "owned_items" |> to_list |> List.map to_string)));
    check string "purchase alone does not equip" before96.body (get ~router ~headers:reader (path ~size:"96" keeper)).body;
    let purchased = ledger_bytes () in
    refused "equipment_refused" (call ~slot:"face" id);
    (match equip_directly Keeper_portrait_item.Face with
     | Error (Candle_equipment.Refused (Candle_balance.Wrong_equipment_slot _)) -> ()
     | Error error -> fail ("wrong slot refused for another reason: " ^ Candle_equipment.error_to_string error)
     | Ok _ -> fail "head item equipped into face slot");
    check string "wrong-slot refusal does not append" purchased (ledger_bytes ());
    let equipped = accepted (call id) in
    check bool "first choice changed" true Yojson.Safe.Util.(equipped |> member "changed" |> to_bool);
    check bool "operator metadata exposes fresh equipped portrait" true
      (roster_portrait () = Keeper_portrait_equipment.Ready expected);
    let after = get ~router ~headers:reader ~if_none_match:(header before "etag") (path ~size:"160" keeper) in
    check int "old tag does not conceal equipped item" 200 after.status;
    check bool "actual HTTP PNG changed" false (before.body = after.body);
    let refused = get ~router ~headers:reader ~if_none_match:"*" (bound_path ~size:"96" starting keeper) in
    check int "pending A read refuses current B even with a held tag" 409 refused.status;
    check bool "mismatch publishes no PNG" false (String.starts_with ~prefix:png_signature refused.body);
    let bound = get ~router ~headers:reader (bound_path ~size:"96" expected keeper) in
    check int "matching equipment publishes current B" 200 bound.status;
    check string "equipment-bound portrait revalidates" "private, no-cache" (header bound "cache-control");
    check string "equipment-bound portrait varies on credentials" "Cookie, Authorization" (header bound "vary");
    check string "bound and unbound B share actual PNG"
      (get ~router ~headers:reader (path ~size:"96" keeper)).body bound.body;
    check int "matching equipment preserves 304" 304
      (get ~router ~headers:reader ~if_none_match:(header bound "etag") (bound_path ~size:"96" expected keeper)).status;
    let stable = ledger_bytes () in
    let same = accepted (call id) in
    check bool "same choice is a no-op" false Yojson.Safe.Util.(same |> member "changed" |> to_bool);
    check string "same choice does not append" stable (ledger_bytes ());
    Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
    let public_roster () =
      let response = get ~router ~headers:operator "/api/v1/gate/keepers?detailed=true" in
      check int "operator roster succeeds" 200 response.status;
      Yojson.Safe.from_string response.body in
    let roster = public_roster () in
    let runtime_rows = Yojson.Safe.Util.(roster |> member "keepers" |> to_list) in
    check bool "public roster has no metadata error rows" true
      (List.for_all (fun row -> Yojson.Safe.Util.member "error" row = `Null) runtime_rows);
    (* Clients compute Candle amounts from the roster's decay basis;
       at the wallet's last event nothing has decayed yet. *)
    check string "roster candle status is ready" "ready"
      Yojson.Safe.Util.(roster |> member "candle" |> member "status" |> to_string);
    let basis = Yojson.Safe.Util.member "candle_decay" roster in
    let basis_amount name = Yojson.Safe.Util.(basis |> member name |> to_string) in
    let wallets = Yojson.Safe.Util.(
      basis |> member "keepers" |> to_list
      |> List.map (fun row ->
        row |> member "name" |> to_string, row |> member "amount_milli" |> to_string)) in
    check (option string) "the decay basis holds the wallet from the same ledger reading"
      (Some "800") (List.assoc_opt keeper wallets);
    check string "actual paid amount is issued" "1000" (basis_amount "issued_milli");
    check string "purchase burns only its price" "200" (basis_amount "burned_milli");
    let reading = match runtime_rows with
      | [row] ->
        require_ok Fun.id (Keeper_portrait_equipment.reading_of_json (Yojson.Safe.Util.member "portrait" row))
      | _ -> fail "expected one healthy Keeper runtime row" in
    check bool "public roster preserves equipped input" true
      (reading = Keeper_portrait_equipment.Ready expected);
    check bool "restart-style replay preserves current equipment" true
      (require_ok Fun.id (Candle_equipment.reader ~now:Time_compat.now ~base_path () ~keeper) = expected);
    ignore (accepted (call "default"));
    check string "Default restores exact starting PNG" before.body (get ~router ~headers:reader (path ~size:"160" keeper)).body;
    let restored = get ~router ~headers:reader (bound_path ~size:"96" starting keeper) in
    check int "A after B after A accepts only matching A" 200 restored.status;
    check string "restored bound A is never the B PNG" before96.body restored.body;
    let account = require_ok Candle_shop.error_to_string (Candle_shop.account ~now:Time_compat.now ~base_path ~keeper:owner) in
    check int "equipping spends no Candle" 800 account.balance_milli;
    check bool "reset preserves purchase ownership" true (List.mem item account.owned_items);
    Test_file_fixture.append_bytes (Candle_ledger.path ~base_path) "{partial";
    let corrupt = ledger_bytes () in
    check int "unreadable ledger refuses a cached portrait" 503 (get ~router ~headers:reader (path ~size:"160" keeper)).status;
    check int "unreadable ledger refuses a cached portrait" 503 (get ~router ~headers:reader (path ~size:"96" keeper)).status;
    check int "unreadable authority refuses a bound cached portrait" 503
      (get ~router ~headers:reader (bound_path ~size:"96" starting keeper)).status;
    check int "unreadable ledger refuses an Item account" 503
      (get ~router ~headers:operator (item_path keeper)).status;
    (match roster_portrait () with
     | Keeper_portrait_equipment.Unavailable _ -> ()
     | Keeper_portrait_equipment.Ready _ -> fail "dashboard hid unreadable authority with cached gear");
    let damaged_roster = public_roster () in
    let damaged_rows = Yojson.Safe.Util.(damaged_roster |> member "keepers" |> to_list) in
    check bool "currency failure does not invent a Keeper metadata error" true
      (List.for_all (fun row -> Yojson.Safe.Util.member "error" row = `Null) damaged_rows);
    let damaged_candle = Yojson.Safe.Util.member "candle" damaged_roster in
    check string "damaged ledger reports disabled candle" "disabled"
      Yojson.Safe.Util.(damaged_candle |> member "status" |> to_string);
    check bool "ledger error is observable" true
      (String.length Yojson.Safe.Util.(damaged_candle |> member "reason" |> to_string) > 0);
    (match runtime_rows, damaged_rows with
     | [before], [row] ->
       let open Yojson.Safe.Util in
       check bool "Keeper lifecycle reading survives currency failure" true
         (member "phase" before = member "phase" row
          && member "health" before = member "health" row
          && member "keepalive_running" before = member "keepalive_running" row)
     | _ -> fail "currency failure hid the healthy Keeper");
    check string "portrait read does not truncate damaged ledger" corrupt (ledger_bytes ()))

(* A pool of one worker behind both references, as the server installs one.
   An answer computed as a [Pool_work] goes by [Executor_pool_ref]. *)
let with_worker env f =
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
    Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool) f)

let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job -> String.ends_with ~suffix (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

(* These reads open files and parse them whole. Each is one worker job, and
   the answer it writes is the one the request's fiber writes without a pool. *)
let test_keeper_reads_are_answered_on_a_worker () =
  with_router_env (fun ~env ~config ~fx router ->
    let headers = Masc_test_rbac_fixture.admin_headers fx in
    let turn = "turn-1" ^ Keeper_types_support.raw_trace_file_extension in
    let trace_dir = Keeper_types_support.keeper_raw_trace_dir config keeper in
    Fs_compat.mkdir_p trace_dir;
    Fs_compat.save_file (Filename.concat trace_dir turn)
      {|{"seq":1,"record_type":"run_started","session_id":"trace-1"}
{"seq":2,"record_type":"run_finished","session_id":"trace-1"}
|};
    let read suffix = get ~router ~headers ("/api/v1/keepers/" ^ keeper ^ suffix) in
    List.iter (fun (suffix, status, handler) ->
      let on_fiber = read suffix in
      check int (suffix ^ " status") status on_fiber.status;
      let before = pool_jobs_named handler in
      let on_worker = with_worker env (fun () -> read suffix) in
      check int (suffix ^ " is one worker job") (before + 1) (pool_jobs_named handler);
      check int (suffix ^ " keeps its status") on_fiber.status on_worker.status;
      check string (suffix ^ " keeps its answer") on_fiber.body on_worker.body)
      [ "/raw-traces", 200, "Server_dashboard_http_keeper_trace_reads.handle_raw_traces_get"
      ; "/raw-trace?file=" ^ turn, 200,
        "Server_dashboard_http_keeper_trace_reads.handle_raw_trace_get"
      ; "/raw-trace?file=turn-2.jsonl", 404,
        "Server_dashboard_http_keeper_trace_reads.handle_raw_trace_get"
      ; "/items", 200, "Server_dashboard_http_keeper_items.handle_get"
      ; "/items?expected_workspace=/elsewhere", 409,
        "Server_dashboard_http_keeper_items.handle_get" ])

let () =
  run "Keeper portrait HTTP"
    [ "answer",
      [ test_case "route is exact" `Quick test_route_is_exact
      ; test_case "default and requested size" `Quick test_size_and_default
      ; test_case "bad sizes are refused, not clamped" `Quick test_bad_sizes_are_refused_not_clamped
      ; test_case "name, size, presence, in that order" `Quick test_order_of_checks
      ; test_case "same name, same bytes" `Quick test_same_name_same_bytes
      ; test_case "a held tag is answered without drawing" `Quick test_a_held_tag_is_answered_without_drawing
      ; test_case "tags follow build, name and size" `Quick test_tags_follow_build_name_and_size
      ; test_case "unscoped tags follow the bytes" `Quick test_unscoped_tags_follow_the_bytes
      ; test_case "cache stays within its byte budget" `Quick test_cache_keeps_drawings_within_its_budget
      ; test_case "equipment wire changes actual PNG and cache identity" `Quick test_equipment_wire_and_cache
      ; test_case "expected equipment is checked once before tags/cache" `Quick test_expected_equipment_precedes_tags_and_cache
      ; test_case "account identity binds facts, not natural decay" `Quick test_account_revision_binds_facts_not_decay_clock ]
    ; "router",
      [ test_case "preview preserves current equipment" `Quick test_router_preview_is_read_only
      ; test_case "style selects the PNG and its validator" `Quick test_router_art_styles
      ; test_case "landscapes follow style, try-on and observed equipment" `Quick test_router_landscapes
      ; test_case "PNG with a strong tag and 304" `Quick test_router_serves_png_with_a_strong_tag
      ; test_case "400 and 404" `Quick test_router_refusals
      ; test_case "Gate operator revisions bypass shared metadata cache" `Quick test_gate_account_revision_uses_current_candle_reading
      ; test_case "Gate uses one Candle observation per admin response" `Quick
          test_gate_uses_one_candle_observation_per_admin_response
      ; test_case "a named Gate roster read keeps auth and Candle projection" `Quick
          test_gate_named_roster_reads_one_keeper_with_auth
      ; test_case "Gate continues the detailed roster in the same projection" `Quick
          test_gate_roster_continuation
      ; test_case "fresh Gate roster keeps cache, auth and workspace boundaries" `Quick
          test_gate_fresh_roster_bypasses_cache_with_auth_and_workspace
      ; test_case "joined gift window receipts and access" `Quick test_gift_windows
      ; test_case "the router needs a read token" `Quick test_router_needs_a_read_token
      ; test_case "historical shop receipts remain scoped to committed purchases" `Quick test_shop_receipt_history
      ; test_case "GET leaves keeper metadata untouched" `Quick test_router_leaves_keeper_metadata_untouched
      ; test_case "Keeper reads are answered on a worker" `Quick test_keeper_reads_are_answered_on_a_worker
      ; test_case "directives bind full workspace before effects" `Quick test_directives_bind_full_workspace_before_effects
      ; test_case "pause preserves draining and restarting phases" `Quick test_pause_keeps_concurrent_phase
      ; test_case "lifecycle binds both workspace paths before dispatch" `Quick test_lifecycle_workspace_before_dispatch
      ; test_case "a repeated shutdown joins the registered operation" `Quick test_pending_shutdown_is_not_a_second_submission ]
    (* The shared-ledger fixture case runs once under "router-ledger-export"; do not duplicate it here. *)
    (* A suite of its own for the remote TUI consumer: it selects by suite
       name, so a fixture case inserted into "router" can no longer silently
       re-aim the consumer at the wrong case. *)
    ; "router-ledger-export",
      [ test_case "purchase equip reset and remote portrait share one ledger"
          `Quick test_purchase_equip_and_remote_portrait ] ]
