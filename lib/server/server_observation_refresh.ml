let is_current state (scope : Mcp_server.workspace_scope) =
  Mcp_server.Workspace_scope_epoch.equal scope.epoch
    (Mcp_server.workspace_scope state).epoch
;;

let install_scoped ~state ~sw ~install =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec follow_scope () =
      let scope = Mcp_server.workspace_scope state in
      Eio.Fiber.first
        (fun () ->
          Eio.Switch.run (fun generation_sw ->
            install ~scope ~sw:generation_sw
              ~is_current:(fun () -> is_current state scope);
            Eio.Fiber.await_cancel ()))
        (fun () -> Eio.Promise.await (Mcp_server.workspace_scope_replaced scope));
      follow_scope ()
    in
    follow_scope ())
;;
