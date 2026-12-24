(** The cipher order costs a peer nothing: every suite the library offers by
    default is still offered. *)

let suite = Alcotest.testable Tls.Ciphersuite.pp_ciphersuite ( = )

let test_chacha20_first () =
  Alcotest.(check (list suite))
    "the suites a peer that follows our order picks from first"
    [ `CHACHA20_POLY1305_SHA256
    ; `DHE_RSA_WITH_CHACHA20_POLY1305_SHA256
    ; `ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256
    ; `ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256
    ]
    (List.take 4 Tls_ciphers.preferred)
;;

let test_no_suite_lost () =
  Alcotest.(check (list suite))
    "the same suites as the library's default"
    (List.sort compare Tls.Config.Ciphers.default)
    (List.sort compare Tls_ciphers.preferred)
;;

let () =
  Alcotest.run
    "tls_ciphers"
    [ ( "order"
      , [ Alcotest.test_case "ChaCha20 first" `Quick test_chacha20_first
        ; Alcotest.test_case "no suite lost" `Quick test_no_suite_lost
        ] )
    ]
;;
