(** TUI GraphQL [Query.runtimeProbe] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/runtime_probe_graphql/runtime_probe_graphql.atd]
    against the live [Masc.Graphql_api.handle_query] and decodes the server's
    answer through [Masc_tui_protocol.Wire_runtime.decode_runtime_probe]. A
    field the ATD selects that the schema does not have fails the live case.
    Every value of the server's four enums goes through the query and the
    decoder, so a value the TUI cannot read or reads as another state fails
    here. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module View = Masc.Runtime_probe_view
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Probe_query = Masc_tui_protocol.Runtime_probe_graphql_query

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_runtime_probe_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config)

let checked_at = "2026-12-12T00:00:00Z"

let provider runtime_id ~transport ~status ~http_status ~latency_ms ~error :
    View.provider =
  { runtime_id
  ; provider_id = "p-" ^ runtime_id
  ; provider_display_name = "Provider"
  ; model_id = "m"
  ; model_api_name = "m-api"
  ; protocol = "openai"
  ; runtime_kind = "http"
  ; transport
  ; auth_kind = "env"
  ; credential_required = true
  ; auth_present = true
  ; status
  ; http_status
  ; latency_ms
  ; model_count = None
  ; content_type = None
  ; downloaded_bytes = None
  ; endpoint_url = None
  ; probe_url = None
  ; error
  ; checked_at
  }

let envelope ?(refresh_state = View.Refresh_fresh) ?(cache_age_sec = Some 12.5)
    probe : View.envelope =
  { generated_at = "2026-12-12T00:00:01Z"
  ; refreshed_at_unix = Some 1790000000.0
  ; cache_ttl_sec = 30.0
  ; cache_age_sec
  ; cache_hit = cache_age_sec <> None
  ; refresh_state
  ; probe
  }

(* Runs the generated query against the live server with [force] and returns
   the raw answer and the force the reader saw. *)
let ask ~force env_value =
  with_workspace @@ fun ~config ->
  let saw = ref [] in
  let reader ~force =
    saw := force :: !saw;
    env_value
  in
  let resp =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~runtime_probe:reader ~allow_mutations:false
      ~variables_json:(`Assoc [ ("force", `Bool force) ])
      ~query:Probe_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  (Yojson.Safe.from_string resp.body, List.rev !saw)

let decode_ok label json =
  match Wire_runtime.decode_runtime_probe json with
  | Ok p -> p
  | Error msg -> Alcotest.failf "%s: decode_runtime_probe failed: %s" label msg

let test_query_fits_get_budget () =
  let path = Wire_runtime.runtime_probe_path ~force:true () in
  Alcotest.(check bool) "runtime_probe_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "runtime_probe_path well under the 7500-char GET limit"
    true
    (String.length path < 7500);
  Alcotest.(check string) "operation_name" "TuiRuntimeProbeQuery"
    Probe_query.operation_name;
  Alcotest.(check bool) "force=true and force=false are different paths" true
    (Wire_runtime.runtime_probe_path ~force:true ()
     <> Wire_runtime.runtime_probe_path ~force:false ());
  Alcotest.(check bool) "a read that does not say force is force=false" true
    (Wire_runtime.runtime_probe_path ()
     = Wire_runtime.runtime_probe_path ~force:false ())

(* The server accepts the generated query and its answer decodes: the counts,
   the default runtime, each provider's row, the cache fields and the three
   lists reach the snapshot as the server wrote them, and [force] reaches the
   reader as the caller wrote it. *)
let test_live_roundtrip_via_atdgen () =
  let probe =
    View.probe_of_providers ~source:"runtime.toml" ~checked_at
      ~default_runtime_id:(Some "rt-up")
      [ provider "rt-up" ~transport:View.Http ~status:View.Reachable
          ~http_status:(Some 200) ~latency_ms:(Some 12.5) ~error:None
      ; provider "rt-down" ~transport:View.Http ~status:View.Network_error
          ~http_status:None ~latency_ms:(Some 5000.0)
          ~error:(Some "connection refused")
      ; provider "rt-auth" ~transport:View.Http ~status:View.Auth_failed
          ~http_status:(Some 401) ~latency_ms:(Some 80.0) ~error:(Some "401")
      ; provider "rt-cli" ~transport:View.Cli ~status:View.Skipped_cli
          ~http_status:None ~latency_ms:None ~error:None
      ; provider "rt-cli2" ~transport:View.Cli ~status:View.Skipped_cli
          ~http_status:None ~latency_ms:None ~error:None
      ; provider "rt-native" ~transport:View.Http
          ~status:View.Skipped_native_auth ~http_status:None ~latency_ms:None
          ~error:None
      ; provider "rt-sealed" ~transport:View.Http ~status:View.Refused
          ~http_status:None ~latency_ms:None ~error:None
      ]
  in
  let json, saw = ask ~force:true (envelope probe) in
  Alcotest.(check (list bool)) "force reached the reader as written" [ true ] saw;
  let snap = decode_ok "mixed probe" json in
  Alcotest.(check string) "generated_at" "2026-12-12T00:00:01Z" snap.generated_at;
  Alcotest.(check (float 0.0)) "cache_ttl_sec" 30.0 snap.cache_ttl_sec;
  Alcotest.(check (option (float 0.0))) "cache_age_sec" (Some 12.5)
    snap.cache_age_sec;
  Alcotest.(check bool) "cache_hit" true snap.cache_hit;
  Alcotest.(check bool) "refresh_state" true
    (snap.refresh_state = Wire_runtime.Probe_fresh);
  Alcotest.(check bool) "one failed provider among reachable ones is degraded"
    true
    (snap.status = Wire_runtime.Probe_degraded);
  Alcotest.(check (option string)) "default_runtime_id" (Some "rt-up")
    snap.default_runtime_id;
  (* Five different numbers, so a count read from another field shows. *)
  Alcotest.(check (list int)) "runtimes, probed, reachable, failed, skipped"
    [ 7; 3; 1; 2; 4 ]
    [ snap.runtimes_count; snap.probed_count; snap.reachable_count
    ; snap.failed_count; snap.skipped_count ];
  Alcotest.(check (list string)) "errors" probe.errors snap.errors;
  Alcotest.(check (list string)) "observations" probe.observations
    snap.observations;
  Alcotest.(check (list string)) "limitations" probe.limitations
    snap.limitations;
  let row id =
    match
      List.find_opt
        (fun (r : Wire_runtime.provider_probe_row) -> r.runtime_id = id)
        snap.providers
    with
    | Some r -> r
    | None -> Alcotest.failf "no provider row for %s" id
  in
  Alcotest.(check (list string)) "rows keep the server's order"
    [ "rt-up"; "rt-down"; "rt-auth"; "rt-cli"; "rt-cli2"; "rt-native"
    ; "rt-sealed" ]
    (List.map (fun (r : Wire_runtime.provider_probe_row) -> r.runtime_id)
       snap.providers);
  let up = row "rt-up" and down = row "rt-down" and cli = row "rt-cli" in
  Alcotest.(check string) "up status" "reachable" up.status;
  Alcotest.(check (option bool)) "up reachable" (Some true) up.reachable;
  Alcotest.(check (option int)) "up http_status" (Some 200) up.http_status;
  Alcotest.(check (option (float 0.0))) "up latency" (Some 12.5) up.latency_ms;
  Alcotest.(check (option string)) "up has no error" None up.error;
  Alcotest.(check string) "down status" "network_error" down.status;
  Alcotest.(check (option bool)) "down reachable" (Some false) down.reachable;
  Alcotest.(check (option string)) "down error" (Some "connection refused")
    down.error;
  Alcotest.(check bool) "cli transport" true (cli.transport = `Cli);
  Alcotest.(check bool) "http transport" true (up.transport = `Http);
  Alcotest.(check (option bool)) "a provider that was not asked reads null"
    None cli.reachable;
  Alcotest.(check string) "checked_at" checked_at up.checked_at;
  let _, saw_unforced = ask ~force:false (envelope probe) in
  Alcotest.(check (list bool)) "force=false reached the reader as written"
    [ false ] saw_unforced

(* A value the server has not measured is absent in the answer and in the
   snapshot: the age of a value before a probe has landed is null. *)
let test_age_null_before_a_probe_landed () =
  let probe =
    View.degraded_probe ~source:"runtime.toml" ~checked_at
      ~status:View.Warming_up ~error:"probe has not run"
      ~observation:"warming" ~limitation:"none"
  in
  let json, _ =
    ask ~force:false
      (envelope ~cache_age_sec:None ~refresh_state:View.Refresh_warming_up probe)
  in
  let snap = decode_ok "warming" json in
  Alcotest.(check (option (float 0.0))) "no age" None snap.cache_age_sec;
  Alcotest.(check bool) "not a cache hit" false snap.cache_hit;
  Alcotest.(check int) "no providers" 0 (List.length snap.providers)

let expected_probe_status : View.probe_status -> Wire_runtime.probe_status =
  function
  | View.Healthy -> Wire_runtime.Probe_ok
  | View.Idle -> Wire_runtime.Probe_idle
  | View.Degraded -> Wire_runtime.Probe_degraded
  | View.Unavailable -> Wire_runtime.Probe_unreachable
  | View.Unreachable -> Wire_runtime.Probe_unreachable
  | View.Warming_up -> Wire_runtime.Probe_warming

let expected_refresh_state :
    View.refresh_state -> Wire_runtime.probe_refresh_state = function
  | View.Refresh_fresh -> Wire_runtime.Probe_fresh
  | View.Refresh_recent -> Wire_runtime.Probe_recent
  | View.Refresh_served_stale -> Wire_runtime.Probe_served_stale
  | View.Refresh_warming_up -> Wire_runtime.Probe_warming_up

(* Every value of the server's overall status, refresh state and provider
   status reaches the TUI as the state it names. A provider's status keeps the
   spelling the REST body had and its reachable follows the server. *)
let test_every_server_enum_value_reads () =
  List.iter
    (fun status ->
      let probe =
        { (View.degraded_probe ~source:"runtime.toml" ~checked_at
             ~status:View.Degraded ~error:"e" ~observation:"o" ~limitation:"l")
          with
          status
        }
      in
      let json, _ = ask ~force:false (envelope probe) in
      let snap = decode_ok (View.probe_status_to_string status) json in
      Alcotest.(check bool)
        ("probe status " ^ View.probe_status_to_string status)
        true
        (snap.status = expected_probe_status status))
    View.all_of_probe_status;
  List.iter
    (fun refresh_state ->
      let probe =
        View.degraded_probe ~source:"runtime.toml" ~checked_at
          ~status:View.Degraded ~error:"e" ~observation:"o" ~limitation:"l"
      in
      let json, _ = ask ~force:false (envelope ~refresh_state probe) in
      let snap = decode_ok (View.refresh_state_to_string refresh_state) json in
      Alcotest.(check bool)
        ("refresh state " ^ View.refresh_state_to_string refresh_state)
        true
        (snap.refresh_state = expected_refresh_state refresh_state))
    View.all_of_refresh_state;
  let rows =
    List.map
      (fun status ->
        provider
          ("rt-" ^ View.provider_status_to_string status)
          ~transport:View.Http ~status ~http_status:None ~latency_ms:None
          ~error:None)
      View.all_of_provider_status
  in
  let probe =
    View.probe_of_providers ~source:"runtime.toml" ~checked_at
      ~default_runtime_id:None rows
  in
  let json, _ = ask ~force:false (envelope probe) in
  let snap = decode_ok "every provider status" json in
  Alcotest.(check int) "every provider status has a row"
    (List.length View.all_of_provider_status)
    (List.length snap.providers);
  List.iter2
    (fun (sent : View.provider) (got : Wire_runtime.provider_probe_row) ->
      Alcotest.(check string) "provider status spelling"
        (View.provider_status_to_string sent.status)
        got.status;
      Alcotest.(check (option bool))
        ("reachable of " ^ got.status)
        (View.provider_reachable sent)
        got.reachable)
    rows snap.providers;
  Alcotest.(check (option string)) "no default runtime" None
    snap.default_runtime_id

let decode body = Wire_runtime.decode_runtime_probe (Yojson.Safe.from_string body)

let probe_json ?(refresh_state = {|"FRESH"|}) ?(summary_skipped = {|"skipped":0,|})
    ?(cache_hit = "false") ?(providers = "[]") () =
  Printf.sprintf
    {|{"data":{"runtimeProbe":{"generatedAt":"t","cacheTtlSec":30.0,"cacheAgeSec":null,"cacheHit":%s,"refreshState":%s,"probe":{"status":"OK","summary":{"runtimes":0,"probed":0,"reachable":0,"failed":0,%s"defaultRuntimeId":null},"providers":%s,"errors":[],"observations":[],"limitations":[]}}}}|}
    cache_hit refresh_state summary_skipped providers

(* An answer the TUI cannot read is an error, never an empty probe. *)
let test_unreadable_answers_are_errors () =
  let is_error label body =
    match decode body with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected an error" label
  in
  (match decode (probe_json ()) with
   | Ok _ -> ()
   | Error msg -> Alcotest.failf "the baseline answer must decode: %s" msg);
  is_error "GraphQL errors"
    {|{"errors":[{"message":"Runtime probe reader is not configured"}],"data":null}|};
  is_error "no runtimeProbe" {|{"data":{}}|};
  is_error "a refresh state the TUI does not know"
    (probe_json ~refresh_state:{|"STALE_ISH"|} ());
  is_error "a refresh state of another type" (probe_json ~refresh_state:"3" ());
  is_error "a count missing" (probe_json ~summary_skipped:"" ());
  is_error "a negative count" (probe_json ~summary_skipped:{|"skipped":-1,|} ());
  is_error "a quoted count" (probe_json ~summary_skipped:{|"skipped":"3",|} ());
  is_error "a quoted cache hit" (probe_json ~cache_hit:{|"false"|} ());
  let row reachable latency =
    let providers =
      Printf.sprintf
        {|[{"runtimeId":"rt","transport":"HTTP","status":"REACHABLE","reachable":%s,"httpStatus":200,"latencyMs":%s,"error":null,"checkedAt":"t"}]|}
        reachable latency
    in
    probe_json ~providers ()
  in
  ignore (decode_ok "provider with integral latency"
            (Yojson.Safe.from_string (row "true" "0")));
  is_error "quoted reachability" (row {|"false"|} "0");
  is_error "quoted nonfinite latency" (row "true" {|"NaN"|})

let () =
  Alcotest.run "TUI GraphQL runtime probe"
    [ ( "contract"
      , [ Alcotest.test_case "the query fits the GET budget" `Quick
            test_query_fits_get_budget
        ; Alcotest.test_case "the server's answer decodes through atdgen" `Quick
            test_live_roundtrip_via_atdgen
        ; Alcotest.test_case "the age is null before a probe has landed" `Quick
            test_age_null_before_a_probe_landed
        ; Alcotest.test_case "every server enum value reads" `Quick
            test_every_server_enum_value_reads
        ; Alcotest.test_case "an unreadable answer is an error" `Quick
            test_unreadable_answers_are_errors
        ] )
    ]
