(* The operator of a server whose authorization log stopped is told, once, while
   every request is refused. The accounts are those of the shared fixture, on
   real files in a temporary directory. No desktop notice is posted. *)

module Rbac = Masc_test_rbac_fixture

let sign_in (t : Rbac.t) =
  Authz_browser_session.issue
    t.zone
    ~user_id:t.worker_user_id
    ~draw:t.login_routes.Login_routes.draw
    ~replaces:None
;;

let trusted (t : Rbac.t) = Result.is_ok (Authz_zone.read t.zone)

(* Another process writes to the log, so the end of the file is not where the
   server left it. *)
let write_from_outside (t : Rbac.t) =
  Out_channel.with_open_gen
    [ Open_append; Open_wronly ]
    0o600
    t.log_path
    (fun channel -> Out_channel.output_string channel "{}\n")
;;

(* How often the operator was told, from here on. *)
let installed ~sw (t : Rbac.t) =
  let told = ref 0 in
  Server_accounts_stopped.install
    ~sw
    ~zone:t.zone
    ~tell_operator:(fun (_ : Authz_zone.uncertain) -> incr told);
  told
;;

let the_operator_is_told_once () =
  Rbac.with_fixture_eio ~now_ms:(fun () -> Rbac.default_now_ms) (fun t ->
    Eio.Switch.run (fun sw ->
      let told = installed ~sw t in
      let after_a_sign_in label expected =
        let signed_in = Result.is_ok (sign_in t) in
        (* The operator is told from another fiber. *)
        Eio.Fiber.yield ();
        Alcotest.(check (pair bool int)) label expected (signed_in, !told)
      in
      after_a_sign_in "a sign-in that is recorded" (true, 0);
      write_from_outside t;
      after_a_sign_in "the first one that is not" (false, 1);
      Alcotest.(check bool) "nobody is let in" false (trusted t);
      after_a_sign_in "the next one" (false, 1)))
;;

(* The server signs people in while the rest of it is still starting. *)
let a_stop_during_the_start_is_told () =
  Rbac.with_fixture_eio ~now_ms:(fun () -> Rbac.default_now_ms) (fun t ->
    write_from_outside t;
    Alcotest.(check bool) "the sign-in is not recorded" true (Result.is_error (sign_in t));
    Eio.Switch.run (fun sw ->
      let told = installed ~sw t in
      Eio.Fiber.yield ();
      Alcotest.(check int) "told" 1 !told))
;;

let () =
  Alcotest.run
    "accounts_stopped"
    [ ( "operator"
      , [ Alcotest.test_case "is told once" `Quick the_operator_is_told_once
        ; Alcotest.test_case "is told of a stop during the start" `Quick a_stop_during_the_start_is_told
        ] )
    ]
;;
