(* The zone reader against answers Python's zoneinfo gave for the same
   instants (add-on OCaml RFC #60623, layer 5), and against TZif files
   written here, so a broken footer or key is refused. Footer rules are
   checked against the C library's POSIX answers where zoneinfo differs. *)

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason

(* key, instant, offset east of UTC, local day since 1970-01-01. Only past
   instants: a future one would follow the rule today's tzdata guesses. *)
let system_cases =
  [ "Asia/Seoul", -2208988800, 30472, -25567;  (* 1900, before the first transition *)
    "Asia/Seoul", 547605000, 36000, 6338;  (* 1987-05-10T00:30Z, daylight time *)
    "Asia/Seoul", 1797692399, 32400, 20806;  (* 2026-12-19T23:59:59+09:00 *)
    "Asia/Seoul", 1797692400, 32400, 20807;  (* 2026-12-20T00:00:00+09:00 *)
    "America/New_York", 1710053999, -18000, 19792;  (* last standard second, 2024 *)
    "America/New_York", 1710054000, -14400, 19792;  (* first daylight second, 2024 *)
    "Europe/London", -2208988800, 0, -25567;  (* 1900 *)
    "Pacific/Kiritimati", 788954400, 50400, 9132 ]  (* the day after the date line moved *)

let system_zones () =
  List.iter (fun (key, at, offset, day) ->
    let zone = ok (Iana_zone.load key) in
    let label = Printf.sprintf "%s at %d" key at in
    Alcotest.(check int) (label ^ " offset") offset (Iana_zone.offset_seconds zone at);
    Alcotest.(check int) (label ^ " day") day (Iana_zone.local_day zone at))
    system_cases

let int32 n = let b = Bytes.create 4 in Bytes.set_int32_be b 0 (Int32.of_int n); Bytes.to_string b
let int64 n = let b = Bytes.create 8 in Bytes.set_int64_be b 0 n; Bytes.to_string b
let header ?(version = '2') counts =
  "TZif" ^ String.make 1 version ^ String.make 15 '\000' ^ String.concat "" (List.map int32 counts)
let small_v1 = header [ 0; 0; 0; 0; 1; 4 ] ^ int32 0 ^ "\000\000ZZZ\000"

(* A version 2 file: [v1], which the reader skips, then 64-bit [times]
   switching to the local time types [kinds] names in [offsets]. *)
let tzif ?(v1 = small_v1) ?version ?(times = []) ?(kinds = []) ~offsets footer =
  let types = String.concat "" (List.map (fun offset -> int32 offset ^ "\000\000") offsets) in
  v1 ^ header ?version [ 0; 0; 0; List.length times; List.length offsets; 4 ]
  ^ String.concat "" (List.map int64 times) ^ String.concat "" (List.map (fun k -> String.make 1 (Char.chr k)) kinds)
  ^ types ^ "ZZZ\000" ^ "\n" ^ footer ^ "\n"

(* A version 1 file: one block of 32-bit times and no footer. *)
let tzif_v1 ~times ~kinds ~offsets =
  header ~version:'\000' [ 0; 0; 0; List.length times; List.length offsets; 4 ]
  ^ String.concat "" (List.map int32 times) ^ String.concat "" (List.map (fun k -> String.make 1 (Char.chr k)) kinds)
  ^ String.concat "" (List.map (fun offset -> int32 offset ^ "\000\000") offsets) ^ "ZZZ\000"

let check_offsets label zone cases =
  List.iter (fun (at, expected) ->
    Alcotest.(check int) (Printf.sprintf "%s at %d" label at) expected (Iana_zone.offset_seconds zone at)) cases

let footer_rule () =
  let zone = ok (Iana_zone.of_tzif (tzif ~offsets:[ -18000 ] "EST5EDT,M3.2.0,M11.1.0")) in
  (* 2024-03-10T06:59:59Z and 07:00:00Z, the same answers as New York. *)
  check_offsets "northern" zone [ 1710053999, -18000; 1710054000, -14400 ];
  (* Daylight spans the new year in the south: 2024-01-15 is summer, 2024-07-01 winter. *)
  let south = ok (Iana_zone.of_tzif (tzif ~offsets:[ 36000 ] "AEST-10AEDT,M10.1.0,M4.1.0/3")) in
  check_offsets "southern" south [ 1705276800, 39600; 1719792000, 36000 ];
  let fixed = ok (Iana_zone.of_tzif (tzif ~offsets:[ 12600 ] "<+0330>-3:30")) in
  check_offsets "quoted name, minutes" fixed [ 1705276800, 12600 ];
  (* Daylight ends at local midnight on the first Sunday of January. In
     2040 that is Jan 1, so 2039-12-31T11:00Z is already standard time on
     Dec 31 local; the change of the next year decides it. *)
  let january = ok (Iana_zone.of_tzif (tzif ~offsets:[ 43200 ] "<+12>-12<+13>,M11.1.0,M1.1.0/0")) in
  check_offsets "change in the next year" january [ 2208938399, 46800; 2208942000, 43200; 2208945599, 43200 ];
  Alcotest.(check int) "its local day" 25566 (Iana_zone.local_day january 2208942000);
  (* Daylight ends 167 hours after the last Sunday of December: on
     2052-01-03 the change written for 2051 has not come yet. *)
  let late = ok (Iana_zone.of_tzif (tzif ~offsets:[ 0 ] "XXX0YYY-1,M3.5.0,M12.5.0/167")) in
  check_offsets "change a week late" late [ 2587852800, 3600 ]

let transitions () =
  (* At the last transition its own type answers; after it, the footer. *)
  let zone = ok (Iana_zone.of_tzif (tzif ~times:[ 0L ] ~kinds:[ 1 ] ~offsets:[ 0; 3600 ] "CCC-2")) in
  check_offsets "around the last transition" zone [ -1, 0; 0, 3600; 1, 7200 ];
  (* Times beyond int are read as its ends and keep their order. *)
  let far = ok (Iana_zone.of_tzif (tzif ~times:[ Int64.min_int; -1_000_000_000L ] ~kinds:[ 1; 0 ]
                                      ~offsets:[ 0; 3600 ] "")) in
  check_offsets "a time before int" far [ -1_000_000_001, 3600; -1, 0 ];
  let beyond = ok (Iana_zone.of_tzif (tzif ~times:[ Int64.max_int ] ~kinds:[ 1 ] ~offsets:[ 0; 3600 ] "")) in
  check_offsets "a time after int" beyond [ 0, 0 ];
  (* The version 1 block is skipped, even one with no local time type. *)
  ignore (ok (Iana_zone.of_tzif (tzif ~v1:(header [ 0; 0; 0; 0; 0; 0 ]) ~offsets:[ 0 ] "UTC0")));
  (* A version 1 file's 32-bit times are signed, and the last type holds after them. *)
  let v1 = ok (Iana_zone.of_tzif (tzif_v1 ~times:[ -2147483648; 0 ] ~kinds:[ 1; 0 ] ~offsets:[ 0; 36000 ])) in
  check_offsets "version 1" v1 [ -2147483649, 0; -2147483648, 36000; -1, 36000; 0, 0; 1_000_000_000, 0 ];
  (* 24:59:59 is the largest offset either part may write. *)
  let edge = ok (Iana_zone.of_tzif (tzif ~offsets:[ -89999 ] "<-245959>24:59:59")) in
  check_offsets "the largest offset" edge [ 0, -89999 ]

let local_instants () =
  let check_time label zone local expected =
    Alcotest.(check (option int)) label expected (Iana_zone.first_instant zone ~local)
  in
  (* A narrow intermediate period cannot be found by sampling adjacent days. *)
  let short = ok (Iana_zone.of_tzif
    (tzif ~times:[ 0L; 3600L ] ~kinds:[ 1; 2 ] ~offsets:[ 0; 1800; 3600 ] "")) in
  check_time "initial offset" short (-1) (Some (-1));
  check_time "start of gap" short 0 None;
  check_time "first valid second" short 1800 (Some 0);
  check_time "short-lived offset" short 5399 (Some 3599);
  check_time "second gap" short 5400 None;
  let repeated = ok (Iana_zone.of_tzif
    (tzif ~times:[ 0L; 1800L ] ~kinds:[ 1; 2 ] ~offsets:[ 3600; 1800; 0 ] "")) in
  check_time "earliest of three" repeated 2400 (Some (-1200));
  let hourly = Iana_zone.hourly repeated ~minute:40 in
  Alcotest.(check (pair int int)) "hourly includes the first two readings"
    (-1200, 600) (hourly (-1200));
  Alcotest.(check (pair int int)) "hourly also sees the third reading"
    (600, 2400) (hourly 600);
  let fractional = ok (Iana_zone.of_tzif (tzif ~offsets:[ 0 ] "<+0545>-5:45")) in
  check_time "the only matching offset is in the footer" fractional 20700 (Some 0);
  Alcotest.(check (pair int int)) "a footer-only offset also sets the minute of the hour"
    (0, 3600) (Iana_zone.hourly fractional ~minute:45 0);
  let footer = ok (Iana_zone.of_tzif (tzif ~offsets:[ 0 ] "EST5EDT,M3.2.0,M11.1.0")) in
  check_time "footer spring gap" footer 1710037800 None;
  check_time "footer first autumn 01:30" footer 1730597400 (Some 1730611800)

(* A zone folder written here: the search moves past a folder without the
   file, and stops at a file it cannot read instead of calling it missing. *)
let search_path () =
  let root = Filename.temp_dir "iana_zone" "" in
  let missing = Filename.concat root "missing" and zones = Filename.concat root "zones" in
  Sys.mkdir zones 0o700;
  Sys.mkdir (Filename.concat zones "Test") 0o700;
  Out_channel.with_open_bin (Filename.concat zones "Test/Zone") (fun channel ->
    Out_channel.output_string channel (tzif ~offsets:[ 3600 ] "<+01>-1"));
  let zone = ok (Iana_zone.load ~search_path:[ missing; zones ] "Test/Zone") in
  check_offsets "a written zone" zone [ 0, 3600 ];
  let no_zone = Printf.sprintf "no time zone %S" "Test/Other" in
  Alcotest.(check (result reject string)) "nowhere" (Error no_zone)
    (Result.map (fun _ -> ()) (Iana_zone.load ~search_path:[ missing; zones ] "Test/Other"));
  match Iana_zone.load ~search_path:[ zones; missing ] "Test" with
  | Ok _ -> Alcotest.fail "a folder read as a zone"
  | Error reason ->
    Alcotest.(check bool) "a folder is not a missing zone" false
      (String.equal reason (Printf.sprintf "no time zone %S" "Test"))

let refusals () =
  let refused label = function
    | Ok _ -> Alcotest.failf "%s was accepted" label
    | Error _ -> () in
  List.iter (fun key -> refused key (Iana_zone.load key))
    [ ""; "/etc/passwd"; "../etc/passwd"; "Asia/../Asia/Seoul"; "Asia//Seoul"; "Asia/Seoul "; "Nowhere/Zone" ];
  List.iter (fun (label, footer) -> refused label (Iana_zone.of_tzif (tzif ~offsets:[ 0 ] footer)))
    [ "a J date", "XXX3YYY,J60/1,300/25";
      "daylight with no dates", "EST5EDT";
      "a long offset", "UTC99999999999999999999";
      "a long change time", "EST5EDT,M3.2.0/99999999999999999999,M11.1.0";
      "an offset over 24 hours", "AAA-30" ];
  (* A flipped high bit in a type's offset (36000 with 2^25 set, and with
     the sign bit set) is a damaged file, not a far zone. *)
  List.iter (fun offset -> refused (Printf.sprintf "type offset %d" offset)
                (Iana_zone.of_tzif (tzif ~offsets:[ offset ] "")))
    [ 33590432; -2147447648; 90000; -90000 ];
  refused "a version 1 type offset"
    (Iana_zone.of_tzif (tzif_v1 ~times:[] ~kinds:[] ~offsets:[ 33590432 ]));
  refused "headers naming two versions" (Iana_zone.of_tzif (tzif ~version:'X' ~offsets:[ 0 ] "UTC0"));
  Alcotest.(check (result reject string)) "trailing space names its cause"
    (Error "the footer has an unexpected character")
    (Result.map (fun _ -> ()) (Iana_zone.of_tzif (tzif ~offsets:[ 0 ] "UTC0 ")));
  refused "not TZif" (Iana_zone.of_tzif ("TZjf2" ^ String.make 60 '\000'));
  refused "a cut header" (Iana_zone.of_tzif (String.sub small_v1 0 40));
  let whole = tzif ~times:[ 0L ] ~kinds:[ 0 ] ~offsets:[ 0 ] "UTC0" in
  refused "a cut block" (Iana_zone.of_tzif (String.sub whole 0 (String.length small_v1 + 50)))

let () =
  Alcotest.run "iana_zone"
    [ "zone", [ Alcotest.test_case "system zones answer as zoneinfo does" `Quick system_zones;
                Alcotest.test_case "the footer rule takes the latest change" `Quick footer_rule;
                Alcotest.test_case "transitions and their edges" `Quick transitions;
                Alcotest.test_case "which instant a local clock means" `Quick local_instants;
                Alcotest.test_case "bad keys and files are refused" `Quick refusals;
                Alcotest.test_case "the search path" `Quick search_path ] ]
