(* Stage 1 of
   docs/rfc/RFC-a-keeper-reads-the-operator-situation-from-dashboard-devices.md:
   the places file and where a position stands against it. Every coordinate
   here is made up. *)

module Places = Operator_context_places
module Fit = Operator_context_place_fit
module Places_file = Operator_context_places_file

let place ~name ~latitude ~longitude ~radius_m =
  match Places.make ~name ~latitude ~longitude ~radius_m with
  | Ok place -> place
  | Error (_ : Places.invalid) -> Alcotest.failf "made-up place %S was refused" name
;;

let position ~latitude ~longitude ~accuracy_m =
  match Fit.position ~latitude ~longitude ~accuracy_m with
  | Ok position -> position
  | Error (_ : Fit.position_error) -> Alcotest.fail "made-up position was refused"
;;

let fit_text = function
  | Fit.Inside -> "inside"
  | Fit.Overlapping -> "overlapping"
  | Fit.Outside -> "outside"
;;

let read_text = function
  | Fit.Judged fit -> fit_text fit
  | Fit.Not_judged_changed -> "not judged: changed"
  | Fit.Not_judged_new -> "not judged: new"
;;

let fits judgement =
  List.map (fun ((judged : Fit.judged_place), fit) -> judged.name, fit_text fit) judgement.Fit.fits
;;

let named = Alcotest.(list (pair string string))

(* One degree of latitude on the mean radius is about 111,195 m, so a
   thousandth of a degree is about 111 m. *)
let office = place ~name:"office" ~latitude:10.0 ~longitude:20.0 ~radius_m:200.0
let annex = place ~name:"annex" ~latitude:10.0015 ~longitude:20.0 ~radius_m:200.0

let test_distance () =
  let one_degree_north = position ~latitude:11.0 ~longitude:20.0 ~accuracy_m:0.0 in
  let distance = Fit.distance_m one_degree_north office in
  Alcotest.(check bool)
    (Printf.sprintf "one degree of latitude is 111,195 m, not %.1f" distance)
    true
    (Float.abs (distance -. 111_194.93) < 1.0)
;;

let test_inside_overlapping_outside () =
  let judge ~latitude ~accuracy_m =
    fits (Fit.judge [ office ] (position ~latitude ~longitude:20.0 ~accuracy_m))
  in
  Alcotest.check named "111 m off with 50 m accuracy" [ "office", "inside" ]
    (judge ~latitude:10.001 ~accuracy_m:50.0);
  Alcotest.check named "111 m off with 100 m accuracy" [ "office", "overlapping" ]
    (judge ~latitude:10.001 ~accuracy_m:100.0);
  Alcotest.check named "1.1 km off with 100 m accuracy" [ "office", "outside" ]
    (judge ~latitude:10.01 ~accuracy_m:100.0);
  Alcotest.check named "the exact centre with no accuracy circle" [ "office", "inside" ]
    (judge ~latitude:10.0 ~accuracy_m:0.0)
;;

let test_two_overlapping_places () =
  let judgement =
    Fit.judge [ office; annex ] (position ~latitude:10.001 ~longitude:20.0 ~accuracy_m:10.0)
  in
  Alcotest.check named "both places are judged, none is picked"
    [ "office", "inside"; "annex", "inside" ]
    (fits judgement)
;;

let test_a_changed_place_is_not_judged () =
  let judgement =
    Fit.judge [ office; annex ] (position ~latitude:10.001 ~longitude:20.0 ~accuracy_m:10.0)
  in
  let moved_office = place ~name:"office" ~latitude:10.0 ~longitude:20.0 ~radius_m:300.0 in
  let home = place ~name:"home" ~latitude:12.0 ~longitude:22.0 ~radius_m:100.0 in
  Alcotest.check named "same places read the kept fits"
    [ "office", "inside"; "annex", "inside" ]
    (List.map (fun (name, read) -> name, read_text read) (Fit.read judgement [ office; annex ]));
  Alcotest.check named "a moved place and a new one are not judged; a gone one is left out"
    [ "office", "not judged: changed"; "home", "not judged: new" ]
    (List.map (fun (name, read) -> name, read_text read) (Fit.read judgement [ moved_office; home ]))
;;

let test_accuracy_alone_keeps_the_fits () =
  let judge accuracy_m =
    Fit.judge [ office ] (position ~latitude:10.001 ~longitude:20.0 ~accuracy_m)
  in
  Alcotest.(check bool) "10 m and 20 m accuracy fit the same" true
    (Fit.same_fits (judge 10.0) (judge 20.0));
  Alcotest.(check bool) "50 m and 100 m accuracy do not" false
    (Fit.same_fits (judge 50.0) (judge 100.0))
;;

let test_position_refusals () =
  let refused ~latitude ~longitude ~accuracy_m =
    match Fit.position ~latitude ~longitude ~accuracy_m with
    | Ok (_ : Fit.position) -> "accepted"
    | Error Fit.Latitude_out_of_range -> "latitude"
    | Error Fit.Longitude_out_of_range -> "longitude"
    | Error Fit.Accuracy_out_of_range -> "accuracy"
  in
  Alcotest.(check string) "latitude past 90" "latitude"
    (refused ~latitude:90.5 ~longitude:0.0 ~accuracy_m:1.0);
  Alcotest.(check string) "longitude past -180" "longitude"
    (refused ~latitude:0.0 ~longitude:(-180.5) ~accuracy_m:1.0);
  Alcotest.(check string) "negative accuracy" "accuracy"
    (refused ~latitude:0.0 ~longitude:0.0 ~accuracy_m:(-1.0));
  Alcotest.(check string) "accuracy that is not a number" "accuracy"
    (refused ~latitude:0.0 ~longitude:0.0 ~accuracy_m:Float.nan);
  let some_digest = Fit.digest (place ~name:"office" ~latitude:10.0 ~longitude:20.0 ~radius_m:150.0) in
  let stored ~name ~accuracy_m =
    match Fit.stored_judgement ~fits:[ name, some_digest, Fit.Inside ] ~accuracy_m with
    | Some (_ : Fit.judgement) -> "accepted"
    | None -> "refused"
  in
  Alcotest.(check string) "a stored judgement" "accepted" (stored ~name:"office" ~accuracy_m:0.0);
  Alcotest.(check string) "stored with a blank name" "refused" (stored ~name:"" ~accuracy_m:1.0);
  Alcotest.(check string) "stored with an untrimmed name" "refused" (stored ~name:"office " ~accuracy_m:1.0);
  Alcotest.(check string) "stored with a name that is not UTF-8" "refused" (stored ~name:"\xff" ~accuracy_m:1.0);
  Alcotest.(check string) "stored with a negative accuracy" "refused" (stored ~name:"office" ~accuracy_m:(-0.5));
  Alcotest.(check string) "stored with an infinite accuracy" "refused"
    (stored ~name:"office" ~accuracy_m:Float.infinity)
;;

let rejection =
  Alcotest.testable
    (fun formatter error ->
      Format.pp_print_string formatter (Places_file.error_to_string (Places_file.Rejected error)))
    ( = )
;;

let parse_error source =
  match Places.parse source with
  | Ok (_ : Places.place list) -> Alcotest.failf "accepted %S" source
  | Error error -> error
;;

let entry = "[[place]]\nname = \"office\"\nlatitude = 10.0\nlongitude = 20\nradius_m = 150\n"

let test_refused_files_name_no_value () =
  let check label expected source = Alcotest.check rejection label expected (parse_error source) in
  check "unknown top-level key" (Places.Unknown_top_level_key { key = "zone" }) "zone = 1\n";
  check "place that is not a list of tables" Places.Not_a_place_list "place = 1\n";
  check "unknown key" (Places.Unknown_key { entry = 1; key = "colour" }) (entry ^ "colour = 1\n");
  check "missing key"
    (Places.Missing_key { entry = 1; key = Places.Radius_m })
    "[[place]]\nname = \"office\"\nlatitude = 10.0\nlongitude = 20.0\n";
  check "wrong type"
    (Places.Wrong_type { entry = 1; key = Places.Latitude })
    "[[place]]\nname = \"office\"\nlatitude = \"north\"\nlongitude = 20.0\nradius_m = 1\n";
  check "blank name" (Places.Empty_name { entry = 1 })
    "[[place]]\nname = \"  \"\nlatitude = 10.0\nlongitude = 20.0\nradius_m = 1\n";
  check "same name twice" (Places.Duplicate_name { name = "office" }) (entry ^ "\n" ^ entry);
  (* The type has no field for the value, so 123.456 cannot leak through it. *)
  check "latitude out of range"
    (Places.Out_of_range { entry = 2; key = Places.Latitude })
    (entry
     ^ "\n[[place]]\nname = \"far\"\nlatitude = 123.456\nlongitude = 20.0\nradius_m = 1\n");
  check "radius of 0"
    (Places.Out_of_range { entry = 1; key = Places.Radius_m })
    "[[place]]\nname = \"office\"\nlatitude = 10.0\nlongitude = 20.0\nradius_m = 0\n";
  check "a single [place] table" Places.Not_a_place_list
    "[place]\nname = \"office\"\nlatitude = 10.0\nlongitude = 20.0\nradius_m = 1\n";
  check "nan" (Places.Out_of_range { entry = 1; key = Places.Latitude })
    "[[place]]\nname = \"office\"\nlatitude = nan\nlongitude = 20.0\nradius_m = 1\n";
  check "inf" (Places.Out_of_range { entry = 1; key = Places.Radius_m })
    "[[place]]\nname = \"office\"\nlatitude = 10.0\nlongitude = 20.0\nradius_m = inf\n";
  (* Otoml's own message for this file quotes "-33.8688"; the log text does not. *)
  (match parse_error "[[place]]\nname = \"office\"\n-33.8688\n" with
   | Places.Not_toml { parser_message = (_ : string) } as error ->
     Alcotest.(check string) "the log text names no value" "places file refused: not TOML"
       (Places_file.error_to_string (Places_file.Rejected error))
   | other ->
     Alcotest.failf "a bare number read as %s" (Places_file.error_to_string (Places_file.Rejected other)));
  match parse_error "[[place]\nname =" with
  | Places.Not_toml { parser_message = (_ : string) } -> ()
  | other -> Alcotest.failf "not TOML read as %s" (Places_file.error_to_string (Places_file.Rejected other))
;;

let place_text (place : Places.place) =
  Printf.sprintf "%S %h %h %h" place.name place.latitude place.longitude place.radius_m
;;

let places = Alcotest.(list (testable (fun formatter place -> Format.pp_print_string formatter (place_text place)) ( = )))

let parsed source =
  match Places.parse source with
  | Ok places -> places
  | Error error -> Alcotest.failf "refused: %s" (Places_file.error_to_string (Places_file.Rejected error))
;;

let test_encode_reads_back () =
  let odd = place ~name:"a \"quoted\" \\ name\twith\ncontrol \001 and 한글" ~latitude:(-33.123456789012345)
      ~longitude:179.99999999999997 ~radius_m:0.1
  in
  let whole = place ~name:"whole" ~latitude:37.0 ~longitude:(-122.0) ~radius_m:150.0 in
  Alcotest.check places "the same list comes back" [ odd; whole ] (parsed (Places.encode [ odd; whole ]));
  Alcotest.check places "an empty file is no places" [] (parsed "");
  (match Places.make ~name:"cut \xED\xB0\x80 emoji" ~latitude:10.0 ~longitude:20.0 ~radius_m:1.0 with
   | Error Places.Name_not_utf_8 -> ()
   | Ok (_ : Places.place) | Error (Places.Blank_name | Places.Outside_range _) ->
     Alcotest.fail "a name that is not UTF-8 was not refused as such");
  let equator = place ~name:"equator" ~latitude:(-0.0) ~longitude:(-0.0) ~radius_m:1.0 in
  (match parsed (Places.encode [ equator ]) with
   | [ back ] ->
     Alcotest.(check string) "-0.0 keeps its digest after a save"
       (Fit.digest_to_hex (Fit.digest equator)) (Fit.digest_to_hex (Fit.digest back))
   | (_ : Places.place list) -> Alcotest.fail "one place did not read back as one");
  Alcotest.check places "integers are numbers and the inline list is the same list"
    [ place ~name:"office" ~latitude:10.0 ~longitude:20.0 ~radius_m:150.0 ]
    (parsed "place = [{ name = \"office\", latitude = 10, longitude = 20.0, radius_m = 150 }]\n")
;;

let rec remove_tree path =
  if Sys.is_directory path
  then (
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path)
  else Sys.remove path
;;

let with_places_path run =
  let dir = Filename.temp_dir "masc-operator-places" "" in
  Fun.protect
    ~finally:(fun () ->
      (* Fun.protect would hide the test's own failure behind this one. *)
      try remove_tree dir with
      | Sys_error detail -> prerr_endline ("test_operator_context_places: temp dir left: " ^ detail))
    (fun () -> run (Filename.concat dir "places.toml"))
;;

let ok_or_fail = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Places_file.error_to_string error)
;;

let owner_only = 0o600
let permission_bits = 0o777
let readable_by_all = 0o644
let read_file path = In_channel.with_open_bin path In_channel.input_all
let office_150 = place ~name:"office" ~latitude:10.0 ~longitude:20.0 ~radius_m:150.0

let test_save_replace_delete () =
  with_places_path (fun path ->
    Alcotest.check places "no file is no places" [] (ok_or_fail (Places_file.list ~path));
    Alcotest.(check bool) "reading made no file" false (Sys.file_exists path);
    Alcotest.(check bool) "a new place replaces nothing" false (ok_or_fail (Places_file.save ~path office));
    Alcotest.(check int) "the file is the owner's alone" owner_only
      ((Unix.stat path).Unix.st_perm land permission_bits);
    let wider = place ~name:"office" ~latitude:10.0 ~longitude:20.0 ~radius_m:400.0 in
    Alcotest.(check bool) "the same name replaces" true (ok_or_fail (Places_file.save ~path wider));
    Alcotest.(check bool) "a second name is added" false (ok_or_fail (Places_file.save ~path annex));
    Alcotest.check places "replaced in place, added last" [ wider; annex ] (ok_or_fail (Places_file.list ~path));
    Alcotest.(check string) "the file is the whole list once" (Places.encode [ wider; annex ]) (read_file path);
    Alcotest.(check bool) "delete a place that is there" true
      (ok_or_fail (Places_file.delete ~path ~name:"office"));
    Alcotest.(check bool) "delete it again" false (ok_or_fail (Places_file.delete ~path ~name:"office"));
    Alcotest.check places "the other place stays" [ annex ] (ok_or_fail (Places_file.list ~path));
    Alcotest.(check string) "and the file holds only it" (Places.encode [ annex ]) (read_file path))
;;

let test_reading_keeps_a_hand_made_file () =
  with_places_path (fun path ->
    let by_hand = "[[place]]\nname = \"office\"\nlatitude = 10.0\nlongitude = 20.0\nradius_m = 150\n" in
    Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc ] readable_by_all path (fun channel ->
      Out_channel.output_string channel by_hand);
    Unix.chmod path readable_by_all;
    Alcotest.check places "the hand-made place reads" [ office_150 ] (ok_or_fail (Places_file.list ~path));
    Alcotest.(check int) "its mode is as the operator set it" readable_by_all
      ((Unix.stat path).Unix.st_perm land permission_bits))
;;

let test_a_refused_file_is_not_written () =
  with_places_path (fun path ->
    let by_hand = "# typed by hand\n[[place]]\nname = \"office\"\nlatitude = 10.0\n" in
    Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc ] owner_only path (fun channel ->
      Out_channel.output_string channel by_hand);
    let refused label = function
      | Error (Places_file.Rejected (Places.Missing_key { entry = 1; key = Places.Longitude })) -> ()
      | Error error -> Alcotest.failf "%s: %s" label (Places_file.error_to_string error)
      | Ok (_ : bool) -> Alcotest.failf "%s went through" label
    in
    refused "list" (Result.map (fun (_ : Places.place list) -> false) (Places_file.list ~path));
    refused "save" (Places_file.save ~path annex);
    refused "delete" (Places_file.delete ~path ~name:"office");
    Alcotest.(check string) "the file is as the operator left it" by_hand (read_file path))
;;

let () =
  Alcotest.run "operator_context_places"
    [ ( "judgement"
      , [ Alcotest.test_case "haversine distance" `Quick test_distance
        ; Alcotest.test_case "inside, overlapping, outside" `Quick test_inside_overlapping_outside
        ; Alcotest.test_case "two overlapping places" `Quick test_two_overlapping_places
        ; Alcotest.test_case "a changed place is not judged" `Quick test_a_changed_place_is_not_judged
        ; Alcotest.test_case "accuracy alone keeps the fits" `Quick test_accuracy_alone_keeps_the_fits
        ; Alcotest.test_case "position refusals" `Quick test_position_refusals
        ] )
    ; ( "places file"
      , [ Alcotest.test_case "refused files name no value" `Quick test_refused_files_name_no_value
        ; Alcotest.test_case "encode reads back" `Quick test_encode_reads_back
        ; Alcotest.test_case "save, replace and delete" `Quick test_save_replace_delete
        ; Alcotest.test_case "reading keeps a hand-made file" `Quick test_reading_keeps_a_hand_made_file
        ; Alcotest.test_case "a refused file is not written" `Quick test_a_refused_file_is_not_written
        ] )
    ]
;;
