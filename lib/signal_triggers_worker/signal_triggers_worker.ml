let refused = "Signal trigger events must enter through authenticated host ingress"

let host_admits_them =
  "UDP/OSC/TCP/Unix/Audio/Bluetooth/Thunderbolt/FS/Call signals are admitted by the authenticated MASC host ingress"

let no_grant = "No host outbound grant: wire a Patchbay cable to a declared outbound port"

(* The declaration binds no source, so the host sends none. A signal that
   comes any other way did not pass the signed ingress, and is refused. *)
let observe (context : Addon_worker.context) ~binding sources =
  match binding, sources with
  | [ "sources", `List [] ], [] ->
    Ok (`Assoc [
      "rows", `List [];
      "coverage", `List [ `Assoc [
        "source_id", `String "signal-triggers/host"; "incarnation", `String context.incarnation;
        "cursor", `Null; "complete", `Bool false; "detail", `String host_admits_them ] ] ])
  | _, _ -> Error refused

(* A cable makes the host deliver; a direct call has no grant. The answer
   names the request and the reason, never the action's contents. *)
let send _context ~request_id _action =
  Ok { Addon_worker.status = Lane_action_wire.Package_failed_before_effect;
       result = `Assoc [ "request_id", `String request_id; "reason", `String no_grant ];
       rows = []; coverage = [] }

let server () =
  Addon_worker.acting_server ~name:"masc-signal-triggers" ~version:"0.2.0"
    ~description:"Report host-owned signal-trigger coverage" observe
    { tool = "send"; description = "Host-bound outbound signal port; direct calls fail before effect";
      input_schema =
        `Assoc [ "type", `String "object"; "properties", `Assoc []; "additionalProperties", `Bool false ];
      act = send }
