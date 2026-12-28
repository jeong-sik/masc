let reap ~base_path =
  Sse.cleanup_stale ();
  let expired = Sse.cleanup_expired_events () in
  if expired > 0 then Log.Server.routine "Evicted %d expired SSE buffer events" expired;
  let sse_guards = Server_mcp_transport_http_conn.reap_stale_guards () in
  let http_guards = Server_mcp_transport_http.reap_stale_guards () in
  let sessions =
    Server_mcp_transport_http_session.reap_stale_sessions
      ~base_path
      ~is_active_session:(fun session ->
        Server_mcp_transport_http_conn.is_active_sse_session session
        || Server_mcp_transport_http.is_active_sse_session session)
  in
  if sse_guards + http_guards + sessions > 0
  then
    Log.Server.info
      "reaped %d SSE guards + %d HTTP guards + %d stale sessions"
      sse_guards
      http_guards
      sessions;
  let subscribers = Sse.reap_dead_external_subscribers () in
  if subscribers > 0
  then Log.Server.info "reaped %d dead external subscribers" subscribers
;;
