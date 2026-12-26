(** Log.Ring live-window bounds (feature-matrix Log row, 08-17 audit).

    The ring retains only the last [capacity] sequences, so a query
    that comes back empty is ambiguous without bounds: "never
    happened" and "evicted from the window" look identical. These
    tests pin the [bounds] contract and its ride-along on the
    dashboard logs response:

      1. Below capacity: [start_seq = 0], [dropped_before = false].
      2. Past capacity: [start_seq = total - capacity],
         [dropped_before = true], and a [since_seq] query below
         [start_seq] returning nothing coincides with bounds that
         SAY the window is cut.
      3. The dashboard logs JSON carries the [ring] object verbatim. *)

open Masc

let emit_n n =
  for i = 1 to n do
    Log.Misc.info "ring-bounds filler %d" i
  done

let test_bounds_below_capacity () =
  let before = Log.Ring.bounds () in
  emit_n 10;
  let b = Log.Ring.bounds () in
  Alcotest.(check int) "total grew by 10" (before.Log.Ring.total + 10) b.Log.Ring.total;
  if b.Log.Ring.total <= Log.Ring.capacity then begin
    Alcotest.(check int) "start_seq is 0 below capacity" 0 b.Log.Ring.start_seq;
    Alcotest.(check bool) "nothing dropped below capacity" false
      b.Log.Ring.dropped_before
  end

let test_bounds_past_capacity () =
  emit_n (Log.Ring.capacity + 50);
  let b = Log.Ring.bounds () in
  Alcotest.(check bool) "past capacity: dropped_before" true
    b.Log.Ring.dropped_before;
  Alcotest.(check int) "start_seq = total - capacity"
    (b.Log.Ring.total - Log.Ring.capacity)
    b.Log.Ring.start_seq;
  (* A query pinned entirely below the window returns nothing — and the
     bounds are what tell the operator why. *)
  let below = max 0 (b.Log.Ring.start_seq - 10) in
  let entries =
    Log.Ring.recent ~limit:5 ~since_seq:below
      ~before_seq:(max 1 (b.Log.Ring.start_seq - 1)) ()
  in
  Alcotest.(check int) "window below start_seq is empty" 0 (List.length entries)

let member name = function
  | `Assoc fields -> List.assoc name fields
  | _ -> Alcotest.fail "logs json is not an object"

let test_dashboard_logs_json_carries_ring_bounds () =
  let base_dir =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-ring-bounds-%06x" (Random.bits ()))
  in
  let config = Workspace.default_config base_dir in
  let bounds = Log.Ring.bounds () in
  let json =
    Server_dashboard_logs_json.build ~config ~limit:5 ~level_filter:"all"
      ~applied_level:Log.Info ~min_level:0 ~module_filter:"" ~since_seq:None
      ~before_seq:None ~categories:None ~exclude_categories:None
      ~ring_bounds:bounds []
  in
  match member "ring" json with
  | `Assoc ring ->
    Alcotest.(check int) "ring.start_seq"
      bounds.Log.Ring.start_seq
      (match List.assoc "start_seq" ring with
       | `Int i -> i
       | _ -> Alcotest.fail "start_seq not an int");
    Alcotest.(check int) "ring.total"
      bounds.Log.Ring.total
      (match List.assoc "total" ring with
       | `Int i -> i
       | _ -> Alcotest.fail "total not an int");
    Alcotest.(check bool) "ring.dropped_before"
      bounds.Log.Ring.dropped_before
      (match List.assoc "dropped_before" ring with
       | `Bool b -> b
       | _ -> Alcotest.fail "dropped_before not a bool")
  | _ -> Alcotest.fail "ring field missing or not an object"

let newest_seq () =
  match Log.Ring.recent ~limit:1 () with
  | entry :: _ -> entry.Log.Ring.seq
  | [] -> Alcotest.fail "the ring is empty right after a write"

let seqs entries = List.map (fun (entry : Log.Ring.entry) -> entry.seq) entries

(* #30305: a kind that logs once an hour next to a tool line five times a
   second never reaches a 200-entry slice; the selector has to choose before
   the limit counts. *)
let test_category_selector_reaches_past_the_slice () =
  Log.Misc.info ~category:Log.Directive "ring-category directive";
  let directive = newest_seq () in
  for i = 1 to 300 do
    Log.Misc.info ~category:Log.Tool "ring-category tool %d" i
  done;
  Alcotest.(check bool) "the unfiltered 200-entry slice misses the directive" false
    (List.mem directive (seqs (Log.Ring.recent ~limit:200 ~module_filter:"Misc" ())));
  let directives =
    Log.Ring.recent ~limit:200 ~module_filter:"Misc"
      ~categories:[ Log.Category Log.Directive ] ()
  in
  Alcotest.(check bool) "the directive selector finds it" true
    (List.mem directive (seqs directives));
  Alcotest.(check bool) "every kept entry is a directive" true
    (List.for_all
       (fun (entry : Log.Ring.entry) -> entry.category = Some Log.Directive)
       directives)

let test_uncategorized_and_exclusion_selectors () =
  Log.Misc.info "ring-category plain";
  let plain = newest_seq () in
  Log.Misc.info ~category:Log.Fsm "ring-category fsm";
  let fsm = newest_seq () in
  let since_seq = plain - 1 in
  Alcotest.(check (list int)) "uncategorized keeps the entry with no category"
    [ plain ]
    (seqs (Log.Ring.recent ~since_seq ~categories:[ Log.Uncategorized ] ()));
  Alcotest.(check (list int)) "excluding fsm drops the fsm entry" [ plain ]
    (seqs
       (Log.Ring.recent ~since_seq ~exclude_categories:[ Log.Category Log.Fsm ] ()));
  Alcotest.(check (list int)) "excluding uncategorized drops the plain entry"
    [ fsm ]
    (seqs (Log.Ring.recent ~since_seq ~exclude_categories:[ Log.Uncategorized ] ()))

let test_category_param_reads_a_closed_list () =
  let read target =
    Server_logs_query.category_selectors_param
      (Httpun.Request.create ~headers:(Httpun.Headers.of_list []) `GET target)
      "category"
  in
  Alcotest.(check bool) "names become selectors in order" true
    (read "/api/v1/dashboard/logs?category=tool,uncategorized"
     = Ok (Some [ Log.Category Log.Tool; Log.Uncategorized ]));
  Alcotest.(check bool) "an absent key reads as no filter" true
    (read "/api/v1/dashboard/logs" = Ok None);
  Alcotest.(check bool) "an unknown name is refused" true
    (read "/api/v1/dashboard/logs?category=tool,provider" = Error "provider")

(* A cursor that does not read, taken for none, gives the newest page again to
   a reader that pages backwards. *)
let test_a_number_that_does_not_read_is_refused () =
  let read query =
    Server_logs_query.of_request
      (Httpun.Request.create ~headers:(Httpun.Headers.of_list []) `GET
         ("/api/v1/dashboard/logs?" ^ query))
  in
  List.iter
    (fun query -> Alcotest.(check bool) query true (Result.is_error (read query)))
    [ "before_seq=abc"; "since_seq=12x"; "limit=1O0" ];
  match read "before_seq=40&since_seq=-1" with
  | Error _ -> Alcotest.fail "numbers that read are refused"
  | Ok query ->
    Alcotest.(check (option int)) "the cursor" (Some 40)
      query.Server_logs_query.before_seq;
    Alcotest.(check (option int)) "below zero is no cursor" None
      query.Server_logs_query.since_seq

(* #51304: a reader that follows the ring from another domain, the way the
   log stream does: it takes [bounds], reads the entries between its cursor
   and [total], and moves the cursor to [total - 1]. Every sequence in that
   window has to come back once, in order. An entry of another sequence in
   the window is a row from [capacity] entries ago; a missing sequence is a
   row the follower never gets, because its cursor has moved past it. *)
let follow_writer_domains = 2
let follow_entries_per_writer = 100_000

type follow_break = { after : int; upto : int; got : int list }

let test_follower_on_another_domain_gets_every_sequence_once () =
  let writing = Atomic.make follow_writer_domains in
  let writers =
    List.init follow_writer_domains (fun writer ->
      Domain.spawn (fun () ->
        for i = 1 to follow_entries_per_writer do
          Log.Misc.info "ring-follow %d-%d" writer i
        done;
        Atomic.decr writing))
  in
  let rounds = ref 0 in
  let breaks = ref 0 in
  let first_break = ref None in
  let rec follow after =
    let last_round = Atomic.get writing = 0 in
    let upto = (Log.Ring.bounds ()).total in
    let got =
      seqs
        (Log.Ring.recent ~limit:Log.Ring.capacity ~since_seq:after ~before_seq:upto
           ~order:`Oldest_first ())
    in
    (* A round whose oldest sequence the writers evicted, or were evicting,
       while it read says nothing: those rows are gone from the ring. *)
    if after + 1 > (Log.Ring.bounds ()).start_seq then begin
      incr rounds;
      let want = List.init (upto - 1 - after) (fun k -> after + 1 + k) in
      if got <> want then begin
        incr breaks;
        match !first_break with
        | None -> first_break := Some { after; upto; got }
        | Some _ -> ()
      end
    end;
    if not last_round then follow (upto - 1)
  in
  follow ((Log.Ring.bounds ()).total - 1);
  List.iter Domain.join writers;
  match !first_break with
  | None -> ()
  | Some { after; upto; got } ->
    Alcotest.failf
      "%d of %d rounds broke; first: cursor %d, total %d, wanted %d..%d, got [%s]"
      !breaks !rounds after upto (after + 1) (upto - 1)
      (String.concat "; " (List.map string_of_int got))

(* One installation's rows come from the daily files the sink writes, so the
   dashboard can show them after the ring has moved on or the server has
   restarted. They are matched on the top-level [details.installation_id]. *)
let worker_row ~seq ~level ~message details : Log.Ring.entry =
  { seq
  ; ts = Printf.sprintf "2026-12-05T00:00:%02dZ" seq
  ; level
  ; source = Log.Structured
  ; module_name = "LaneAddon"
  ; keeper_name = Some "system"
  ; turn_id = None
  ; message
  ; details
  ; category = None
  ; diagnostic_kind = None
  ; diagnostic_recorded = true
  }

let for_installation id = `Assoc [ "installation_id", `String id; "stream", `String "stderr" ]

let write_day dir date entries =
  let channel = open_out_bin (Log.Ring.log_file_path dir date) in
  List.iter
    (fun entry ->
      output_string channel (Yojson.Safe.to_string (Log.Ring.entry_to_json entry));
      output_char channel '\n')
    entries;
  close_out channel

let fresh_logs_dir name = Filename.temp_dir (Printf.sprintf "masc-test-%s-" name) ""

let read_rows ~dir ~now ?(limit = 10) ?(min_level = 0) installation =
  match
    Server_logs_query.read_installation_rows ~logs_dir:dir ~now ~installation ~limit ~min_level
  with
  | Ok rows -> rows
  | Error message -> Alcotest.failf "reading %s failed: %s" installation message

let installation_messages ~dir ~now ?limit ?min_level installation =
  List.map
    (fun (entry : Log.Ring.entry) -> entry.message)
    (read_rows ~dir ~now ?limit ?min_level installation).entries

let test_installation_rows_from_daily_files () =
  let dir = fresh_logs_dir "installation-rows" in
  let now = Unix.gettimeofday () in
  let nested_other =
    `Assoc
      [ "installation_id", `String "dos-machine"
      ; "upstream", `Assoc [ "installation_id", `String "browser-ego" ]
      ]
  in
  let escaped = "odd \"id\" \\ é" in
  write_day dir (Log.format_utc_date_of (now -. 86_400.))
    [ worker_row ~seq:1 ~level:Log.Info ~message:"browser-ego: a" (for_installation "browser-ego")
    ; worker_row ~seq:2 ~level:Log.Info ~message:"dos-machine: b" (for_installation "dos-machine")
    ];
  write_day dir (Log.format_utc_date_of now)
    [ worker_row ~seq:3 ~level:Log.Warn ~message:"browser-ego: c" (for_installation "browser-ego")
    ; worker_row ~seq:4 ~level:Log.Info ~message:"nested upstream" nested_other
    ; worker_row ~seq:5 ~level:Log.Debug ~message:"browser-ego: e" (for_installation "browser-ego")
    ; worker_row ~seq:6 ~level:Log.Info ~message:"browser-ego-2: f" (for_installation "browser-ego-2")
    ; worker_row ~seq:7 ~level:Log.Info ~message:"no installation" `Null
    ; worker_row ~seq:8 ~level:Log.Info ~message:"escaped id" (for_installation escaped)
    ];
  let read = installation_messages ~dir ~now in
  Alcotest.(check (list string)) "newest first across both days, on the top-level field"
    [ "browser-ego: e"; "browser-ego: c"; "browser-ego: a" ] (read "browser-ego");
  Alcotest.(check (list string)) "limit keeps the newest"
    [ "browser-ego: e"; "browser-ego: c" ] (read ~limit:2 "browser-ego");
  Alcotest.(check (list string)) "min_level leaves lower rows out"
    [ "browser-ego: c" ] (read ~min_level:(Log.level_to_int Log.Warn) "browser-ego");
  Alcotest.(check (list string)) "another installation, including its nested row"
    [ "nested upstream"; "dos-machine: b" ] (read "dos-machine");
  Alcotest.(check (list string)) "an id that JSON escapes" [ "escaped id" ] (read escaped);
  Alcotest.(check (list string)) "an installation without rows" [] (read "nobody")

let test_installation_rows_missing_torn_and_foreign_rows () =
  let dir = fresh_logs_dir "installation-rows-torn" in
  let now = Unix.gettimeofday () in
  Alcotest.(check (list string)) "no daily file is a day without rows" []
    (installation_messages ~dir ~now "browser-ego");
  let today = Log.Ring.log_file_path dir (Log.format_utc_date_of now) in
  write_day dir (Log.format_utc_date_of now)
    [ worker_row ~seq:1 ~level:Log.Info ~message:"browser-ego: kept" (for_installation "browser-ego") ];
  let append text =
    let channel = open_out_gen [ Open_append; Open_binary ] 0o600 today in
    output_string channel text;
    close_out channel
  in
  append "{\"details\":{\"installation_id\":\"browser-ego\"";
  let rows = read_rows ~dir ~now "browser-ego" in
  Alcotest.(check (list string)) "a torn row leaves the good rows"
    [ "browser-ego: kept" ]
    (List.map (fun (entry : Log.Ring.entry) -> entry.message) rows.entries);
  Alcotest.(check int) "the torn row is counted" 1 rows.unreadable_rows;
  append "\n{\"details\":{\"installation_id\":\"browser-ego\"}}\n";
  match
    Server_logs_query.read_installation_rows ~logs_dir:dir ~now ~installation:"browser-ego"
      ~limit:10 ~min_level:0
  with
  | Ok _ -> Alcotest.fail "a JSON row that is not a log entry was skipped"
  | Error message ->
    Alcotest.(check bool) "the error names the file" true
      (String.starts_with ~prefix:today message)

let empty_query : Server_logs_query.t =
  { limit = 5
  ; level_filter = "DEBUG"
  ; applied_level = Log.Debug
  ; min_level = 0
  ; module_filter = ""
  ; since_seq = None
  ; before_seq = None
  ; categories = None
  ; exclude_categories = None
  }

let test_installation_conflicts_name_ignored_params () =
  Alcotest.(check (list string)) "limit and level alone" []
    (Server_logs_query.installation_conflicts empty_query);
  Alcotest.(check (list string)) "params an installation read does not apply"
    [ "module"; "since_seq" ]
    (Server_logs_query.installation_conflicts
       { empty_query with module_filter = "LaneAddon"; since_seq = Some 3 })

let test_dashboard_logs_json_names_daily_files_for_an_installation () =
  let config = Workspace.default_config (fresh_logs_dir "installation-json") in
  let build ?installation () =
    Server_dashboard_logs_json.build ?installation ~config ~limit:5 ~level_filter:"all"
      ~applied_level:Log.Info ~min_level:0 ~module_filter:"" ~since_seq:None
      ~before_seq:None ~categories:None ~exclude_categories:None
      ~ring_bounds:(Log.Ring.bounds ()) []
  in
  let query_field name json =
    match member "query" json with
    | `Assoc fields -> List.assoc_opt name fields
    | _ -> Alcotest.fail "query is not an object"
  in
  let ring = build () in
  Alcotest.(check string) "ring answer"
    "\"masc_log_ring\"" (Yojson.Safe.to_string (member "source" ring));
  Alcotest.(check bool) "ring answer keeps its query shape" true
    (Option.is_none (query_field "installation" ring)
     && Option.is_none (query_field "unreadable_rows" ring));
  let json =
    build
      ~installation:{ Server_dashboard_logs_json.installation = "browser-ego"; unreadable_rows = 2 }
      ()
  in
  Alcotest.(check string) "installation answer"
    "\"system_log_daily_files\"" (Yojson.Safe.to_string (member "source" json));
  Alcotest.(check (option string)) "installation echoed"
    (Some "\"browser-ego\"")
    (Option.map Yojson.Safe.to_string (query_field "installation" json));
  Alcotest.(check (option string)) "torn rows counted"
    (Some "2") (Option.map Yojson.Safe.to_string (query_field "unreadable_rows" json))

let () =
  Alcotest.run "log_ring_bounds"
    [
      ( "bounds",
        [
          Alcotest.test_case "below capacity" `Quick test_bounds_below_capacity;
          Alcotest.test_case "past capacity" `Quick test_bounds_past_capacity;
          Alcotest.test_case "dashboard logs json carries ring bounds" `Quick
            test_dashboard_logs_json_carries_ring_bounds;
        ] );
      ( "categories",
        [
          Alcotest.test_case "a selector reaches past the slice" `Quick
            test_category_selector_reaches_past_the_slice;
          Alcotest.test_case "uncategorized and exclusion selectors" `Quick
            test_uncategorized_and_exclusion_selectors;
          Alcotest.test_case "the category param reads a closed list" `Quick
            test_category_param_reads_a_closed_list;
        ] );
      ( "numbers",
        [
          Alcotest.test_case "a number that does not read is refused" `Quick
            test_a_number_that_does_not_read_is_refused;
        ] );
      ( "domains",
        [
          Alcotest.test_case "a follower on another domain gets every sequence once"
            `Quick test_follower_on_another_domain_gets_every_sequence_once;
        ] );
      ( "installation rows",
        [
          Alcotest.test_case "rows of one installation from the daily files" `Quick
            test_installation_rows_from_daily_files;
          Alcotest.test_case "missing files, torn rows and foreign rows" `Quick
            test_installation_rows_missing_torn_and_foreign_rows;
          Alcotest.test_case "params an installation read does not apply" `Quick
            test_installation_conflicts_name_ignored_params;
          Alcotest.test_case "the logs json names the daily files" `Quick
            test_dashboard_logs_json_names_daily_files_for_an_installation;
        ] );
    ]
