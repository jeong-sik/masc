module R = Read_drop_reason

let test_tail_partial_write_is_its_own_reason () =
  Alcotest.(check string)
    "wire string"
    "tail_partial_write"
    (R.to_wire R.Tail_partial_write)
;;

let test_rfc_0134_wire_strings () =
  (* The wire mapping is part of the public contract: these exact byte
     strings are the [reason] label of the persistence read-drop counter.
     Pin them here so a typo in the serialiser cannot drift them
     silently. *)
  Alcotest.(check string)
    "Concurrent_removal wire = \"concurrent_removal\""
    "concurrent_removal"
    (R.to_wire R.Concurrent_removal);
  Alcotest.(check string)
    "Transient_fd_pressure wire = \"transient_fd_pressure\""
    "transient_fd_pressure"
    (R.to_wire R.Transient_fd_pressure)
;;

let () =
  Alcotest.run
    "read_drop_reason"
    [ ( "rfc-0134 pr-1"
      , [ Alcotest.test_case
            "new variants emit stable wire strings"
            `Quick
            test_rfc_0134_wire_strings
        ; Alcotest.test_case
            "tail_partial_write emits its own wire string"
            `Quick
            test_tail_partial_write_is_its_own_reason

        ] )
    ]
;;
