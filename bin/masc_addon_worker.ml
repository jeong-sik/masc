(* One executable for the add-on workers this server carries; the first
   argument picks the add-on (add-on OCaml RFC #60623 §3). A release installs
   it beside masc, where a carried host package's command is looked up. *)

let usage = "usage: masc-addon-worker webhook"

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "webhook" ] ->
    Eio_main.run (fun env ->
      Addon_worker.run (Webhook_worker.server ())
        ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env))
  | _ -> prerr_endline usage; exit 2
