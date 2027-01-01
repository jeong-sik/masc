(* The station submits one reservation on a private pipe, then closes it.
   It owns the outbox even if the command ends without an answer. *)
let main = function
  | _ :: _ -> 2
  | [] ->
    let input = In_channel.input_all stdin in
    let result =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
            Radio_calls.Reserved.answer (Eio.Stdenv.clock env) input))) in
    print_endline result;
    0
