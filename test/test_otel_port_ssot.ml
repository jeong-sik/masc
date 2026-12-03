(* The collector probe and the exporter dial the same port. The exporter's
   HTTP client, cohttp-eio, connects to the port an address names, and
   otherwise to the service its scheme names, which getaddrinfo maps to 80 or
   443. [Otel_spans.service_of_uri] asks for the same service. The probe used
   to take 4318 for an address without a port, while the exporter sent to
   80. *)

open Alcotest

let service url = Otel_spans.service_of_uri (Uri.of_string url)

let test_the_named_port_is_probed () =
  check string "an address that names its port" "9999" (service "http://collector:9999")
;;

let test_an_address_without_a_port_is_probed_at_its_schemes_port () =
  check string "http" "http" (service "http://collector");
  check string "https, below a path" "https" (service "https://collector/otlp")
;;

let () =
  run
    "otel_port_ssot"
    [ ( "probe"
      , [ test_case "the named port is probed" `Quick test_the_named_port_is_probed
        ; test_case
            "an address without a port is probed at its scheme's port"
            `Quick
            test_an_address_without_a_port_is_probed_at_its_schemes_port
        ] )
    ]
;;
