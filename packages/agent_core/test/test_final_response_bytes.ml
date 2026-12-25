open Agent_core_test_deps
open Llm_provider

(* Everything passed up when the connection delivers [arrivals] one read at a
   time and then ends. *)
let passed_up_from arrivals =
  let arrivals = ref arrivals in
  let read buffer =
    match !arrivals with
    | [] -> raise End_of_file
    | arrival :: rest ->
      arrivals := rest;
      Cstruct.blit_from_string arrival 0 buffer 0 (String.length arrival);
      String.length arrival
  in
  let final_response = Final_response_bytes.create read in
  let passed_up = Buffer.create 0 in
  let buffer = Cstruct.create 4096 in
  let rec drain () =
    let count = Final_response_bytes.single_read final_response buffer in
    Buffer.add_string passed_up (Cstruct.to_string ~len:count buffer);
    drain ()
  in
  try drain () with
  | End_of_file -> Buffer.contents passed_up
;;

let rules =
  [ holds "interim heads are dropped wherever the connection splits its bytes" (fun () ->
      let final = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok" in
      let interim =
        "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 103 Early Hints\r\nLink: </a>\r\n\r\n"
      in
      let wire = interim ^ final in
      let split_at position =
        [ String.sub wire 0 position
        ; String.sub wire position (String.length wire - position)
        ]
      in
      List.for_all
        (fun position -> String.equal (passed_up_from (split_at position)) final)
        (List.init (String.length wire - 1) (fun index -> index + 1))
      && String.equal (passed_up_from [ interim; final ]) final
      && String.equal (passed_up_from [ wire ]) final)
  ; holds "a response that is not interim is passed up as it arrived" (fun () ->
      let unchanged wire = String.equal (passed_up_from [ wire ]) wire in
      unchanged "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n\r\n"
      && unchanged "HTTP/1.1 200 OK\r\n\r\nHTTP/1.1 103 Early Hints\r\n\r\n"
      && unchanged "HTTP/1.1 200 OK\r\nContent-Le"
      && unchanged "not http"
      && String.equal (passed_up_from [ "HTTP/1.1 103 Early Hints\r\nLink: <" ]) ""
      && String.equal (passed_up_from []) "")
  ]
;;

let suites = [ "final response bytes", rules ]
