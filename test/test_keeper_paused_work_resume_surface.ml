open Alcotest
open Masc

module Surface = Server_dashboard_http_keeper_api_post.For_testing

let require_ok label = function
  | Ok value -> value
  | Error error -> failf "%s: %s" label error
;;

let test_single_resume_requires_exact_fences () =
  let action_only = `Assoc [ "action", `String "resume" ] in
  (match Surface.parse_resume_request action_only with
   | Error _ -> ()
   | Ok _ -> fail "action-only resume was accepted");
  let parsed =
    Surface.parse_resume_request
      (`Assoc
         [ "action", `String "resume"
         ; "operator_operation_id", `String "dashboard-resume-7"
         ])
    |> require_ok "parse exact Resume_owner"
  in
  check string "exact fences" "dashboard-resume-7" parsed
;;

let () =
  run
    "keeper paused-work resume surface"
    [ ( "resume request contract"
      , [ test_case
            "single requires the operation id"
            `Quick
            test_single_resume_requires_exact_fences
        ] )
    ]
;;
