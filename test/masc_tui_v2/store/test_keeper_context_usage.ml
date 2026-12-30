open Alcotest
module Usage = Masc_tui_store.Keeper_context_usage

let measured : Turn_record.usage =
  { input_tokens = Some 100
  ; output_tokens = Some 12
  ; cache_read_input_tokens = Some 40
  ; cache_creation_input_tokens = None
  ; scope = Per_request
  ; input_provenance = Some Measured_request
  }

let window = Usage.window_counts ~provider_window:(Some 150) ~configured_window:(Some 250)
let ratio = option (float 1e-12)

let test_scope () =
  check (option (pair int int)) "provider window" (Some (100, 150)) (window measured);
  check (option (pair int int)) "configured window when unreported" (Some (100, 250))
    (Usage.window_counts ~provider_window:None ~configured_window:(Some 250) measured);
  check (option (pair int int)) "an invalid reading is not a full window" None
    (window { measured with input_tokens = Some 160 });
  List.iter
    (fun (scope, hit) ->
       let usage = { measured with scope; input_provenance = None } in
       check (option (pair int int)) "no aggregate occupancy" None (window usage);
       check (option int) "no aggregate request trend" None (Usage.request_input usage);
       check ratio "only a measured turn total has a weighted ratio" hit
         (Usage.cache_hit_ratio usage))
    [ Runtime_usage_scope.Turn_total, Some 0.4
    ; Conversation_cumulative, None
    ; Usage_scope_unavailable, None
    ]

let test_provenance () =
  check ratio "legacy client totals remain totals" (Some 0.4)
    (Usage.cache_hit_ratio { measured with scope = Turn_total });
  List.iter
    (fun source ->
       let held = { measured with scope = Turn_total; input_provenance = Some source } in
       check ratio "occupancy cannot serve as a client total" None (Usage.cache_hit_ratio held))
    [ Turn_input_provenance.Context_estimate; Agent_held_context ];
  List.iter
    (fun input_provenance ->
       let usage = { measured with input_provenance } in
       check bool "only identified context can fill a window"
         (Option.is_some input_provenance) (Option.is_some (window usage));
       check (option int) "not a dispatched input" None (Usage.request_input usage);
       check ratio "no cache inference" None (Usage.cache_hit_ratio usage))
    [ Some Turn_input_provenance.Context_estimate; Some Agent_held_context; None ]

let test_cache_counts () =
  check ratio "a read alone is enough" (Some 0.4) (Usage.cache_hit_ratio measured);
  List.iter
    (fun (read, write) ->
       let usage =
         { measured with cache_read_input_tokens = read; cache_creation_input_tokens = write }
       in
       check ratio "missing or inconsistent cache counts" None (Usage.cache_hit_ratio usage))
    [ None, Some 0; Some (-1), None; Some 101, None; Some 80, Some 21
    ; Some 0, Some (-1); Some max_int, Some max_int ];
  check ratio "inconsistent counts near the integer limit" None
    (Usage.cache_hit_ratio { measured with input_tokens = Some max_int;
      cache_read_input_tokens = Some max_int; cache_creation_input_tokens = Some 1 });
  let cold = { measured with cache_read_input_tokens = Some 0 } in
  check ratio "explicit cold read" (Some 0.) (Usage.cache_hit_ratio cold);
  check ratio "empty input has no ratio" None
    (Usage.cache_hit_ratio { cold with input_tokens = Some 0 });
  let plain = { cold with cache_creation_input_tokens = Some 0 } in
  check (option (pair int int)) "unknown writes cannot establish cost" None
    (Usage.plain_rate_counts cold);
  check (option (pair int int)) "both zero counts allow plain pricing" (Some (100, 12))
    (Usage.plain_rate_counts plain);
  check (option (pair int int)) "cumulative counts cannot price a request" None
    (Usage.plain_rate_counts { plain with scope = Conversation_cumulative })

let test_coverage () =
  let split paired_input paired_read =
    Usage.coverage ~total:200 ~paired_input ~paired_read
    |> Option.map (fun (c : Usage.coverage) -> c.reads, c.other, c.unknown)
  in
  let counts = option (triple int int int) in
  check counts "partial reporting keeps unpaired input separate"
    (Some (70, 30, 100)) (split (Some 100) (Some 70));
  check counts "reported zero is a measured cold input"
    (Some (0, 200, 0)) (split (Some 200) (Some 0));
  List.iter (fun (input, read) ->
    check counts "unusable pair cannot imply cold input" None (split input read))
    [ None, None; Some 0, Some 0; Some 100, None; Some 100, Some 101; Some 201, Some 30 ]

let () =
  run "keeper context usage"
    [ "observations",
      [ test_case "usage scope" `Quick test_scope
      ; test_case "provenance" `Quick test_provenance
      ; test_case "cache accounting" `Quick test_cache_counts
      ; test_case "aggregate cache coverage" `Quick test_coverage
      ] ]
