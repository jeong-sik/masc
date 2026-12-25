let server () =
  Addon_worker.host_port_server ~name:"masc-signal-triggers" ~version:"0.2.0"
    ~description:"Report host-owned signal-trigger coverage"
    ~port:"Host-bound outbound signal port; direct calls fail before effect"
    { source_id = "signal-triggers/host";
      observed_by_host =
        "UDP/OSC/TCP/Unix/Audio/Bluetooth/Thunderbolt/FS/Call signals are admitted by the authenticated MASC host ingress";
      no_binding = "Signal trigger events must enter through authenticated host ingress";
      no_grant = "No host outbound grant: wire a Patchbay cable to a declared outbound port" }
