open Keeper_scheduling_laws

let string_of_slot_line = function
  | Sl_chat -> "Sl_chat"
  | Sl_autonomous -> "Sl_autonomous"

let string_of_slot_line_opt = function
  | None -> "None"
  | Some line -> "Some " ^ string_of_slot_line line

let string_of_contended_slot = function
  | Cs_lines_alternate -> "Cs_lines_alternate"
  | Cs_operator_chose_chat -> "Cs_operator_chose_chat"

let string_of_selection pp_chat pp_auto = function
  | Ss_none -> "Ss_none"
  | Ss_chat c -> "Ss_chat(" ^ pp_chat c ^ ")"
  | Ss_autonomous a -> "Ss_autonomous(" ^ pp_auto a ^ ")"

let string_of_carrier_form = function
  | Cf_inline -> "Cf_inline"
  | Cf_by_address -> "Cf_by_address"

let string_of_initial_carrier_action = function
  | Ica_keep_inline -> "Ica_keep_inline"
  | Ica_switch_to_address -> "Ica_switch_to_address"

let string_of_carrier_switch_decision = function
  | Csd_unchanged -> "Csd_unchanged"
  | Csd_reproject_to_address -> "Csd_reproject_to_address"

let label_t = Alcotest.testable Format.pp_print_string String.equal

let test_exhaustive_enumerations () =
  Alcotest.(check (list label_t))
    "all_slot_lines"
    [ "Sl_chat"; "Sl_autonomous" ]
    (List.map string_of_slot_line all_slot_lines);
  Alcotest.(check (list label_t))
    "all_contended_slots"
    [ "Cs_lines_alternate"; "Cs_operator_chose_chat" ]
    (List.map string_of_contended_slot all_contended_slots);
  Alcotest.(check (list label_t))
    "all_slot_selections_unit"
    [ "Ss_none"; "Ss_chat(())"; "Ss_autonomous(())" ]
    (List.map
       (string_of_selection (fun () -> "()") (fun () -> "()"))
       all_slot_selections_unit);
  Alcotest.(check (list label_t))
    "all_carrier_forms"
    [ "Cf_inline"; "Cf_by_address" ]
    (List.map string_of_carrier_form all_carrier_forms);
  Alcotest.(check (list label_t))
    "all_initial_carrier_actions"
    [ "Ica_keep_inline"; "Ica_switch_to_address" ]
    (List.map string_of_initial_carrier_action all_initial_carrier_actions);
  Alcotest.(check (list label_t))
    "all_carrier_switch_decisions"
    [ "Csd_unchanged"; "Csd_reproject_to_address" ]
    (List.map string_of_carrier_switch_decision all_carrier_switch_decisions)

let expected_pick contended last_line chat_ready auto_ready =
  match chat_ready, auto_ready with
  | false, false -> None
  | true, false -> Some Sl_chat
  | false, true -> Some Sl_autonomous
  | true, true ->
    (match contended, last_line with
     | Cs_lines_alternate, Some Sl_chat -> Some Sl_autonomous
     | Cs_lines_alternate, (Some Sl_autonomous | None) -> Some Sl_chat
     | Cs_operator_chose_chat, (Some Sl_chat | Some Sl_autonomous | None) ->
       Some Sl_chat)

let test_slot_selection_matrix () =
  let last_lines = [ None; Some Sl_chat; Some Sl_autonomous ] in
  let chat_opts = [ None; Some "chat-runner" ] in
  let auto_opts = [ None; Some 42 ] in
  let checked = ref 0 in
  List.iter
    (fun contended ->
       List.iter
         (fun last_line ->
            List.iter
              (fun chat_opt ->
                 List.iter
                   (fun auto_opt ->
                      incr checked;
                      let chat_ready = Option.is_some chat_opt in
                      let auto_ready = Option.is_some auto_opt in
                      let ctx =
                        Printf.sprintf
                          "(%s, %s, %b, %b)"
                          (string_of_contended_slot contended)
                          (string_of_slot_line_opt last_line)
                          chat_ready
                          auto_ready
                      in
                      let expected_line =
                        expected_pick contended last_line chat_ready auto_ready
                      in
                      let actual_line =
                        pick_slot_line contended last_line chat_ready auto_ready
                      in
                      Alcotest.(check label_t)
                        ("pick_slot_line " ^ ctx)
                        (string_of_slot_line_opt expected_line)
                        (string_of_slot_line_opt actual_line);
                      let sel =
                        select_slot_winner contended last_line chat_opt auto_opt
                      in
                      Alcotest.(check label_t)
                        ("line_of_selection refines pick_slot_line " ^ ctx)
                        (string_of_slot_line_opt actual_line)
                        (string_of_slot_line_opt (line_of_selection sel));
                      let expected_sel =
                        match expected_line with
                        | None -> Ss_none
                        | Some Sl_chat -> Ss_chat "chat-runner"
                        | Some Sl_autonomous -> Ss_autonomous 42
                      in
                      Alcotest.(check label_t)
                        ("select_slot_winner payload " ^ ctx)
                        (string_of_selection Fun.id string_of_int expected_sel)
                        (string_of_selection Fun.id string_of_int sel))
                   auto_opts)
              chat_opts)
         last_lines)
    all_contended_slots;
  Alcotest.(check int) "24 slot combinations checked" 24 !checked

let test_initial_carrier_action () =
  Alcotest.(check label_t)
    "no size refusal stays inline"
    "Ica_keep_inline"
    (string_of_initial_carrier_action (decide_initial_carrier_action false));
  Alcotest.(check label_t)
    "size refusal switches to address"
    "Ica_switch_to_address"
    (string_of_initial_carrier_action (decide_initial_carrier_action true))

let test_carrier_switch_matrix () =
  let bools = [ false; true ] in
  let checked = ref 0 in
  List.iter
    (fun form ->
       List.iter
         (fun has_entries ->
            List.iter
              (fun address_is_shorter ->
                 incr checked;
                 let expected =
                   match form, has_entries, address_is_shorter with
                   | Cf_inline, true, true -> Csd_reproject_to_address
                   | Cf_inline, true, false
                   | Cf_inline, false, (true | false)
                   | Cf_by_address, (true | false), (true | false) ->
                     Csd_unchanged
                 in
                 let actual =
                   decide_carrier_switch form has_entries address_is_shorter
                 in
                 let ctx =
                   Printf.sprintf
                     "(%s, %b, %b)"
                     (string_of_carrier_form form)
                     has_entries
                     address_is_shorter
                 in
                 Alcotest.(check label_t)
                   ("decide_carrier_switch " ^ ctx)
                   (string_of_carrier_switch_decision expected)
                   (string_of_carrier_switch_decision actual))
              bools)
         bools)
    all_carrier_forms;
  Alcotest.(check int) "8 carrier switch combinations checked" 8 !checked

let () =
  Alcotest.run
    "keeper_scheduling_laws"
    [ ( "laws"
      , [ Alcotest.test_case
            "exhaustive enumerations"
            `Quick
            test_exhaustive_enumerations
        ; Alcotest.test_case
            "slot selection 24-cell matrix"
            `Quick
            test_slot_selection_matrix
        ; Alcotest.test_case
            "initial carrier action"
            `Quick
            test_initial_carrier_action
        ; Alcotest.test_case
            "carrier switch 8-cell matrix"
            `Quick
            test_carrier_switch_matrix
        ] )
    ]
