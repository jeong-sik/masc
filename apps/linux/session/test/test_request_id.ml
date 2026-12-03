open Masc_desktop_session

(* keeper_operation_id.ml: 1 to 128 bytes of [A-Za-z0-9_.-]. *)
let server_takes id =
  String.length id >= 1
  && String.length id <= 128
  && String.for_all
       (fun byte ->
         (byte >= 'a' && byte <= 'z') || (byte >= 'A' && byte <= 'Z') || (byte >= '0' && byte <= '9') || byte = '_'
         || byte = '-' || byte = '.')
       id

let version_and_variant () =
  Alcotest.(check string) "zeros" "00000000-0000-4000-8000-000000000000" (Request_id.of_random_bytes (String.make 16 '\x00'));
  Alcotest.(check string) "ones" "ffffffff-ffff-4fff-bfff-ffffffffffff" (Request_id.of_random_bytes (String.make 16 '\xff'));
  Alcotest.check_raises "not 16 bytes" (Invalid_argument "Request_id.of_random_bytes: not 16 bytes") (fun () ->
      ignore (Request_id.of_random_bytes "short"))

let from_the_system () =
  Eio_posix.run @@ fun env ->
  let a = Request_id.make (Eio.Stdenv.secure_random env) and b = Request_id.make (Eio.Stdenv.secure_random env) in
  Alcotest.(check bool) "the server takes it" true (server_takes a);
  Alcotest.(check int) "36 bytes" 36 (String.length a);
  Alcotest.(check bool) "a new one each time" true (a <> b)

let () =
  Alcotest.run "request_id"
    [
      ( "id",
        [
          Alcotest.test_case "version and variant" `Quick version_and_variant;
          Alcotest.test_case "from the system" `Quick from_the_system;
        ] );
    ]
