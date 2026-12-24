(* RFC quotas D12: the runtime view names the Exact lanes and the
   runtimes each walks, so an account only the Librarian calls is in a lane. *)

open Alcotest
open Masc
module Fixture = Exact_output_fixture

let runtime_toml =
  "[providers.exact_lanes_cli]\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n"
;;

let with_runtimes f =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let path = Filename.temp_file "resolved-exact-lanes" ".toml" in
  Out_channel.with_open_bin path (fun oc -> output_string oc runtime_toml);
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      try Sys.remove path with Sys_error _ -> ())
    (fun () ->
       match Runtime.init_default ~config_path:path with
       | Error msg -> failf "fixture runtime.toml should load: %s" msg
       | Ok () -> f ())
;;

let unpublish () =
  match Runtime_exact_output_registry.unpublish () with
  | Ok () -> ()
  | Error error -> fail (Runtime_exact_output_registry.publication_error_to_string error)
;;

let lane ?(enabled = true) owner slot_ids : Runtime_schema.exact_output_lane_decl =
  { owner; enabled; steps = Own []; slot_ids; max_output_tokens = None }
;;

let librarian = Runtime_schema.Builtin Standalone_lane.Librarian
let judge = Runtime_schema.Builtin Standalone_lane.Hitl_auto_judge
let attention = Runtime_schema.Builtin Standalone_lane.Board_attention

let addon =
  match Runtime_schema.exact_lane_owner_of_key "quiz/grade" with
  | Some owner -> owner
  | None -> fail "quiz/grade should name a Lane Add-on exact lane"
;;

(* No server answers: publication reads the catalogue, it sends nothing. *)
let publish lanes =
  let targets =
    [ { Fixture.id = "slot-a"; base_url = "http://127.0.0.1:9" }
    ; { Fixture.id = "slot-b"; base_url = "http://127.0.0.1:9" }
    ]
  in
  match
    Runtime_exact_output_registry.publish ~cli_runtime_ids:[ Fixture.cli_primary_runtime ] ~lanes
      (Fixture.resolver_snapshot ~source:"resolved-exact-lanes" targets)
  with
  | Ok _ -> ()
  | Error error -> fail (Runtime_exact_output_registry.publication_error_to_string error)
;;

let key = Runtime_schema.exact_lane_key
let lanes_t = result (list (pair string (list string))) string

let test_an_unreadable_registry_is_said () =
  unpublish ();
  match Resolved_exact_lanes.runtime_ids () with
  | Error _ -> ()
  | Ok lanes ->
    failf "an unpublished registry should be unreadable, read %d lanes" (List.length lanes)
;;

let test_lanes_in_walk_order () =
  Fun.protect ~finally:unpublish @@ fun () ->
  publish
    [ lane librarian [ Fixture.cli_primary_runtime; "slot-a"; "slot-b" ]
    ; lane ~enabled:false judge [ "slot-a" ]
    ; lane addon [ "slot-b" ]
    ; lane attention [ "slot-missing" ]
    ];
  check lanes_t
    "declared order whatever the kind, an off lane left out, a lane with no admitted slot kept"
    (Ok
       [ key librarian, [ Fixture.cli_primary_runtime; "slot-a"; "slot-b" ]
       ; key addon, [ "slot-b" ]
       ; key attention, []
       ])
    (Resolved_exact_lanes.runtime_ids ())
;;

let config () = Workspace.default_config (Filename.get_temp_dir_name ())

let exact_lanes () = (Runtime_resolved_view.load ~now:0. ~config:(config ())).exact_lanes

let test_the_runtime_view_carries_them () =
  with_runtimes @@ fun () ->
  Fun.protect ~finally:unpublish @@ fun () ->
  unpublish ();
  check bool "an unreadable registry says why" true
    (match exact_lanes () with
     | Exact_lanes_unavailable reason -> String.length reason > 0
     | Exact_lanes_read _ -> false);
  publish [ lane librarian [ "slot-a" ] ];
  match exact_lanes () with
  | Exact_lanes_unavailable reason -> failf "the published registry was not read: %s" reason
  | Exact_lanes_read lanes ->
    check
      (list (pair string (list string)))
      "each lane with the runtime ids it walks"
      [ key librarian, [ "slot-a" ] ]
      (List.map
         (fun ({ exact_lane_id; exact_runtime_ids } : Runtime_resolved_view.exact_lane) ->
            exact_lane_id, exact_runtime_ids)
         lanes)
;;

let () =
  run
    "resolved_exact_lanes"
    [ ( "Exact lanes"
      , [ test_case "an unreadable registry is said" `Quick test_an_unreadable_registry_is_said
        ; test_case "lanes in walk order" `Quick test_lanes_in_walk_order
        ; test_case "the runtime view carries them" `Quick
            test_the_runtime_view_carries_them
        ] )
    ]
;;
