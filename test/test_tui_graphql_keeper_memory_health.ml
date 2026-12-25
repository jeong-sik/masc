(** [Query.keeperMemoryHealth] and [Query.keeperMemoryHealthFleet] as the TUI
    asks and reads them: its generated documents against the live schema, the
    answers through its decoder. A field its ATD selects that the schema does
    not have fails here and not on the Memory screens. *)

open Masc
module Wire = Masc_tui_protocol.Wire_keeper_memory_health
module One_query = Masc_tui_protocol.Keeper_memory_health_graphql_query
module Fleet_query = Masc_tui_protocol.Keeper_memory_health_fleet_graphql_query
module Snapshot = Keeper_memory_health_snapshot
module Age_bins = Keeper_memory_age_bins

let now = Unix.gettimeofday ()
let forty_days_ago = now -. (40. *. 86_400.)
let first_seen = [ now; forty_days_ago; forty_days_ago ]

(* Every count of [alpha] is a number of its own, so a value read into another
   field shows. [alpha] raises each alert a Keeper with a snapshot can raise,
   and [beta] the one of a Keeper without. *)
let keeper_health ~config ~keepers_dir keeper : Snapshot.keeper_health =
  let stored = Snapshot.keeper_health ~config ~keepers_dir keeper in
  match keeper with
  | "alpha" ->
    { stored with
      revision = 12
    ; facts = 3
    ; observed_facts = 2
    ; derived_facts = 1
    ; support_invalidations = 4
    ; snapshot_bytes = 40_960
    ; added = 5
    ; removed = 6
    ; snapshot_present = true
    ; first_seen = Some first_seen
    ; facts_by_hour =
        [ { recorded_at = now -. 3600.; facts = 13 }; { recorded_at = now; facts = 14 } ]
    ; librarian_failures = 7
    ; vision_ingest_errors = 8
    ; read_error = Some "the commit log is locked"
    ; source_facts = 9
    ; source_invalidations = 10
    ; source_read_error = Some "the source store is locked"
    }
  | "beta" -> { stored with librarian_failures = 1 }
  | _ -> { stored with facts = 100; read_error = Some "the private store is locked" }
;;

let with_fleet f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "tui-memory-health-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path)
  @@ fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p keepers_dir;
  List.iter
    (fun keeper ->
      Fs_compat.save_file
        (Filename.concat keepers_dir (keeper ^ ".toml"))
        "[keeper]\ninstructions = \"Remember.\"\n")
    [ "alpha"; "beta"; "secret-k" ];
  (* A complete row that is not JSON: the read skips it and says so. *)
  Fs_compat.save_file
    (Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:"alpha")
    "{not JSON}\n";
  Keeper_memory_health.For_testing.with_runtime ~keeper_health (fun () -> f ~config)
;;

(* A person of the workspace who is not its Admin. *)
let worker () =
  { (Masc_test_deps.operator_caller ()) with Auth_gate.role = Masc_domain.Worker }
;;

let not_the_secret_one keeper = not (String.equal keeper "secret-k")

let ask ~config ~reads_keeper ?keeper query =
  let variables_json =
    Option.map (fun keeper -> `Assoc [ "keeper", `String keeper ]) keeper
  in
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(worker ()) ~reads_keeper
      ?variables_json ~allow_mutations:false ~query ()
  in
  match response.status with
  | `OK -> response.body
  | `Bad_request -> Alcotest.failf "the server refused the document: %s" response.body
;;

let read decode body =
  match decode (Yojson.Safe.from_string body) with
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s in %s" detail body
;;

let fleet ~config ~reads_keeper =
  read Wire.decode_keeper_memory_health_fleet
    (ask ~config ~reads_keeper Fleet_query.compact_query)
;;

let one ~config ~reads_keeper keeper =
  read Wire.decode_keeper_memory_health_single
    (ask ~config ~reads_keeper ~keeper One_query.compact_query)
;;

(* [extensions.code] of the only error. *)
let refusal_code body =
  let open Yojson.Safe.Util in
  match Yojson.Safe.from_string body |> member "errors" with
  | `List [ error ] ->
    (match member "extensions" error with
     | `Assoc _ as extensions -> member "code" extensions |> to_string_option
     | _ -> None)
  | _ -> Alcotest.failf "expected one error in %s" body
;;

let counts (row : Wire.keeper_memory_health_row) =
  [ "revision", row.revision
  ; "facts", row.facts
  ; "observed facts", row.observed_facts
  ; "derived facts", row.derived_facts
  ; "support invalidations", row.support_invalidations
  ; "snapshot bytes", row.snapshot_bytes
  ; "added", row.added
  ; "removed", row.removed
  ; "Librarian failures", row.librarian_failures
  ; "vision errors", row.vision_ingest_errors
  ; "source facts", row.source_facts
  ; "source invalidations", row.source_invalidations
  ]
;;

(* As the panes print an alert. *)
let alert_words (row : Wire.keeper_memory_health_row) =
  List.map
    (fun (alert : Wire.memory_health_alert) ->
      Printf.sprintf "%s/%s"
        (Wire.memory_health_alert_severity_to_string alert.severity)
        (Wire.memory_health_alert_code_to_string alert.code))
    row.alerts
;;

let test_every_value_reaches_its_own_field () =
  with_fleet
  @@ fun ~config ->
  let rows = fleet ~config ~reads_keeper:not_the_secret_one in
  let alpha, beta =
    match rows with
    | [ alpha; beta ] -> alpha, beta
    | rows -> Alcotest.failf "expected two rows, got %d" (List.length rows)
  in
  Alcotest.(check (pair string string)) "the largest stored Memory is first"
    ("alpha", "beta") (alpha.keeper_id, beta.keeper_id);
  Alcotest.(check (list (pair string int))) "counts"
    [ "revision", 12
    ; "facts", 3
    ; "observed facts", 2
    ; "derived facts", 1
    ; "support invalidations", 4
    ; "snapshot bytes", 40_960
    ; "added", 5
    ; "removed", 6
    ; "Librarian failures", 7
    ; "vision errors", 8
    ; "source facts", 9
    ; "source invalidations", 10
    ]
    (counts alpha);
  Alcotest.(check (pair bool bool)) "snapshot present" (true, false)
    (alpha.snapshot_present, beta.snapshot_present);
  Alcotest.(check (option string)) "read error" (Some "the commit log is locked")
    alpha.read_error;
  Alcotest.(check (option string)) "source read error" (Some "the source store is locked")
    alpha.source_read_error;
  Alcotest.(check bool) "a Keeper without a snapshot has no ages" true
    (alpha.age_bins = Some (Age_bins.of_first_seen ~now first_seen)
     && Option.is_none beta.age_bins);
  Alcotest.(check (list (pair (float 0.) int))) "facts by hour"
    [ now -. 3600., 13; now, 14 ] alpha.facts_by_hour;
  Alcotest.(check (list string)) "alerts beside a snapshot"
    [ "warn/snapshot_read_error"
    ; "warn/commit_log_rows_skipped"
    ; "warn/source_snapshot_read_error"
    ; "warn/librarian_failures"
    ; "warn/vision_ingest_errors"
    ]
    (alert_words alpha);
  Alcotest.(check (list string)) "alerts without one" [ "error/librarian_starvation" ]
    (alert_words beta);
  (match alpha.alerts with
   | alert :: _ ->
     Alcotest.(check string) "the alert says why" "the commit log is locked" alert.message
   | [] -> Alcotest.fail "alpha raises no alert");
  let facts, invalidations, alerts, warnings, errors =
    Wire.memory_health_fleet_totals rows
  in
  Alcotest.(check (list int)) "the totals are those of the rows" [ 3; 4; 6; 5; 1 ]
    [ facts; invalidations; alerts; warnings; errors ];
  Alcotest.(check bool) "one Keeper's answer is its fleet row" true
    (one ~config ~reads_keeper:not_the_secret_one "alpha" = Some alpha);
  Alcotest.(check bool) "a Keeper the fleet does not have is no row, not an error" true
    (Option.is_none (one ~config ~reads_keeper:not_the_secret_one "absent"))
;;

let test_a_member_reads_only_their_keepers () =
  with_fleet
  @@ fun ~config ->
  Alcotest.(check (list string)) "the fleet leaves the others out" [ "alpha"; "beta" ]
    (List.map
       (fun (row : Wire.keeper_memory_health_row) -> row.keeper_id)
       (fleet ~config ~reads_keeper:not_the_secret_one));
  let refused =
    ask ~config ~reads_keeper:not_the_secret_one ~keeper:"secret-k" One_query.compact_query
  in
  Alcotest.(check (option string)) "asked by name it is refused" (Some "FORBIDDEN")
    (refusal_code refused);
  Alcotest.(check bool) "and the refusal says nothing of its Memory" false
    (String_util.contains_substring refused "the private store is locked")
;;

let () =
  Alcotest.run "TUI GraphQL keeper memory health"
    [ ( "live schema"
      , [ Alcotest.test_case "every value reaches its own field" `Quick
            test_every_value_reaches_its_own_field
        ; Alcotest.test_case "a member reads only their Keepers" `Quick
            test_a_member_reads_only_their_keepers
        ] )
    ]
;;
