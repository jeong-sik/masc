let refused = "Webhook input must enter the authenticated host endpoint"

let host_keeps_it =
  "Authenticated input and delivery evidence are retained by the host; this worker has no ingress history"

let no_grant =
  "No host webhook connection grant: use a cable targeting this installation's bound send port"

(* The declaration binds no source, so the host sends none. Input that comes
   any other way did not pass the signed endpoint, and is refused. *)
let observe (context : Addon_worker.context) ~binding sources =
  match binding, sources with
  | [ "sources", `List [] ], [] ->
    Ok (`Assoc [
      "rows", `List [];
      "coverage", `List [ `Assoc [
        "source_id", `String "webhook/host"; "incarnation", `String context.incarnation;
        "cursor", `Null; "complete", `Bool false; "detail", `String host_keeps_it ] ] ])
  | _, _ -> Error refused

(* A cable makes the host deliver; a direct call has no grant. The answer
   names the request and the reason, never the action's contents. *)
let send _context ~request_id _action =
  Ok { Addon_worker.status = Lane_action_wire.Package_failed_before_effect;
       result = `Assoc [ "request_id", `String request_id; "reason", `String no_grant ];
       rows = []; coverage = [] }

let server () =
  Addon_worker.acting_server ~name:"masc-webhook" ~version:"0.2.0"
    ~description:"Report host-owned webhook observation coverage" observe
    { tool = "send"; description = "Host-bound webhook port; direct worker calls fail before effect";
      input_schema =
        `Assoc [ "type", `String "object"; "properties", `Assoc []; "additionalProperties", `Bool false ];
      act = send }
