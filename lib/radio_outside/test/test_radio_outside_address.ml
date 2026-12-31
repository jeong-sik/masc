(* Where an address that somebody else gave may lead. *)

module Address = Radio_outside.Address

let reply ?(headers = []) ?(body = "") status = Ok { Masc_http_client.status; headers; body }
let leads_to address = reply 302 ~headers:[ "Location", address ]

(* The hosts that were asked, in order. A host inside is not admitted. *)
let fetch answers address =
  let asked = ref [] in
  let admit uri = match Uri.host uri with
    | Some "inside.example.org" -> Error "a private address"
    | Some host -> Ok host
    | None -> Error "no host" in
  let send host url =
    asked := host :: !asked;
    answers url in
  let result = Address.follow ~admit ~send address in
  result, List.rev !asked

let hosts = Alcotest.(list string)

let test_every_address_is_admitted () =
  let answers = function
    | "https://count.example.org/a.mp3" -> leads_to "https://cdn.example.org/b%2B1.mp3?sig=a%2Fb+c%3D"
    | "https://cdn.example.org/b%2B1.mp3?sig=a%2Fb+c%3D" -> leads_to "/c.mp3"
    | "https://cdn.example.org/c.mp3" -> reply 206 ~body:"sound"
    | _ -> reply 404 in
  let result, asked = fetch answers "https://count.example.org/a.mp3" in
  let arrived = Result.map (fun (at : Address.arrived) -> at.address, at.reply.body) result in
  Alcotest.(check (result (pair string string) reject)) "the sound, and where it was"
    (Ok ("https://cdn.example.org/c.mp3", "sound")) arrived;
  Alcotest.check hosts "each on its own" [ "count.example.org"; "cdn.example.org"; "cdn.example.org" ] asked

let stops_after_the_first address =
  let result, asked = fetch (fun _ -> leads_to address) "https://count.example.org/a.mp3" in
  Alcotest.(check bool) address true (Result.is_error result);
  Alcotest.check hosts address [ "count.example.org" ] asked

let test_it_does_not_lead_inside () =
  stops_after_the_first "https://inside.example.org/a.mp3";
  stops_after_the_first "http://cdn.example.org/a.mp3";
  stops_after_the_first "file:///etc/hosts";
  stops_after_the_first "https://name:word@cdn.example.org/a.mp3"

(* The uri library ends the first host after its fourth number, and raises on
   the others. *)
let test_a_server_is_read_as_it_is_written () =
  stops_after_the_first "https://192.0.2.7.sslip.example/a.mp3";
  stops_after_the_first "https://99999999999999999999/a.mp3";
  stops_after_the_first "//99999999999999999999/a.mp3"

let test_a_circle_ends () =
  let result, asked = fetch leads_to "https://count.example.org/a.mp3" in
  Alcotest.(check bool) "refused" true (Result.is_error result);
  Alcotest.(check bool) "after a while" true (List.length asked < 50)

let () =
  let case name act = Alcotest.test_case name `Quick act in
  Alcotest.run "radio outside address"
    [ ( "an address from outside",
        [ case "every address is admitted" test_every_address_is_admitted;
          case "it does not lead inside" test_it_does_not_lead_inside;
          case "a server is read as it is written" test_a_server_is_read_as_it_is_written;
          case "a circle ends" test_a_circle_ends ] ) ]
