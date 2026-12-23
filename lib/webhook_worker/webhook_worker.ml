let server () =
  Addon_worker.host_port_server ~name:"masc-webhook" ~version:"0.2.0"
    ~description:"Report host-owned webhook observation coverage"
    ~port:"Host-bound webhook port; direct worker calls fail before effect"
    { source_id = "webhook/host";
      observed_by_host =
        "Authenticated input and delivery evidence are retained by the host; this worker has no ingress history";
      no_binding = "Webhook input must enter the authenticated host endpoint";
      no_grant =
        "No host webhook connection grant: use a cable targeting this installation's bound send port" }
