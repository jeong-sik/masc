type refusal = At_capacity | Denied of string | Unavailable of string
type settlement = evidence:string -> (unit, string) result
type authority = { identity : string; claim : request_sha256:string -> (settlement, refusal) result }
let authority ~identity ~claim = { identity; claim }
let identity a = a.identity

type state = Prepared | Claiming | Granted of settlement | Finished
type attempt = { authority : authority; request_sha256 : string; state : state Atomic.t }

let prepare authority ~url ~headers ~body_sha256 =
  Option.map (fun authority ->
    let digest = Agent_core_sha256.digesti_string (fun feed ->
      let part s = feed (string_of_int (String.length s)); feed ":"; feed s in
      part "masc-generation-post-v1"; part url;
      part (Agent_core_sha256.to_hex body_sha256);
      List.iter (fun (name, value) -> part (String.lowercase_ascii name); part value) headers) in
    { authority; request_sha256 = Agent_core_sha256.to_hex digest; state = Atomic.make Prepared })
    authority
;;

let claim t =
  if not (Atomic.compare_and_set t.state Prepared Claiming) then
    Error (Denied "This physical request has already attempted admission")
  else match t.authority.claim ~request_sha256:t.request_sha256 with
    | Error _ as refusal -> refusal
    | Ok settle -> Atomic.set t.state (Granted settle); Ok ()
;;

let terminal attempt ~evidence =
  Option.iter (fun t ->
    match Atomic.exchange t.state Finished with
    | Granted settle ->
      (match settle ~evidence with
       | Ok () -> ()
       | Error _ -> Diag.warn "provider_dispatch" "Terminal settlement remains outstanding"
       | exception exn ->
         Reserved_exn.reraise_if_reserved exn;
         Diag.warn "provider_dispatch" "Terminal settlement failed after provider completion")
    | Prepared | Claiming | Finished -> ()) attempt
;;
