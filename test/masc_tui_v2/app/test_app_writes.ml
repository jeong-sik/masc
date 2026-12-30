open Masc_tui_app
open Masc_tui_core
open Masc_tui_net
open Masc_tui_store

(* Exercise the real POST, its decoder and the ordered update. The fixture
   replies locally and never contacts a Keeper. *)
let with_writes ?(status = 200) run =
  let responses = ref (`Null : Yojson.Safe.t) in
  let posts = ref [] in
  let exchange ~meth ~path ~request_body =
    posts := (meth, path, Yojson.Safe.from_string request_body) :: !posts;
    Some (status, !responses)
  in
  Test_app_fixture.with_loopback_exchange ~exchange @@ fun clock bus exec ->
  let rec receive () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; receive ()
    | [ Ui_bus.Stream_event (Msg.Http_reply { reply; _ } as message) ] -> reply, message
    | _ -> Alcotest.fail "expected one write reply on the ordered stream"
  in
  let post (m : Model.t) req body =
    responses := body;
    posts := [];
    Cmd_executor.execute exec (Cmd.Http_post { epoch = m.epoch; req });
    let reply, message = Eio.Time.with_timeout_exn clock 5. receive in
    Alcotest.(check bool) "only the submitted write" true
      (match !posts with
       | [ "POST", path, sent ] ->
           String.equal path (Cmd.post_request_path req) && Yojson.Safe.equal sent (Cmd.post_request_body req)
       | _ -> false);
    let after, cmds = Update.step ~now:Clock.Mono.zero m message in
    reply, after, cmds
  in
  run post
