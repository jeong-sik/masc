(* The parts of an invite that hold before any credential is issued: its
   name, the public base URL its link is built on, and the Keeper names it
   cannot take. *)

open Alcotest
module I = Masc.Play_invite

let name raw =
  match I.Name.of_string raw with
  | Ok name -> name
  | Error message -> failf "%S: %s" raw message

let test_name_grammar () =
  List.iter
    (fun raw -> check bool ("accepts " ^ raw) true (Result.is_ok (I.Name.of_string raw)))
    [ "minsu"; "guest1"; "a"; String.make I.max_name_length 'a' ];
  List.iter
    (fun raw -> check bool (Printf.sprintf "refuses %S" raw) true (Result.is_error (I.Name.of_string raw)))
    [ ""; "Minsu"; "1abc"; "a-b"; "a_b"; "a b"; "a.b"; String.make (I.max_name_length + 1) 'a'; "철수" ]

let test_only_an_http_origin_builds_a_link () =
  List.iter
    (fun (why, bad) -> check bool why true (Result.is_error (Public_base_url.parse bad)))
    [ ("scheme missing", "masc.example.com")
    ; ("non-http scheme", "ftp://masc.example.com")
    ; ("uppercase scheme", "HTTP://masc.example.com")
    ; ("host missing", "http://")
    ; ("empty host with path", "http:///play")
    ; ("path present", "https://masc.example.com/subpath")
    ; ("query present", "https://masc.example.com?x=1")
    ; ("fragment present", "https://masc.example.com#frag")
    ; ("userinfo present", "https://user@masc.example.com")
    ; ("out-of-range IPv4 octets", "http://256.256.256.256")
    ; ("too many IPv4 parts", "http://1.2.3.4.5")
    ; ("numeric TLD needs IPv4", "http://example.42")
    ; ("invalid octal IPv4", "http://09")
    ; ("overflowing IPv4", "http://4294967296")
    ; ("bad port", "https://masc.example.com:99999")
    ; ("port 0", "https://masc.example.com:0")
    ; ("blank in base URL", "https://masc.example.com /play")
    ];
  let text_of written =
    Result.map (fun (base : Public_base_url.t) -> base.text) (Public_base_url.parse written)
  in
  List.iter
    (fun good -> check (result string string) good (Ok good) (text_of good))
    [ "http://127.0.0.1"; "http://[::1]:8935"; "https://masc.example.com"
    ; "http://127.1"; "http://0177.0.0.1"; "http://0x7f000001"
    ; "http://127.0.0.1."; "http://[::ffff:127.0.0.1]:8935" ];
  check (result string string) "spaces and a trailing slash are dropped"
    (Ok "https://masc.example.com") (text_of " https://masc.example.com/ ")

let test_a_keeper_name_is_taken_in_any_capitals () =
  check bool "a keeper's name" true (I.is_keeper_name ~keepers:[ "minsu" ] (name "minsu"));
  check bool "a keeper's name in other capitals" true
    (I.is_keeper_name ~keepers:[ "Minsu" ] (name "minsu"));
  check bool "another keeper's name" false (I.is_keeper_name ~keepers:[ "codex" ] (name "minsu"))

let () =
  run "play-invite"
    [ ( "invite"
      , [ test_case "names are lowercase letters and digits" `Quick test_name_grammar
        ; test_case "only an http(s) origin builds a link" `Quick test_only_an_http_origin_builds_a_link
        ; test_case "a keeper's name is taken in any capitals" `Quick
            test_a_keeper_name_is_taken_in_any_capitals
        ] )
    ]
