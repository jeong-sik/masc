(* See the interface. *)

let tell_operator uncertain =
  Log.Server.error
    "the accounts of this workspace stopped, and the server refuses everyone until it is started again: %s"
    (Authz_zone.uncertain_detail uncertain);
  Notify.notify_operator
    ~group:"masc-accounts-stopped"
    ~screen:Dashboard_link.Account
    ~subtitle:"The accounts stopped"
    ~message:
      "MASC cannot trust its authorization records any more and refuses everyone. Restart the \
       server. If it does not start, masc auth status says what to do."
    ~sound:true
;;

let install ~sw ~zone ~tell_operator =
  let stopped, stop = Eio.Promise.create () in
  let note uncertain =
    let (_ : bool) = Eio.Promise.try_resolve stop uncertain in
    ()
  in
  let unsubscribe =
    Authz_zone.subscribe (function
      | Authz_zone.Stopped uncertain -> note uncertain
      | Authz_zone.Recorded (_ : Authz_record.Kind.t) | Authz_zone.Held -> ())
  in
  Eio.Switch.on_release sw unsubscribe;
  (* The zone is read once the subscription stands, so a stop that nobody heard
     is seen here. *)
  Result.iter_error note (Authz_zone.read zone);
  Eio.Fiber.fork_daemon ~sw (fun () ->
    (match tell_operator (Eio.Promise.await stopped) with
     | () -> ()
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
       Log.Server.warn
         "the operator was not told that the accounts stopped: %s"
         (Printexc.to_string exn));
    `Stop_daemon)
;;
