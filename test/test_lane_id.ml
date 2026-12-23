(** A lane's or a machine's wire name reads back as itself, and the required
    exact-output lanes come from one place. *)
open Alcotest
module Machine_lane = Masc.Machine_lane

(* The play room, the machine spectator and the workspace dataset events read a
   machine name through [Machine_lane.of_wire]: the inverse of [to_wire], with no
   other spelling. *)
let test_machine_wire_names_read_back () =
  List.iter
    (fun machine ->
       check bool (Machine_lane.to_wire machine ^ " reads back") true
         (Machine_lane.of_wire (Machine_lane.to_wire machine) = Some machine))
    Machine_lane.all;
  List.iter
    (fun raw ->
       check bool (Printf.sprintf "%S is no machine" raw) true
         (Option.is_none (Machine_lane.of_wire raw)))
    [ ""; "MSX"; " dos"; "msx/"; "machine/msx"; "other" ]
;;

let test_required_ids_are_board_attention_and_hitl () =
  check (list string) "the two required exact-output lanes"
    [ Standalone_lane.to_id Standalone_lane.Hitl_auto_judge
    ; Standalone_lane.to_id Standalone_lane.Board_attention ]
    Standalone_lane.required_ids
;;

(* Retained rows and the TUI read a lane id back through [of_id]. *)
let test_every_standalone_id_reads_back () =
  List.iter
    (fun lane ->
       let id = Standalone_lane.to_id lane in
       check bool (id ^ " reads back as its own lane") true
         (match Standalone_lane.of_id id with
          | Some read -> Standalone_lane.equal read lane
          | None -> false))
    Standalone_lane.all;
  check bool "an id no lane has reads as no lane" true
    (Option.is_none (Standalone_lane.of_id "verifer_exact"))
;;

let () =
  run "lane_id"
    [ ( "machine"
      , [ test_case "machine wire names read back" `Quick test_machine_wire_names_read_back ] )
    ; ( "standalone"
      , [ test_case "required ids are Board Attention and HITL" `Quick
            test_required_ids_are_board_attention_and_hitl
        ; test_case "every standalone id reads back" `Quick test_every_standalone_id_reads_back
        ] )
    ]
;;
