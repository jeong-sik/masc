exception Entropy_unavailable of string

let id_of_sample ~kind = function
  | Error detail -> raise (Entropy_unavailable (kind ^ " ID: " ^ detail))
  | Ok value when String.for_all (Char.equal '0') value ->
    (* W3C trace-context forbids the all-zero trace-id and parent-id values.
       Retrying here would turn a broken entropy source into an unbounded
       observability loop, so reject the invalid sample explicitly. *)
    raise (Entropy_unavailable (kind ^ " ID: entropy source yielded all-zero"))
  | Ok value -> value
;;

let id ~kind ~bytes = Llm_provider.Random_id.hex ~bytes |> id_of_sample ~kind
let trace_id () = id ~kind:"trace" ~bytes:16
let span_id () = id ~kind:"span" ~bytes:8

let run ~start_span ~end_span ~on_entropy_unavailable f =
  match start_span () with
  | span ->
    (match f () with
     | result ->
       end_span span ~ok:true;
       result
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       end_span span ~ok:false;
       Printexc.raise_with_backtrace exn backtrace)
  | exception Entropy_unavailable detail ->
    on_entropy_unavailable detail;
    f ()
;;
