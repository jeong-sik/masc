(* The items are boxed and just allocated, as decoded messages are. *)
let fresh_items count = List.init count (fun index -> ref index)

let test_same_items () =
  List.iter
    (fun count ->
       let items = fresh_items count in
       let array = Large_array.of_list items in
       Alcotest.(check int) "length" count (Array.length array);
       Alcotest.(check bool) "the same items in the same order" true
         (List.for_all2 ( == ) items (Array.to_list array)))
    [ 0; 1; 256; 257; 512; 1000 ]
;;

let test_no_forced_collection () =
  Gc.minor ();
  let items = fresh_items 1000 in
  let collections () = (Gc.quick_stat ()).Gc.minor_collections in
  let before = collections () in
  let array = Large_array.of_list items in
  let after = collections () in
  Alcotest.(check int) "length" 1000 (Array.length array);
  Alcotest.(check int) "minor collections" 0 (after - before)
;;

let () =
  Alcotest.run
    "large_array"
    [ ( "of_list"
      , [ Alcotest.test_case "keeps the items" `Quick test_same_items
        ; Alcotest.test_case "forces no collection" `Quick test_no_forced_collection
        ] )
    ]
;;
