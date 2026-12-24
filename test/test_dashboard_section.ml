module Section = Dashboard_section

let test_exact_budget () =
  let before = [ "header\n메타"; "🪶" ] and after = [ "messages"; "footer" ] in
  let compare min_border_length pending_more rows =
    let output ?max_rows () =
      let text = Section.format ~min_border_length (Section.tasks ?max_rows ~pending_more rows) in
      String.concat "\n\n" (before @ [text] @ after)
    in
    let full = output () in
    let alternatives =
      List.init (List.length rows) (fun i -> output ~max_rows:i ()) |> List.rev
    in
    let reference budget =
      if String.length full <= budget then full
      else match List.find_opt (fun s -> String.length s <= budget) alternatives with
        | Some s -> s
        | None -> output ~max_rows:0 ()
    in
    let verify max_bytes =
      let actual = Section.render_with_tasks ~min_border_length ~max_bytes
          ~before ~after ~pending_more rows in
      let expected = reference max_bytes in
      if not (String.equal expected actual) then
        Alcotest.(check string) (Printf.sprintf "task prefix at %d bytes" max_bytes) expected actual
    in
    List.iter verify [ min_int; -1; 0; max_int ];
    List.iter (fun s ->
      let size = String.length s in
      List.iter verify [ size - 1; size; size + 1 ]) (full :: alternatives)
  in
  List.iter (fun width ->
    List.iter (fun hidden ->
      List.iter (compare width hidden)
        [ []; [""]; ["😀"]; ["\n"; "ㄱ"; "first\nsecond"]
        ; List.init 12 (fun i -> String.make i 'x')
        ; List.init 101 (fun i -> string_of_int i ^ " 작업") ])
      [ -1; 0; 1; 9; 99 ])
    [ 0; 80 ]

let () =
  Alcotest.run "Dashboard sections"
    [ "byte budget", [ Alcotest.test_case "longest complete task prefix" `Quick test_exact_budget ] ]
