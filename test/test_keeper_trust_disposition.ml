(** Keeper trust disposition: the dashboard's fixture holds every value the
    server sends. *)

open Alcotest
module D = Masc.Keeper_trust_disposition

(* Checks {!Masc.Keeper_trust_disposition.all} against
   [dashboard/src/api/fixtures/trust-dispositions.json] so a value added,
   renamed or removed on the server fails until the fixture changes with it. *)
let test_dashboard_fixture_holds_every_value () =
  let fixture =
    In_channel.with_open_text
      "../dashboard/src/api/fixtures/trust-dispositions.json"
      In_channel.input_all
    |> Yojson.Safe.from_string
  in
  let values =
    match fixture with
    | `List items ->
      List.mapi
        (fun index -> function
           | `String value -> value
           | other ->
             failf "fixture item %d is not a string: %s" index
               (Yojson.Safe.to_string other))
        items
    | other -> failf "fixture is not a list: %s" (Yojson.Safe.to_string other)
  in
  check (list string) "fixture holds one value per disposition, in declaration order"
    (List.map D.to_wire D.all)
    values
;;

let () =
  run
    "keeper_trust_disposition"
    [ ( "wire"
      , [ test_case "dashboard fixture holds every value" `Quick
            test_dashboard_fixture_holds_every_value
        ] )
    ]
;;
