(** Tests for the per-Keeper month aggregation over the cost ledger and the
    tool-call ledger.

    The contract under test ([Keeper_efficiency]):
      - turns are distinct (agent, keeper_turn_id) pairs over cost rows
      - token/cost sums add only Resolved_delta / Resolved_attempt_delta rows
      - raw observations count a turn but never add spend
      - tool rows: record_kind = tool_call only, typed disposition classes
      - appended rows appear on the next call, and a day whose file got
        shorter or is gone counts from zero
      - a row is counted once: not again when its file is renamed, and not
        again by the process that goes on from a saved month
      - the counted record_kind is Keeper_tool_call_log's own, since this
        library decodes that ledger without depending on [masc] *)

open Alcotest

module KE = Keeper_efficiency
module CL = Cost_ledger

let counter = ref 0

let tmpdir prefix =
  incr counter;
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "%s_%d_%d_%.0f" prefix !counter (Unix.getpid ()) (Unix.time ()))
  in
  Unix.mkdir dir 0o755;
  dir
;;

let with_masc_root f =
  let dir = tmpdir "keeper_efficiency" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree dir with _ -> ())
    (fun () -> f dir)
;;

let costs_store root = CL.store_of_masc_root root

let tool_store root =
  Dated_jsonl.open_store
    Dated_jsonl.Store.(at (root_of_masc_dir root) Root.Tool_calls)
;;

type projection = Resolved | Resolved_attempt | Raw_turn_total | Raw_per_request

let cost_row ~agent ~turn ~input_tokens ~output_tokens ~cost_usd projection : CL.t =
  let identity : CL.inference_identity =
    { trace_id = "trace-test-" ^ agent; keeper_turn_id = turn; agent_core_turn_ordinal = 0 }
  in
  let usage_projection =
    match projection with
    | Resolved -> CL.Resolved_delta
    | Resolved_attempt ->
      CL.Resolved_attempt_delta
        { routing_run_id = "run-test"
        ; lane_attempt_index = 0
        ; runtime_id = "runtime-test"
        ; reading_index = 0
        }
    | Raw_turn_total -> CL.Raw_observation Runtime_usage_scope.Turn_total
    | Raw_per_request -> CL.Raw_observation Runtime_usage_scope.Per_request
  in
  { CL.agent = agent
  ; task_id = None
  ; model = "test-model"
  ; usage = CL.Usage_reported { input_tokens; output_tokens; cost_usd }
  ; usage_projection
  ; timestamp = "2026-10-03T00:00:00Z"
  ; ts_unix = 1791000000.0
  ; source = CL.Auto_trajectory identity
  }
;;

let tool_row ?(record_kind = "tool_call") ?(keeper = "polisher") ?(disposition = "completed")
    ?(duration_ms = 10.0) () =
  `Assoc
    ([ ("ts", `Float 1791000000.0)
     ; ("record_kind", `String record_kind)
     ; ("keeper", `String keeper)
     ; ("tool", `String "Execute")
     ; ("duration_ms", `Float duration_ms)
     ]
    @
    match disposition with
    | "none" -> []
    | d -> [ ("disposition", `String d) ])
;;

(* [Dated_jsonl.append] files rows under the wall clock's own month and day,
   so the fixtures land in today's day file and every query below uses the
   wall clock's month rather than a hard-coded one. *)
let today_month () =
  let t = Unix.gmtime (Unix.time ()) in
  Printf.sprintf "%04d-%02d" (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1)
;;

let today_day_file store_dir =
  let t = Unix.gmtime (Unix.time ()) in
  Filename.concat store_dir
    (Printf.sprintf "%04d-%02d/%02d.jsonl" (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1) t.Unix.tm_mday)
;;

let keeper_row view name =
  List.find_opt (fun (k : KE.keeper_month) -> String.equal k.keeper name) view.KE.keepers
;;

let near label expected actual =
  check bool label true (Float.abs (expected -. actual) < 1e-9)
;;

let month_tests =
  [ ( "aggregates resolved spend, distinct turns, and tool classes"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          Dated_jsonl.append costs
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:100
                           ~output_tokens:50 ~cost_usd:0.5 Resolved));
          (* The same turn under a resolved attempt reading: the turn stays
             counted once; the attempt's spend adds. *)
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:10 ~output_tokens:5
                  ~cost_usd:0.1 Resolved_attempt));
          (* A raw turn_total observation: turn 2 counts, its tokens do not. *)
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"polisher" ~turn:2 ~input_tokens:999 ~output_tokens:999
                  ~cost_usd:9.9 Raw_turn_total));
          (* The amount of a rejected row is absent, its coverage gap stays. *)
          Dated_jsonl.append costs (`String "not-an-object");
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"quiet-fixture" ~turn:7 ~input_tokens:1 ~output_tokens:2
                  ~cost_usd:0.0 Resolved));
          let tools = tool_store root in
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ~duration_ms:100.0 ());
          Dated_jsonl.append tools
            (tool_row ~keeper:"polisher" ~disposition:"failed" ~duration_ms:50.0 ());
          Dated_jsonl.append tools (tool_row ~record_kind:"lifecycle_event" ~keeper:"polisher" ());
          Dated_jsonl.append tools (tool_row ~keeper:"quiet-fixture" ~disposition:"deferred" ());
          Dated_jsonl.append tools (tool_row ~keeper:"quiet-fixture" ~disposition:"none" ());
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "days_covered" 1 view.KE.days_covered;
          let polisher = keeper_row view "polisher" |> Option.get in
          check int "polisher turns" 2 polisher.KE.turns;
          check int "polisher input_tokens" 110 polisher.KE.input_tokens;
          check int "polisher output_tokens" 55 polisher.KE.output_tokens;
          near "polisher cost_usd" 0.6 polisher.KE.cost_usd;
          check int "rejected cost row" 1 view.cost_coverage.rejected;
          check int "unknown owner" 1 view.cost_coverage.unattributed;
          check bool "missing source affects the whole period" false polisher.cost_complete;
          check int "polisher calls" 2 polisher.KE.calls;
          check int "polisher failed" 1 polisher.KE.failed;
          check int "polisher deferred" 0 polisher.KE.deferred;
          near "polisher tool_ms" 150.0 (Option.get (KE.tool_ms polisher));
          let quiet = keeper_row view "quiet-fixture" |> Option.get in
          check int "quiet-fixture turns" 1 quiet.KE.turns;
          check int "quiet-fixture calls" 2 quiet.KE.calls;
          check int "quiet-fixture deferred" 1 quiet.KE.deferred;
          check int "quiet-fixture unsettled" 1 quiet.unsettled;
          check int "fleet turns_total" 3 view.KE.fleet.KE.turns_total;
          check (option (float 0.)) "missing turn rows prevent rates" None view.KE.fleet.KE.calls_per_turn) )
  ; ( "a cost of zero that the row names as reported is complete; an unreported one is not"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cost_status_reason", `String "agent_core_reported_cost" ]
               (cost_row ~agent:"free-keeper" ~turn:1 ~input_tokens:100
                  ~output_tokens:10 ~cost_usd:0.0 Resolved));
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cost_status_reason", `String "agent_core_cost_unreported" ]
               (cost_row ~agent:"silent-keeper" ~turn:1 ~input_tokens:100
                  ~output_tokens:10 ~cost_usd:0.0 Resolved));
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check bool "reported zero cost is complete" true
            (keeper_row view "free-keeper" |> Option.get).KE.cost_complete;
          check bool "unreported cost is incomplete" false
            (keeper_row view "silent-keeper" |> Option.get).KE.cost_complete))
  ; ( "a rejected charge keeps its turn and token evidence but cannot pay for it"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          let add turn input_tokens cost_usd reason =
            Dated_jsonl.append costs
              (CL.to_json
                 ~extra_fields:[ "cost_usd_source", `String "computed"
                               ; "cost_status_reason", `String reason ]
                 (cost_row ~agent:"metered" ~turn ~input_tokens
                    ~output_tokens:1 ~cost_usd Resolved))
          in
          let read () =
            let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
            Option.get (keeper_row view "metered"), view.fleet
          in
          Fun.protect ~finally:(fun () -> Dated_jsonl.close costs) (fun () ->
            add 1 20 0.25 "agent_core_reported_cost";
            let owner, _ = read () in
            check bool "first charge settles" true owner.cost_complete;
            add 2 10 (-0.25) "agent_core_reported_cost";
            let owner, fleet = read () in
            check bool "a negative amount is not a settled zero" false owner.cost_complete;
            check bool "bad amount reaches the fleet" false fleet.cost_complete;
            near "negative amount does not offset charges" 0.25 owner.cost_usd;
            add 3 30 40. "agent_core_cost_unreported";
            add 4 20 1. "agent_core_reported_cost";
            let owner, _ = read () in
            check (list int) "observed turns and tokens survive"
              [4;80;4] [owner.turns;owner.input_tokens;owner.output_tokens];
            near "only consistent amounts count" 1.25 owner.cost_usd;
            check bool "a later valid charge cannot fill earlier gaps" false owner.cost_complete)) )
  ; ( "token rates require their own counter and a representable sum"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
        let costs = costs_store root in
        let add turn input_tokens output_tokens cost_usd =
          Dated_jsonl.append costs (CL.to_json
            (cost_row ~agent:"meter" ~turn ~input_tokens ~output_tokens ~cost_usd Resolved))
        in
        let read () =
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          Option.get (keeper_row view "meter"), view.fleet
        in
        let rate = check (option (float 1e-9)) in
        Fun.protect ~finally:(fun () -> Dated_jsonl.close costs) (fun () ->
          add 1 (-1) 0 0.25;
          let owner, fleet = read () in
          rate "rejected input has no rate" None fleet.input_tokens_per_turn;
          rate "a real output zero survives" (Some 0.) fleet.output_tokens_per_turn;
          rate "payment evidence is independent" (Some 0.25) fleet.cost_usd_per_turn;
          check (pair bool bool) "only input is incomplete" (false, true)
            (owner.usage_coverage.input_complete, owner.usage_coverage.output_complete);
          add 2 30 max_int 1e308;
          add 3 40 1 1e308;
          let owner, fleet = read () in
          rate "token overflow cannot yield a rate" None fleet.output_tokens_per_turn;
          rate "cost overflow cannot yield a rate" None fleet.cost_usd_per_turn;
          rate "no finite price subtotal after overflow" None (KE.cost_subtotal_usd owner);
          check bool "the known subtotal stays incomplete" false owner.cost_complete;
          check bool "turn count still known" true (fleet.turns_total = 3))) )
  ; ( "a rejected usage report cannot contribute positive token or cache counts"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
        let costs = costs_store root in
        let add turn marker =
          let row = cost_row ~agent:"stale" ~turn ~input_tokens:20 ~output_tokens:4
                      ~cost_usd:0.25 Resolved in
          Dated_jsonl.append costs
            (CL.to_json ~extra_fields:
               [ marker; "cache_read_tokens", `Int 6; "cache_creation_tokens", `Int 1 ] row)
        in
        Fun.protect ~finally:(fun () -> Dated_jsonl.close costs) (fun () ->
          add 1 ("usage_trust", `String "untrusted");
          add 2 ("usage_anomaly", `Bool true);
          add 3 ("usage_anomaly_reasons", `List [`String "negative_input_tokens"]));
        let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
        let owner = Option.get (keeper_row view "stale") in
        check (list int) "only settled turns" [3;0;0]
          [owner.turns;owner.input_tokens;owner.output_tokens];
        check (pair (option int) (option int)) "no cache totals" (None, None)
          (owner.cache_read_tokens, owner.cache_creation_tokens);
        let rate = check (option (float 1e-9)) in
        rate "no cache pairs" None view.fleet.cache_hit_pct;
        rate "no input rate" None view.fleet.input_tokens_per_turn;
        rate "no output rate" None view.fleet.output_tokens_per_turn;
        rate "independent charges" (Some 0.25) view.fleet.cost_usd_per_turn) )
  ; ( "monthly claims are matched across dates within each reader's visible scope"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
        let month = "2026-05" in
        let dir = Filename.concat (Filename.concat root "costs") month in
        Fs_compat.mkdir_p dir;
        let path day = Filename.concat dir (day ^ ".jsonl") in
        let write day rows =
          Fs_compat.save_file (path day)
            (String.concat "" (List.map (fun row -> Yojson.Safe.to_string (CL.to_json row) ^ "\n") rows))
        in
        let first = cost_row ~agent:"alpha" ~turn:7 ~input_tokens:12 ~output_tokens:5
                      ~cost_usd:0.25 Resolved_attempt in
        let second = { first with agent = "beta" } in
        let read reads_keeper =
          KE.read_month_for_reader ~reads_keeper ~masc_root:root ~month |> Result.get_ok
        in
        let all () = read (Fun.const true) in
        let rate = check (option (float 1e-9)) in
        write "01" [first];
        rate "one valid charge" (Some 0.25) (all ()).fleet.cost_usd_per_turn;
        write "02" [second];
        let collision = all () in
        check int "two visible conflicting claims" 2 collision.cost_rows_conflicting;
        check int "both turns remain" 2 collision.fleet.turns_total;
        rate "no double spending" None collision.fleet.cost_usd_per_turn;
        List.iter (fun owner ->
          let row = keeper_row collision owner |> Option.get in
          check int "exclude tokens" 0 row.input_tokens;
          near "exclude price" 0. row.cost_usd;
          check bool "not a free turn" false row.cost_complete;
          let scoped = read (String.equal owner) in
          check (pair int int) "hidden row has no effect" (1,0)
            (scoped.days_covered, scoped.cost_rows_conflicting);
          rate "unique visible charge" (Some 0.25) scoped.fleet.cost_usd_per_turn)
          ["alpha"; "beta"];
        let third =
          match first.usage_projection with
          | CL.Resolved_attempt_delta attempt ->
            { first with usage_projection =
              CL.Resolved_attempt_delta { attempt with runtime_id = "another-runtime" } }
          | CL.Raw_observation _ | CL.Resolved_delta -> Alcotest.fail "expected an attempt"
        in
        write "03" [third];
        check int "runtime label cannot distinguish the same attempt" 3 (all ()).cost_rows_conflicting;
        check int "only a reader of alpha sees two" 2 (read (String.equal "alpha")).cost_rows_conflicting;
        Unix.unlink (path "03");
        Unix.unlink (path "02");
        let restored = all () in
        check int "deleted days clear their claims" 0 restored.cost_rows_conflicting;
        rate "recompute after removal" (Some 0.25) restored.fleet.cost_usd_per_turn) )
  ; ( "a saved turn must still have its automatic observations"
    , `Quick
    , fun () ->
      let module Day = Keeper_efficiency_day in
      let amount projection = CL.to_json (cost_row ~agent:"check" ~turn:7 ~input_tokens:20
          ~output_tokens:2 ~cost_usd:0.25 projection) in
      let day = List.fold_left Day.add_cost_row Day.empty [amount Resolved; amount Resolved_attempt] in
      let saved = Day.to_fields day in
      let restored = Day.of_json (`Assoc saved) |> Result.get_ok in
      near "both readings" 0.5 (List.hd (Day.keepers restored)).cost_usd;
      let partial =
        match List.assoc "automatic" saved with
        | `List (_ :: rest) -> `List rest
        | _ -> Alcotest.fail "the saved month needs automatic observations"
      in
      let broken = `Assoc (("automatic",partial) :: List.remove_assoc "automatic" saved) in
      check bool "missing attempt triggers a ledger recount" true (Result.is_error (Day.of_json broken)) )
  ; ( "a manual charge contributes to spend without borrowing a turn"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
        let costs = costs_store root in
        let row = cost_row ~agent:"manual" ~turn:1 ~input_tokens:12 ~output_tokens:3
            ~cost_usd:0.25 Resolved in
        Fun.protect ~finally:(fun () -> Dated_jsonl.close costs) (fun () ->
          Dated_jsonl.append costs (CL.to_json row);
          Dated_jsonl.append costs (CL.to_json {row with source = CL.Manual_cli});
          let manual = CL.manual_json ~agent:"manual" ~task_id:None ~model:"manual"
              ~ts_unix:row.ts_unix {input = None; output = Some 0; price = Some 0.}
            |> Result.get_ok in
          Dated_jsonl.append costs manual);
        let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
        let owner = Option.get (keeper_row view "manual") in
        check int "manual entry count" 2 owner.usage_coverage.manual_rows;
        check (pair bool bool) "the omitted manual counter cannot certify zero"
          (false, true) (owner.usage_coverage.input_complete, owner.usage_coverage.output_complete);
        check int "no invented turn" 1 view.fleet.turns_total;
        check bool "price coverage is still complete" true owner.cost_complete;
        near "both amounts count" 0.50 owner.cost_usd;
        let rate = check (option (float 1e-9)) in
        rate "cost outside the turn" None view.fleet.cost_usd_per_turn;
        rate "tokens outside the turn" None view.fleet.input_tokens_per_turn;
        rate "calls still use the observed turns" (Some 0.) view.fleet.calls_per_turn) )
  ; ( "appended rows count once across calls; a shrunk day file rebuilds"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          Dated_jsonl.append costs
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:1
                           ~output_tokens:1 ~cost_usd:0.0 Resolved));
          let tools = tool_store root in
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ());
          let first = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "first turns" 1 ((keeper_row first "polisher" |> Option.get).KE.turns);
          check int "first calls" 1 ((keeper_row first "polisher" |> Option.get).KE.calls);
          (* Growth: the second call reads only the appended tail. *)
          Dated_jsonl.append costs
            (CL.to_json (cost_row ~agent:"polisher" ~turn:2 ~input_tokens:1
                           ~output_tokens:1 ~cost_usd:0.0 Resolved));
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ());
          let second = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "second turns" 2 ((keeper_row second "polisher" |> Option.get).KE.turns);
          check int "second calls" 2 ((keeper_row second "polisher" |> Option.get).KE.calls);
          (* Rewrite: the day file is shorter than what was counted, so the
             day counts from zero instead of twice. *)
          Fs_compat.save_file
            (today_day_file (Filename.concat root "costs"))
            (Yojson.Safe.to_string
               (CL.to_json
                  (cost_row ~agent:"polisher" ~turn:9 ~input_tokens:1 ~output_tokens:1
                     ~cost_usd:0.0 Resolved))
             ^ "\n");
          Fs_compat.save_file
            (today_day_file (Filename.concat root "tool_calls"))
            (Yojson.Safe.to_string (tool_row ~keeper:"polisher" ()) ^ "\n");
          let third = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "after rewrite turns" 1
            ((keeper_row third "polisher" |> Option.get).KE.turns);
          check int "after rewrite calls" 1
            ((keeper_row third "polisher" |> Option.get).KE.calls);
          (* Removal: the day counts from the files that are left. *)
          Sys.remove (today_day_file (Filename.concat root "costs"));
          Sys.remove (today_day_file (Filename.concat root "tool_calls"));
          let fourth = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "after removal days_covered" 0 fourth.KE.days_covered;
          check int "after removal keepers" 0 (List.length fourth.KE.keepers)) )
  ; ( "measured zero, missing, invalid and overflow stay distinct"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let tools = tool_store root in
          let read () = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          let owner view = keeper_row view "polisher" |> Option.get in
          Dated_jsonl.append tools (tool_row ~duration_ms:0. ());
          let no_turn = read () in
          check (option (float 0.)) "measured zero" (Some 0.) (KE.tool_ms (owner no_turn));
          check (option (float 0.)) "no denominator" None no_turn.fleet.tool_s_per_turn;
          check bool "a tool call cannot certify free usage" false (owner no_turn).cost_complete;
          check bool "a tool call cannot certify zero tokens" false
            (owner no_turn).usage_coverage.input_complete;
          Dated_jsonl.append (costs_store root)
            (CL.to_json
               (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:1 ~output_tokens:1
                  ~cost_usd:0.0 Resolved));
          check (option (float 0.)) "measured zero per turn" (Some 0.) (read ()).fleet.tool_s_per_turn;
          let fields = Yojson.Safe.Util.to_assoc (tool_row ()) |> List.remove_assoc "duration_ms" in
          Dated_jsonl.append tools (`Assoc fields);
          Dated_jsonl.append tools (`Assoc (("duration_ms", `Null) :: fields));
          Dated_jsonl.append tools (tool_row ~duration_ms:(-25.0) ());
          Dated_jsonl.append tools (`Assoc (("duration_ms", `String "1") :: fields));
          Dated_jsonl.append tools (`Assoc (("duration_ms", `Int 7) :: fields));
          let partial = read () in
          let row = owner partial in
          let t = row.tool_timing in
          check (list int) "duration coverage" [6;2;2;2] [row.calls;t.measured;t.missing;t.invalid];
          check (option (float 0.)) "observed subtotal remains" (Some 7.) t.subtotal_ms;
          check (option (float 0.)) "no fabricated total" None (KE.tool_ms row);
          check (option (float 0.)) "time rate unavailable" None partial.fleet.tool_s_per_turn;
          check (option (float 0.)) "count rate remains" (Some 6.) partial.fleet.calls_per_turn;
          Dated_jsonl.append tools (tool_row ~duration_ms:1e308 ());
          Dated_jsonl.append tools (tool_row ~duration_ms:1e308 ());
          Dated_jsonl.append tools (tool_row ());
          let overflow = (owner (read ())).tool_timing in
          check bool "overflow persists after another reading" true overflow.overflowed;
          check (option (float 0.)) "no saturated subtotal" None overflow.subtotal_ms;
          Dated_jsonl.append tools (tool_row ~keeper:"other" ());
          let mixed = read () in
          check (option (float 0.)) "a tool-only Keeper cannot borrow another denominator"
            None mixed.fleet.calls_per_turn;
          check (option (float 0.)) "no implicit token contribution from a tool-only Keeper"
            None mixed.fleet.input_tokens_per_turn) )
  ; ( "invalid month is an error; empty ledgers are an empty view"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          check bool "invalid month errors" true
            (Result.is_error (KE.read_month ~masc_root:root ~month:"2026-13"));
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "empty view keepers" 0 (List.length view.KE.keepers);
          check int "empty view days" 0 view.KE.days_covered;
          check int "empty fleet turns" 0 view.KE.fleet.KE.turns_total) )
  ; ( "read_month_for_reader filters keepers, fleet totals, and days_covered"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let write_day subdir month day lines =
            let dir = Filename.concat (Filename.concat root subdir) month in
            Fs_compat.mkdir_p dir;
            Fs_compat.save_file
              (Filename.concat dir (day ^ ".jsonl"))
              (String.concat "\n" lines ^ "\n")
          in
          let month = "2026-06" in
          write_day "costs" month "01"
            [ Yojson.Safe.to_string
                (CL.to_json
                   (cost_row ~agent:"keeper-vis" ~turn:1 ~input_tokens:100
                      ~output_tokens:50 ~cost_usd:0.5 Resolved))
            ; Yojson.Safe.to_string
                (CL.to_json
                   (cost_row ~agent:"keeper-hid" ~turn:1 ~input_tokens:900
                      ~output_tokens:450 ~cost_usd:4.5 Resolved))
            ];
          write_day "costs" month "02"
            [ Yojson.Safe.to_string
                (CL.to_json
                   (cost_row ~agent:"keeper-hid" ~turn:2 ~input_tokens:500
                      ~output_tokens:250 ~cost_usd:2.5 Resolved))
            ];
          write_day "tool_calls" month "01"
            [ Yojson.Safe.to_string (tool_row ~keeper:"keeper-vis" ~duration_ms:200.0 ())
            ; Yojson.Safe.to_string (tool_row ~keeper:"keeper-hid" ~duration_ms:800.0 ())
            ];
          write_day "tool_calls" month "02"
            [ Yojson.Safe.to_string (tool_row ~keeper:"keeper-hid" ~duration_ms:400.0 ()) ];
          let full = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          check int "full days_covered" 2 full.KE.days_covered;
          check int "full fleet turns_total" 3 full.KE.fleet.KE.turns_total;
          let scoped =
            KE.read_month_for_reader
              ~reads_keeper:(String.equal "keeper-vis")
              ~masc_root:root ~month
            |> Result.get_ok
          in
          check (list string) "scoped keepers" [ "keeper-vis" ]
            (List.map (fun (k : KE.keeper_month) -> k.KE.keeper) scoped.KE.keepers);
          check int "scoped days_covered ignores hidden-only day" 1 scoped.KE.days_covered;
          check int "scoped fleet turns_total" 1 scoped.KE.fleet.KE.turns_total;
          near "scoped fleet cost_usd_per_turn" 0.5 (Option.get scoped.KE.fleet.KE.cost_usd_per_turn);
          near "scoped fleet calls_per_turn" 1.0 (Option.get scoped.KE.fleet.KE.calls_per_turn);
          near "scoped fleet tool_s_per_turn" 0.2 (Option.get scoped.KE.fleet.KE.tool_s_per_turn);
          let empty =
            KE.read_month_for_reader ~reads_keeper:(Fun.const false) ~masc_root:root ~month
            |> Result.get_ok
          in
          check int "empty reader keepers" 0 (List.length empty.KE.keepers);
          check int "empty reader days_covered" 0 empty.KE.days_covered;
          check int "empty reader fleet turns_total" 0 empty.KE.fleet.KE.turns_total) )
  ; ( "the counted record_kind is the ledger's own tool call"
    , `Quick
    , fun () ->
      check bool "tool_call" true
        (match Masc.Keeper_tool_call_row.record_kind_of_string "tool_call" with
         | Some Masc.Keeper_tool_call_row.Tool_call -> true
         | Some
             Masc.Keeper_tool_call_row.Lifecycle_event
         | None -> false) )
  ]

(* The server runs [read_month] as a job of an executor-pool worker, where
   several jobs are fibers of one domain. A read from a fiber suspends while
   it holds its turn -- with the Eio filesystem the server installs, a file is
   read by a system-thread job -- so the next read on that domain starts while
   the first still holds it (#52360). *)
let overlap_tests =
  [ ( "reads that overlap on one domain all answer"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          Dated_jsonl.append (costs_store root)
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:1
                           ~output_tokens:1 ~cost_usd:0.0 Resolved));
          Dated_jsonl.append (tool_store root) (tool_row ~keeper:"polisher" ());
          Eio_main.run @@ fun env ->
          Fs_compat.set_fs (Eio.Stdenv.fs env);
          Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
              let read () = KE.read_month ~masc_root:root ~month:(today_month ()) in
              let answers = Eio.Fiber.List.map read [ (); (); () ] in
              List.iteri
                (fun index answer ->
                  match answer with
                  | Error detail -> Alcotest.failf "read %d: %s" (index + 1) detail
                  | Ok view ->
                    let polisher = keeper_row view "polisher" |> Option.get in
                    check int (Printf.sprintf "read %d turns" (index + 1)) 1
                      polisher.KE.turns;
                    check int (Printf.sprintf "read %d calls" (index + 1)) 1
                      polisher.KE.calls)
                answers)) )
  ]

(* RFC a-fiber-that-suspends-while-holding-an-os-mutex-fails-at-unlock `6.1
   case 8. Before #52362 one Stdlib.Mutex covered all of [read_month]. An
   Os_mutex over the same span fails a single read on every run, with
   nothing overlapping it. The backend is posix, the one masc pins (D6). *)
let os_mutex_tests =
  [ ( "one read under an Os_mutex fails without an overlap"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          Dated_jsonl.append (costs_store root)
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:1
                           ~output_tokens:1 ~cost_usd:0.0 Resolved));
          Dated_jsonl.append (tool_store root) (tool_row ~keeper:"polisher" ());
          Eio_posix.run @@ fun env ->
          Fs_compat.set_fs (Eio.Stdenv.fs env);
          Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
              let month_lock = Os_mutex.create ~name:"keeper-efficiency-month" () in
              match
                Os_mutex.protect month_lock (fun () ->
                    KE.read_month ~masc_root:root ~month:(today_month ()))
              with
              | Ok _ -> Alcotest.fail "the read ran to the end"
              | Error detail -> Alcotest.failf "the read ran to the end: %s" detail
              | exception Os_mutex.Held_across_suspension { body_raised = None; _ } -> ()
              | exception
                  Os_mutex.Held_across_suspension { body_raised = Some (exn, _); _ } ->
                Alcotest.failf "the read raised %s" (Printexc.to_string exn))) )
  ]

(* Overwrites the head of a counted file in place. Its length stays, but a
   read that counts its rows again no longer finds them. *)
let blot_out path =
  let fd = Unix.openfile path [ Unix.O_WRONLY ] 0 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
       let length = Int.min 1024 (Unix.fstat fd).Unix.st_size in
       check int "blotted out" length
         (Unix.write_substring fd (String.make length '\n') 0 length))
;;

let calls_of root ~keeper =
  match KE.read_month ~masc_root:root ~month:(today_month ()) with
  | Error detail -> Alcotest.failf "read failed: %s" detail
  | Ok view ->
    (match keeper_row view keeper with
     | Some row -> row.KE.calls
     | None -> 0)
;;

(* A per-request row of a gateway that reports its own spend. *)
let append_gateway_row costs ~agent ~turn ?(cost_usd = 0.0) ?billing_source ?list_cost_usd
    ?allowance_usd projection =
  Dated_jsonl.append costs
    (CL.to_json
       ~extra_fields:
         (Gateway_spend_fields.to_fields
            (Some { Gateway_spend_fields.billing_source; list_cost_usd; allowance_usd }))
       (cost_row ~agent ~turn ~input_tokens:10 ~output_tokens:5 ~cost_usd projection))
;;

let gateway_row (window : KE.Gateway_spend.window) ~keeper ~billing_source =
  List.find_opt
    (fun (row : KE.Gateway_spend.row) ->
       String.equal row.KE.Gateway_spend.keeper keeper
       && Option.equal String.equal row.KE.Gateway_spend.billing_source billing_source)
    window.KE.Gateway_spend.rows
;;

let counted_once_tests =
  let tool_file root = today_day_file (Filename.concat root "tool_calls") in
  let cost_file root = today_day_file (Filename.concat root "costs") in
  let saved_file root =
    Filename.concat root (Printf.sprintf "%s/%s.json" KE.cache_dirname (today_month ()))
  in
  (* One row that alone is more than a restart may read again. *)
  let long_row () =
    match tool_row () with
    | `Assoc fields ->
      `Assoc (("result", `String (String.make (17 * 1024 * 1024) 'x')) :: fields)
  in
  [ ( "missing and invalid outcomes keep their classification after reload"
    , `Quick
    , fun () ->
      with_masc_root (fun parent ->
        let root = Filename.concat parent "sources" in
        Unix.mkdir root 0o755;
        let cost ~turn = CL.to_json (cost_row ~agent:"polisher" ~turn ~input_tokens:10
          ~output_tokens:2 ~cost_usd:0.5 Resolved) in
        let append_cost root row =
          let store = costs_store root in
          Fun.protect ~finally:(fun () -> Dated_jsonl.close store)
            (fun () -> Dated_jsonl.append store row) in
        append_cost root (cost ~turn:1);
        Out_channel.with_open_gen [Open_wronly;Open_append;Open_binary] 0o600
          (cost_file root) (fun out -> output_string out "{broken\n");
        append_cost root (`Assoc ["agent",`String "hidden"]);
        append_cost root (`String "invalid cost");
        append_cost root (cost ~turn:2);
        let wire fields =
          let base = Yojson.Safe.Util.to_assoc (tool_row ~disposition:"none" ()) in
          Dated_jsonl.append (tool_store root) (`Assoc (fields @ base)) in
        wire ["wire_outcome",`String "error"];
        wire ["wire_outcome",`String "unknown"];
        wire ["wire_outcome",`String "error";"disposition",`String "unexpected"];
        let tools = tool_store root in
        Dated_jsonl.append tools (tool_row ~keeper:"hidden" ~record_kind:"unreadable" ());
        Dated_jsonl.append tools (tool_row ~record_kind:"lifecycle_event" ());
        Dated_jsonl.append tools (tool_row ~keeper:" " ());
        let fields = Yojson.Safe.Util.to_assoc (tool_row ()) in
        Dated_jsonl.append tools (`Assoc (("agent_name", `String "polisher") ::
          List.remove_assoc "keeper" fields));
        Dated_jsonl.append tools (`Assoc (("keeper", `String "hidden") :: fields));
        Out_channel.with_open_gen [Open_wronly;Open_append;Open_binary] 0o600
          (tool_file root) (fun out -> output_string out "{broken\n");
        let verify root n ~calls =
          let month = today_month () in
          let full = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          check int "all rejected costs" 3 full.cost_coverage.rejected;
          check int "all damaged tool rows" 5 full.tool_rows_rejected;
          let scoped = KE.read_month_for_reader ~reads_keeper:(String.equal "polisher")
              ~masc_root:root ~month |> Result.get_ok in
          let owner = Option.get (keeper_row scoped "polisher") in
          check int "decoded" n scoped.cost_coverage.decoded;
          check int "hidden tool row excluded" 4 scoped.tool_rows_rejected;
          check int "no attribution by caller or duplicate keeper fields" calls owner.calls;
          check bool "unattributed tool damage reaches the keeper" false owner.tool_rows_complete;
          check (option (float 0.)) "no total after unreadable physical rows" None (KE.tool_ms owner);
          check int "timed calls still measured" owner.calls owner.tool_timing.measured;
          check int "known hidden owner excluded" 2 scoped.cost_coverage.rejected;
          check int "unattributable rows" 2 scoped.cost_coverage.unattributed;
          check bool "every readable cost had a price" true scoped.cost_fields_complete;
          check bool "incomplete fleet" false scoped.fleet.cost_complete;
          check bool "incomplete keeper" false owner.cost_complete;
          near "priced observations preserved" (float_of_int n *. 0.5) owner.cost_usd;
          check (list int) "failed, pending and malformed are distinct" [1;1;1]
            [owner.failed;owner.unsettled;owner.malformed] in
        verify root 2 ~calls:3;
        append_cost root (cost ~turn:3);
        verify root 3 ~calls:3;
        Dated_jsonl.append (tool_store root) (long_row ());
        verify root 3 ~calls:4;
        check bool "cache saved" true (Sys.file_exists (saved_file root));
        let restarted = Filename.concat parent "reload" in
        Unix.rename root restarted;
        verify restarted 3 ~calls:4;
        append_cost restarted (cost ~turn:4);
        verify restarted 4 ~calls:4) )
  ; ( "a full day file that is renamed is not counted again"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          Dated_jsonl.append (tool_store root) (tool_row ());
          check int "before" 1 (calls_of root ~keeper:"polisher");
          let current = tool_file root in
          blot_out current;
          Unix.rename current (Filename.remove_extension current ^ ".001.jsonl");
          Dated_jsonl.append (tool_store root) (tool_row ());
          check int "the renamed file's row and the new one" 2
            (calls_of root ~keeper:"polisher")) )
  ; ( "late observations and reloading a saved month agree on sums, overflow and rates"
    , `Quick
    , fun () ->
      with_masc_root (fun parent ->
        let root = Filename.concat parent "original" in
        let month = "2026-05" in
        let dir = Filename.concat (Filename.concat root "costs") month in
        Fs_compat.mkdir_p dir;
        let path day = Filename.concat dir (day ^ ".jsonl") in
        let append day values =
          Out_channel.with_open_gen [Open_wronly;Open_creat;Open_append;Open_binary] 0o600
            (path day) (fun out -> List.iter (fun (agent, turn, cost_usd) ->
              let row = cost_row ~agent ~turn ~input_tokens:1 ~output_tokens:1 ~cost_usd Resolved in
              output_string out (Yojson.Safe.to_string (CL.to_json row) ^ "\n")) values)
        in
        let observe root keeper =
          let view = KE.read_month_for_reader ~reads_keeper:(String.equal keeper)
            ~masc_root:root ~month |> Result.get_ok in
          let owner = Option.get (keeper_row view keeper) in
          KE.cost_subtotal_usd owner, owner.cost_complete, view.fleet.cost_usd_per_turn
        in
        let prices = triple (option (float 0.)) bool (option (float 0.)) in
        (* A binary64 sum in arrival order loses both small charges. A
           second group of charges moves max_float beyond its range. *)
        let tiny = Float.ldexp 1. 969 in
        append "02" ["rounding", 3, 1e16; "large", 3, Float.max_float];
        let _ = observe root "rounding" in
        append "01" ["rounding", 1, 1.; "rounding", 2, 1.;
                     "large", 1, tiny; "large", 2, tiny; "large", 4, tiny];
        let before = observe root "rounding" in
        let large = observe root "large" in
        let exact = 1e16 +. 2. in
        check prices "small prices are included" (Some exact, true, Some (exact /. 3.)) before;
        check prices "overflow is incomplete" (None, false, None) large;
        (* Trigger a recount on a key that belongs to a different owner. *)
        append "02" ["collision", 1, 1.; "collision", 1, 2.];
        check prices "recount retains the price and rate" before (observe root "rounding");
        check prices "recount retains the rejection" large (observe root "large");
        let tools = Filename.concat (Filename.concat root "tool_calls") month in
        Fs_compat.mkdir_p tools;
        Fs_compat.save_file (Filename.concat tools "02.jsonl")
          (Yojson.Safe.to_string (long_row ()) ^ "\n");
        let _ = observe root "rounding" in
        let checkpoint = Filename.concat (Filename.concat root KE.cache_dirname) (month ^ ".json") in
        check bool "a snapshot is available" true (Sys.file_exists checkpoint);
        blot_out (path "01");
        blot_out (path "02");
        let restarted = Filename.concat parent "restarted" in
        Unix.rename root restarted;
        check prices "restored charge and rate" before (observe restarted "rounding");
        check prices "restored overflow" large (observe restarted "large")) )
  ; ( "the next process goes on from the saved month"
    , `Quick
    , fun () ->
      with_masc_root (fun parent ->
          let root = Filename.concat parent "first" in
          Unix.mkdir root 0o755;
          let costs = costs_store root in
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cache_read_tokens", `Int 75; "cache_creation_tokens", `Int 5 ]
               (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:100 ~output_tokens:10
                  ~cost_usd:0.5 Resolved));
          append_gateway_row costs ~agent:"polisher" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.25 Raw_per_request;
          let reading projection =
            CL.to_json (cost_row ~agent:"settling" ~turn:7 ~input_tokens:40
              ~output_tokens:2 ~cost_usd:0.1 projection)
          in
          Dated_jsonl.append costs (reading Raw_per_request);
          Dated_jsonl.append costs (reading Raw_turn_total);
          Dated_jsonl.append (tool_store root) (tool_row ());
          check int "a short read" 1 (calls_of root ~keeper:"polisher");
          check bool "is not worth a save" false (Sys.file_exists (saved_file root));
          Dated_jsonl.append (tool_store root) (long_row ());
          check int "a long one" 2 (calls_of root ~keeper:"polisher");
          check bool "is saved" true (Sys.file_exists (saved_file root));
          blot_out (tool_file root);
          blot_out (cost_file root);
          (* Months are remembered by path, so under another name the same
             files are what a new process finds. *)
          let restarted = Filename.concat parent "restarted" in
          Unix.rename root restarted;
          let read_settling () =
            KE.read_month_for_reader ~masc_root:restarted ~month:(today_month ())
              ~reads_keeper:(String.equal "settling") |> Result.get_ok
          in
          let pending = read_settling () in
          let owner = Option.get (keeper_row pending "settling") in
          check int "one raw-only turn after reload" 1 owner.usage_coverage.raw_only_turns;
          check bool "missing settlement is not free" false owner.cost_complete;
          check (option (float 0.)) "no price observed" None (KE.cost_subtotal_usd owner);
          check int "the raw rows have a single denominator" 1 pending.fleet.turns_total;
          let rate = check (option (float 1e-9)) in
          rate "raw cost is not spend" None pending.fleet.cost_usd_per_turn;
          rate "raw tokens cannot establish zero" None pending.fleet.input_tokens_per_turn;
          rate "unaffected tool ledger" (Some 0.) pending.fleet.calls_per_turn;
          let after = costs_store restarted in
          Dated_jsonl.append after (reading Resolved_attempt);
          Dated_jsonl.append after (reading Raw_per_request);
          let settled = read_settling () in
          check int "late raw row cannot unsettle a turn" 0
            (Option.get (keeper_row settled "settling")).usage_coverage.raw_only_turns;
          check int "the same turn is counted once" 1 settled.fleet.turns_total;
          rate "late price" (Some 0.1) settled.fleet.cost_usd_per_turn;
          rate "settled input only" (Some 40.) settled.fleet.input_tokens_per_turn;
          rate "settled output only" (Some 2.) settled.fleet.output_tokens_per_turn;
          Dated_jsonl.append after (CL.to_json (cost_row ~agent:"settling" ~turn:8
              ~input_tokens:40 ~output_tokens:2 ~cost_usd:1. Raw_turn_total));
          let mixed = read_settling () in
          let owner = Option.get (keeper_row mixed "settling") in
          rate "a new raw turn preserves the earlier subtotal" (Some 0.1)
            (KE.cost_subtotal_usd owner);
          rate "a new raw turn hides the price rate" None mixed.fleet.cost_usd_per_turn;
          Dated_jsonl.append after
            (CL.to_json ~extra_fields:["cost_usd_source", `String "reported_zero"]
               (cost_row ~agent:"settling" ~turn:8 ~input_tokens:0 ~output_tokens:0
                  ~cost_usd:0. Resolved));
          rate "a zero charge settles the second turn" (Some 0.05)
            (read_settling ()).fleet.cost_usd_per_turn;
          Dated_jsonl.append (tool_store restarted) (tool_row ());
          Dated_jsonl.append (costs_store restarted)
            (CL.to_json
               (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:20 ~output_tokens:2
                  ~cost_usd:0.25 Resolved_attempt));
          check int "the saved rows and the new one" 3
            (calls_of restarted ~keeper:"polisher");
          let view =
            KE.read_month ~masc_root:restarted ~month:(today_month ()) |> Result.get_ok
          in
          let polisher = keeper_row view "polisher" |> Option.get in
          check int "a turn of the saved month is the same turn" 1 polisher.KE.turns;
          near "cost" 0.75 polisher.KE.cost_usd;
          check (option int) "cache reads" (Some 75) polisher.KE.cache_read_tokens;
          (* The first resolved key now has two conflicting claims, one of
             them on disk before the restart. The separate attempt survives. *)
          Dated_jsonl.append after
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:90 ~output_tokens:6
                           ~cost_usd:0.33 Resolved));
          let collided = KE.read_month ~masc_root:restarted ~month:(today_month ()) |> Result.get_ok in
          let unique = keeper_row collided "polisher" |> Option.get in
          check int "both duplicate rows" 2 collided.cost_rows_conflicting;
          check int "one turn after the collision" 1 unique.turns;
          check int "only the attempt remains" 20 unique.input_tokens;
          near "exclude both prices" 0.25 unique.cost_usd;
          check (option int) "cache observations belong to the excluded row" None unique.cache_read_tokens;
          check bool "independent price cannot close the gap" false unique.cost_complete;
          rate "an unrelated owner stays complete" (Some 0.05)
            (read_settling ()).fleet.cost_usd_per_turn;
          let window =
            KE.read_gateway_spend_window ~masc_root:restarted ~now:(Unix.time ()) ~days:1
            |> Result.get_ok
          in
          let gateway =
            gateway_row window ~keeper:"polisher" ~billing_source:(Some "go-plus") |> Option.get
          in
          near "gateway allowance" 0.25
            gateway.KE.Gateway_spend.allowance_usd) )
  ; ( "rows written and files renamed during the reads are each counted once"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let files = 20 in
          let rows_per_file = 20 in
          let written = Atomic.make false in
          let write () =
            Fun.protect ~finally:(fun () -> Atomic.set written true) (fun () ->
                for file = 1 to files do
                  for _ = 1 to rows_per_file do
                    Dated_jsonl.append (tool_store root) (tool_row ())
                  done;
                  let current = tool_file root in
                  Unix.rename current
                    (Printf.sprintf "%s.%03d.jsonl" (Filename.remove_extension current) file)
                done)
          in
          let writer = Thread.create write () in
          let rec read_along last =
            let calls = calls_of root ~keeper:"polisher" in
            check bool "no row is counted twice, and none is taken back" true
              (last <= calls && calls <= files * rows_per_file);
            if not (Atomic.get written) then read_along calls
          in
          read_along 0;
          Thread.join writer;
          check int "every row" (files * rows_per_file) (calls_of root ~keeper:"polisher")) )
  ; ( "a saved month that does not decode is counted from the ledgers"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          Dated_jsonl.append (tool_store root) (tool_row ());
          Unix.mkdir (Filename.dirname (saved_file root)) 0o755;
          Fs_compat.save_file (saved_file root) "{ not json";
          check int "calls" 1 (calls_of root ~keeper:"polisher")) )
  ; ( "a file that cannot be read fails the read and loses no count"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          Dated_jsonl.append (tool_store root) (tool_row ());
          check int "before" 1 (calls_of root ~keeper:"polisher");
          let current = tool_file root in
          let dangling = Filename.remove_extension current ^ ".001.jsonl" in
          Unix.symlink (Filename.concat root "missing.jsonl") dangling;
          check bool "a dangling link in the day's place is an error" true
            (Result.is_error (KE.read_month ~masc_root:root ~month:(today_month ())));
          Unix.unlink dangling;
          check int "after" 1 (calls_of root ~keeper:"polisher")) )
  ]

let cache_and_window_tests =
  [ ( "cache totals stay None for a keeper that reported none, and the fleet weighs reported pairs"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          (* Active keeper with cache tokens reported on turn 1 (75% hit) and absent on turn 2 *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:
                 [ "cache_read_tokens", `Int 750
                 ; "cache_creation_tokens", `Int 100
                 ]
               (cost_row ~agent:"active-keeper" ~turn:1 ~input_tokens:1000
                  ~output_tokens:100 ~cost_usd:0.50 Resolved));
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"active-keeper" ~turn:2 ~input_tokens:500
                  ~output_tokens:50 ~cost_usd:0.25 Resolved));
          (* Retired keeper with no cache telemetry reported at all *)
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"retired-keeper" ~turn:1 ~input_tokens:400
                  ~output_tokens:40 ~cost_usd:0.10 Resolved));
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:
                 [ "cost_status_reason", `String "agent_core_cost_unreported" ]
               (cost_row ~agent:"retired-keeper" ~turn:2 ~input_tokens:400
                  ~output_tokens:40 ~cost_usd:0.0 Resolved));
          let month = today_month () in
          let view = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          let active_row = keeper_row view "active-keeper" |> Option.get in
          check (option int) "active cache_read_tokens" (Some 750)
            active_row.KE.cache_read_tokens;
          check (option int) "active cache_creation_tokens" (Some 100)
            active_row.KE.cache_creation_tokens;
          (* Paired input is 1000 (not 1500), so cache_hit_pct = 75.0 *)
          near "active cache_hit_pct" 75.0 (Option.get active_row.KE.cache_hit_pct);
          check int "active paired read" 750 active_row.KE.cache_paired_read_tokens;
          check int "active paired input" 1000 active_row.KE.cache_paired_input_tokens;
          let retired_row = keeper_row view "retired-keeper" |> Option.get in
          check (option int) "retired cache_read_tokens stays None" None
            retired_row.KE.cache_read_tokens;
          check (option int) "retired cache_creation_tokens stays None" None
            retired_row.KE.cache_creation_tokens;
          check bool "retired cache_hit_pct stays None" true
            (Option.is_none retired_row.KE.cache_hit_pct);
          check bool "active cost is complete" true active_row.KE.cost_complete;
          check bool "retired cost is incomplete" false retired_row.KE.cost_complete;
          check bool "unpriced row makes fleet cost incomplete" false view.KE.fleet.KE.cost_complete;
          check int "the fleet counts both keepers' turns" 4 view.KE.fleet.KE.turns_total;
          near "the fleet weighs only the keeper that reported cache reads" 75.0
            (Option.get view.KE.fleet.KE.cache_hit_pct)) )
  ; ( "invalid cache_read pairs never inflate cache_hit_pct across cache reload"
    , `Quick
    , fun () ->
        with_masc_root (fun root ->
          let costs = costs_store root in
          (* Turn 1: paired 200/1000 = 20.0% *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cache_read_tokens", `Int 200 ]
               (cost_row ~agent:"paired-keeper" ~turn:1 ~input_tokens:1000
                  ~output_tokens:100 ~cost_usd:0.50 Resolved));
          (* Turn 2: input_tokens=0 with cache_read_tokens=800 must NOT inflate cache_hit_pct to 100% *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cache_read_tokens", `Int 800 ]
               (cost_row ~agent:"paired-keeper" ~turn:2 ~input_tokens:0
                  ~output_tokens:50 ~cost_usd:0.10 Resolved));
          (* Turn 3: cache_read exceeding inclusive input is not a valid pair either. *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cache_read_tokens", `Int 150 ]
               (cost_row ~agent:"paired-keeper" ~turn:3 ~input_tokens:100
                  ~output_tokens:50 ~cost_usd:0.10 Resolved));
          let append turn creation =
            Dated_jsonl.append costs
              (CL.to_json
                 ~extra_fields:(("cache_read_tokens", `Int 90) :: creation)
                 (cost_row ~agent:"paired-keeper" ~turn ~input_tokens:100
                    ~output_tokens:0 ~cost_usd:0.1 Resolved))
          in
          (* Numeric evidence remains available, but 90 + 11 > 100.
             A malformed or repeated write is not an omitted write. *)
          append 4 ["cache_creation_tokens", `Int 11];
          append 5 ["cache_creation_tokens", `String "0"];
          append 6 ["cache_creation_tokens", `Int 0; "cache_creation_tokens", `Int 1];
          append 7 ["usage_trust", `String "trusted"; "usage_anomaly", `Bool true];
          let month = today_month () in
          let check_view label view =
            let row = keeper_row view "paired-keeper" |> Option.get in
            check (option int) (label ^ " total cache_read_tokens") (Some 1240)
              row.KE.cache_read_tokens;
            check int (label ^ " cache_paired_read_tokens") 200
              row.KE.cache_paired_read_tokens;
            check int (label ^ " cache_paired_input_tokens") 1000
              row.KE.cache_paired_input_tokens;
            near (label ^ " keeper cache_hit_pct stays 20.0") 20.0
              (Option.get row.KE.cache_hit_pct);
            near (label ^ " fleet cache_hit_pct stays 20.0") 20.0
              (Option.get view.KE.fleet.KE.cache_hit_pct)
          in
          let view1 = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          check_view "fresh" view1;
          let view2 = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          check_view "cached" view2) )
  ; ( "cache overflow survives more readings and a day cache reload"
    , `Quick
    , fun () ->
        with_masc_root (fun root ->
          let costs = costs_store root in
          let append turn input_tokens read =
            Dated_jsonl.append costs
              (CL.to_json ~extra_fields:["cache_read_tokens", `Int read]
                 (cost_row ~agent:"huge" ~turn ~input_tokens
                    ~output_tokens:0 ~cost_usd:0.1 Resolved))
          in
          let month = today_month () in
          let read () = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          append 1 max_int (max_int - 1);
          check bool "one uncached token prevents a perfect hit" true
            (Option.get (read ()).KE.fleet.KE.cache_hit_pct < 100.);
          append 2 1 1;
          append 3 100 100;
          List.iter (fun label ->
            let view = read () in
            let row = keeper_row view "huge" |> Option.get in
            check bool (label ^ " overflow recorded") true row.KE.cache_pair_overflow;
            check (option (float 0.)) (label ^ " no clipped keeper rate") None row.KE.cache_hit_pct;
            check (option (float 0.)) (label ^ " no clipped fleet rate") None
              view.KE.fleet.KE.cache_hit_pct)
            ["fresh"; "cached"]) )
  ; ( "resolved Usage_missing makes keeper and fleet cost incomplete"
    , `Quick
    , fun () ->
        with_masc_root (fun root ->
          let costs = costs_store root in
          let missing =
            { (cost_row ~agent:"missing-keeper" ~turn:1 ~input_tokens:0
                 ~output_tokens:0 ~cost_usd:0.0 Resolved) with
              CL.usage = CL.Usage_missing
            }
          in
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cost_status_reason", `String "usage_missing" ]
               missing);
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          let row = keeper_row view "missing-keeper" |> Option.get in
          check bool "missing usage keeper cost is incomplete" false row.KE.cost_complete;
          check bool "missing usage fleet cost is incomplete" false view.KE.fleet.KE.cost_complete;
          let rate = check (option (float 0.)) in
          rate "missing input" None view.fleet.input_tokens_per_turn;
          rate "missing output" None view.fleet.output_tokens_per_turn) )
  ; ( "a past month is complete and the month of generated_at is in progress"
    , `Quick
    , fun () ->
        let nov_2026_unix = 1795254000.0 (* 2026-11-22 UTC *) in
        let empty_fleet : KE.fleet =
          { turns_total = 0
          ; calls_per_turn = None
          ; tool_s_per_turn = None
          ; output_tokens_per_turn = None
          ; input_tokens_per_turn = None
          ; cost_usd_per_turn = None
          ; cost_complete = true
          ; cache_hit_pct = None
          }
        in
        let past_view : KE.month_view =
          { month = "2026-10"
          ; generated_at = nov_2026_unix
          ; days_covered = 31
          ; cost_fields_complete = true
          ; tool_rows_rejected = 0
          ; cost_rows_conflicting = 0
          ; cost_coverage = {decoded=0;rejected=0;unattributed=0}
          ; keepers = []
          ; fleet = empty_fleet
          }
        in
        check bool "the past month is complete" true
          (KE.window_kind_of_view past_view = KE.Month_complete);
        check bool "the month of generated_at is in progress" true
          (KE.window_kind_of_view
             { past_view with month = KE.month_of_unix_time nov_2026_unix }
           = KE.Month_mtd) )
  ]

let utc_day time =
  let tm = Unix.gmtime time in
  Printf.sprintf "%04d-%02d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
;;

let gateway_spend_tests =
  [ ( "sums per-request gateway spend per Keeper and label and keeps month spend apart"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          append_gateway_row costs ~agent:"keeper-a" ~turn:1 ~billing_source:"go-plus"
            ~list_cost_usd:0.20 ~allowance_usd:0.25 Raw_per_request;
          append_gateway_row costs ~agent:"keeper-a" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.50 Raw_per_request;
          (* Reported a label and a list price but no allowance. *)
          append_gateway_row costs ~agent:"keeper-a" ~turn:2 ~billing_source:"go-plus"
            ~list_cost_usd:0.10 Raw_per_request;
          (* A label this code has never seen is grouped as written. *)
          append_gateway_row costs ~agent:"keeper-a" ~turn:3 ~billing_source:"future-plan"
            ~allowance_usd:1.0 Raw_per_request;
          append_gateway_row costs ~agent:"keeper-b" ~turn:1 ~billing_source:"go" Raw_per_request;
          (* Rows that are not one request's own spend never add to the window. *)
          append_gateway_row costs ~agent:"keeper-a" ~turn:4 ~billing_source:"go-plus"
            ~allowance_usd:0.99 Raw_turn_total;
          append_gateway_row costs ~agent:"keeper-a" ~turn:4 ~cost_usd:0.4
            ~billing_source:"go-plus" ~allowance_usd:7.0 Resolved;
          (* A request of a provider that reports no gateway spend. *)
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"keeper-a" ~turn:5 ~input_tokens:10 ~output_tokens:5
                  ~cost_usd:0.0 Raw_per_request));
          (* A damaged value skips its row. *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ Gateway_spend_fields.allowance_usd_key, `Float (-1.0) ]
               (cost_row ~agent:"keeper-a" ~turn:6 ~input_tokens:10 ~output_tokens:5
                  ~cost_usd:0.0 Raw_per_request));
          let window =
            KE.read_gateway_spend_window ~masc_root:root ~now:(Unix.time ()) ~days:1
            |> Result.get_ok
          in
          check int "one day carries spend" 1 window.KE.Gateway_spend.days_with_rows;
          check
            (list (pair string (option string)))
            "one row per Keeper and label, sorted"
            [ "keeper-a", Some "future-plan"; "keeper-a", Some "go-plus"; "keeper-b", Some "go" ]
            (List.map
               (fun (row : KE.Gateway_spend.row) ->
                  row.KE.Gateway_spend.keeper, row.KE.Gateway_spend.billing_source)
               window.KE.Gateway_spend.rows);
          let go_plus =
            gateway_row window ~keeper:"keeper-a" ~billing_source:(Some "go-plus") |> Option.get
          in
          check int "go-plus requests" 3 go_plus.KE.Gateway_spend.requests;
          check int "go-plus requests with an allowance" 2
            go_plus.KE.Gateway_spend.requests_with_allowance;
          near "go-plus allowance" 0.75 go_plus.KE.Gateway_spend.allowance_usd;
          let future =
            gateway_row window ~keeper:"keeper-a" ~billing_source:(Some "future-plan")
            |> Option.get
          in
          check int "unknown label requests" 1 future.KE.Gateway_spend.requests;
          near "unknown label allowance" 1.0 future.KE.Gateway_spend.allowance_usd;
          let go = gateway_row window ~keeper:"keeper-b" ~billing_source:(Some "go") |> Option.get in
          check int "label without allowance: requests" 1 go.KE.Gateway_spend.requests;
          check int "label without allowance: with allowance" 0
            go.KE.Gateway_spend.requests_with_allowance;
          near "label without allowance: sum" 0.0 go.KE.Gateway_spend.allowance_usd;
          (* The month view still adds only resolved spend. *)
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          near "month cost is the resolved row alone" 0.4
            (keeper_row view "keeper-a" |> Option.get).KE.cost_usd) )
  ; ( "a window that ends after the rows' day leaves them out"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          append_gateway_row costs ~agent:"keeper-a" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.25 Raw_per_request;
          let now = Unix.time () +. (3.0 *. 86_400.0) in
          let read days =
            KE.read_gateway_spend_window ~masc_root:root ~now ~days |> Result.get_ok
          in
          check int "two days ending three days on: today is outside" 0
            (List.length (read 2).KE.Gateway_spend.rows);
          let four = read 4 in
          check int "four days ending three days on: today is the oldest day" 1
            (List.length four.KE.Gateway_spend.rows);
          check string "window starts today" (utc_day (Unix.time ()))
            four.KE.Gateway_spend.first_day;
          check string "window ends at now's day" (utc_day now) four.KE.Gateway_spend.last_day) )
  ; ( "rows appended after a read show up on the next read"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          let requests () =
            let window =
              KE.read_gateway_spend_window ~masc_root:root ~now:(Unix.time ()) ~days:1
              |> Result.get_ok
            in
            match gateway_row window ~keeper:"keeper-a" ~billing_source:(Some "go-plus") with
            | Some row -> row.KE.Gateway_spend.requests
            | None -> 0
          in
          append_gateway_row costs ~agent:"keeper-a" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.25 Raw_per_request;
          check int "first read" 1 (requests ());
          append_gateway_row costs ~agent:"keeper-a" ~turn:2 ~billing_source:"go-plus"
            ~allowance_usd:0.25 Raw_per_request;
          check int "after an append" 2 (requests ())) )
  ; ( "read_gateway_spend_window_for_reader filters rows and days_with_rows"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          let now = Unix.time () in
          let yesterday = now -. 86_400.0 in
          let row_at ~ts ~agent ~turn ~billing_source ~allowance_usd =
            Dated_jsonl.append_at costs ~ts
              (CL.to_json
                 ~extra_fields:
                   (Gateway_spend_fields.to_fields
                      (Some
                         { Gateway_spend_fields.billing_source = Some billing_source
                         ; list_cost_usd = Some 0.1
                         ; allowance_usd = Some allowance_usd
                         }))
                 (cost_row ~agent ~turn ~input_tokens:10 ~output_tokens:5 ~cost_usd:0.0
                    Raw_per_request))
          in
          row_at ~ts:now ~agent:"keeper-vis" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.25;
          row_at ~ts:now ~agent:"keeper-hid" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.75;
          row_at ~ts:yesterday ~agent:"keeper-hid" ~turn:2 ~billing_source:"go"
            ~allowance_usd:0.50;
          let full =
            KE.read_gateway_spend_window ~masc_root:root ~now ~days:2 |> Result.get_ok
          in
          check int "full days_with_rows" 2 full.KE.Gateway_spend.days_with_rows;
          check int "full rows" 3 (List.length full.KE.Gateway_spend.rows);
          let scoped =
            KE.read_gateway_spend_window_for_reader
              ~reads_keeper:(String.equal "keeper-vis")
              ~masc_root:root ~now ~days:2
            |> Result.get_ok
          in
          check int "scoped days_with_rows excludes hidden-only day" 1
            scoped.KE.Gateway_spend.days_with_rows;
          check (list string) "scoped keepers" [ "keeper-vis" ]
            (List.map (fun (r : KE.Gateway_spend.row) -> r.KE.Gateway_spend.keeper)
               scoped.KE.Gateway_spend.rows);
          let empty =
            KE.read_gateway_spend_window_for_reader
              ~reads_keeper:(Fun.const false)
              ~masc_root:root ~now ~days:2
            |> Result.get_ok
          in
          check int "empty reader days_with_rows" 0 empty.KE.Gateway_spend.days_with_rows;
          check int "empty reader rows" 0 (List.length empty.KE.Gateway_spend.rows)) )
  ; ( "a window needs at least one day and a real time"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          check bool "zero days is an error" true
            (Result.is_error
               (KE.read_gateway_spend_window ~masc_root:root ~now:(Unix.time ()) ~days:0));
          check bool "a time that is not finite is an error" true
            (Result.is_error
               (KE.read_gateway_spend_window ~masc_root:root ~now:Float.nan ~days:1));
          check bool "a time outside the calendar is an error" true
            (Result.is_error
               (KE.read_gateway_spend_window ~masc_root:root ~now:1e300 ~days:1));
          check int "an empty ledger is an empty window" 0
            (List.length
               (KE.read_gateway_spend_window ~masc_root:root ~now:(Unix.time ()) ~days:1
                |> Result.get_ok)
                 .KE.Gateway_spend.rows)) )
  ]

let () =
  run "Keeper_efficiency"
    [ ("month", month_tests)
    ; ("counted_once", counted_once_tests)
    ; ("cache_and_window", cache_and_window_tests)
    ; ("overlap", overlap_tests)
    ; ("os_mutex", os_mutex_tests)
    ; ("gateway_spend", gateway_spend_tests)
    ]
