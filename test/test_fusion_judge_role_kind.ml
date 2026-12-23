(* The judge role kind is one closed set spelled once, in [Fusion_types]: a
   saved seat graph names its judges with it. These pin that the spelling
   round-trips and that an unknown spelling is refused. *)

open Alcotest

let kinds =
  [ Fusion_types.Judge_single
  ; Fusion_types.Judge_refine
  ; Fusion_types.Judge_first
  ; Fusion_types.Judge_meta
  ; Fusion_types.Judge_stage_meta
  ; Fusion_types.Judge_final_meta
  ]
;;

let kind = testable Fusion_types.pp_judge_role_kind Fusion_types.equal_judge_role_kind

let test_every_label_round_trips () =
  List.iter
    (fun k ->
       let label = Fusion_types.judge_role_kind_label k in
       check (result kind string) label (Ok k) (Fusion_types.judge_role_kind_of_label label))
    kinds
;;

let test_an_unknown_label_is_refused () =
  check
    (result kind string)
    "jury"
    (Error {|unknown fusion judge role "jury"|})
    (Fusion_types.judge_role_kind_of_label "jury")
;;

let () =
  run
    "fusion_judge_role_kind"
    [ ( "one spelling"
      , [ test_case "every label round-trips" `Quick test_every_label_round_trips
        ; test_case "an unknown label is refused" `Quick test_an_unknown_label_is_refused
        ] )
    ]
;;
