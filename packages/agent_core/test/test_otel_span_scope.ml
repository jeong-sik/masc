open Agent_core_test_deps
open Agent_core__.Otel_span_scope

exception Body_failed

let refused sample =
  match id_of_sample ~kind:"trace" sample with
  | exception Entropy_unavailable _ -> true
  | _ -> false
;;

let rules =
  [ holds "a failed sample and an all-zero one are no identifier" (fun () ->
      refused (Error "source unavailable")
      && refused (Ok (String.make 32 '0'))
      && String.equal (id_of_sample ~kind:"trace" (Ok "0a")) "0a")
  ; holds "without an identifier the body still runs, outside any span" (fun () ->
      let lost = ref None in
      let answer =
        run
          ~start_span:(fun () -> raise (Entropy_unavailable "no entropy"))
          ~end_span:(fun (_ : unit) ~ok:_ -> failwith "no span was started")
          ~on_entropy_unavailable:(fun detail -> lost := Some detail)
          (fun () -> 42)
      in
      answer = 42 && !lost = Some "no entropy")
  ; holds "a body that raises ends its span as failed and keeps its exception" (fun () ->
      let ended = ref [] in
      match
        run
          ~start_span:ignore
          ~end_span:(fun () ~ok -> ended := ok :: !ended)
          ~on_entropy_unavailable:ignore
          (fun () -> raise Body_failed)
      with
      | exception Body_failed -> !ended = [ false ]
      | () -> false)
  ]
;;

let suites = [ "otel span scope", rules ]
