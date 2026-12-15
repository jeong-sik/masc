module Gate = Llm_provider.Generation_dispatch
module Journal = Runtime_dispatch_journal
module Account = Llm_provider.Provider_config.Admission_account
let ( let* ) = Result.bind

type config = {
  origin : string; authority_id : string; token_file : string;
  state_dir : string; timeout_s : float
} [@@deriving show, eq]

let config ~origin ~authority_id ~token_file ~state_dir ~timeout_s =
  let uri = Uri.of_string origin in
  if Uri.scheme uri <> Some "https" || Option.fold ~none:true ~some:String.is_empty (Uri.host uri)
     || Uri.userinfo uri <> None || Uri.verbatim_query uri <> None || Uri.fragment uri <> None
     || not (List.mem (Uri.path uri) [""; "/"])
     || Option.fold ~none:false ~some:(fun port -> port <= 0 || port > 65535) (Uri.port uri)
  then Error "shared dispatch requires an HTTPS origin without credentials, path, query or fragment"
  else if Filename.is_relative token_file || Filename.is_relative state_dir then
    Error "shared dispatch requires absolute worker and service credential paths"
  else if not (Float.is_finite timeout_s) || timeout_s <= 0. then
    Error "shared dispatch requires a positive finite control timeout"
  else
    let* authority_id = Random_id.parse_uuid_v7 authority_id in
    Ok {origin=Uri.to_string (Uri.with_path uri "");authority_id;token_file;state_dir;timeout_s}
;;

type operation = Claim | Settle
type post = operation -> Yojson.Safe.t -> (int * Yojson.Safe.t, string) result
let digest s = Agent_core_sha256.(to_hex (digest_string s))
let fields pairs = `Assoc (List.map (fun (k,v) -> k,`String v) pairs)
let same a b = Yojson.Safe.equal (Yojson.Safe.sort a) (Yojson.Safe.sort b)
let proof (scope : Journal.scope) (call : Journal.call) =
  ["authority_id",scope.authority; "call_id",call.id; "account",scope.account; "request_sha256",call.request]
;;

let settle ~post ~dir scope (call : Journal.call) terminal =
  let* status, body = post Settle (fields [
    "authority_id",scope.Journal.authority; "call_id",call.id;
    "settlement_key",call.key; "terminal_sha256",terminal]) in
  let expected = fields (("state","confirmed") :: ("terminal_sha256",terminal) :: proof scope call) in
  if status = 200 && same body expected then Journal.forget ~dir call
  else Error "Dispatch authority did not confirm this terminal"
;;
let recover ~post ~dir scope =
  let* rows = Journal.pending ~dir scope in
  List.fold_left (fun result (call, terminal) ->
    let acknowledged = settle ~post ~dir scope call terminal in
    match result with Ok () -> acknowledged | Error _ -> result) (Ok ()) rows
;;

let bind_with ~post config ~account =
  let scope : Journal.scope = {
    origin=config.origin; authority=config.authority_id; account=Account.to_string account } in
  let dir = config.state_dir in
  let identity = digest (Yojson.Safe.to_string (`List (List.map (fun s -> `String s)
    [scope.origin;scope.authority;scope.account;dir;config.token_file;Float.to_string config.timeout_s]))) in
  let unavailable result = Result.map_error (fun detail -> Gate.Unavailable detail) result in
  Gate.authority ~identity ~claim:(fun ~request_sha256 ->
    (* A restart may only resend settlement for an observed terminal. Unknown
       outcomes stay occupied at the authority. Other calls can use spare slots. *)
    (match recover ~post ~dir scope with
     | Ok () -> ()
     | Error _ -> Log.Runtime.warn "Pending generation settlements could not all be confirmed");
    let* call = unavailable (Journal.prepare ~dir scope ~request:request_sha256) in
    let binding = proof scope call in
    let fresh = `Assoc ["disposition",`String "send_once";
                        "receipt",fields (("state","outstanding") :: binding)] in
    let decline reason =
      (* No generation can follow this return. An unacknowledged grant stays
         at the authority and has no local terminal to recover. *)
      (match Journal.forget ~dir call with
       | Ok () -> ()
       | Error _ -> Log.Runtime.warn "Could not remove an unused dispatch intent");
      Error reason
    in
    (* Recovery must settle past calls even when this request lost
       authority while waiting. No claim for this new intent has left. *)
    let* () =
      match Llm_provider.Http_client.check_post_guard () with
      | Ok () -> Ok ()
      | Error why -> Eio.Cancel.protect (fun () -> decline (Gate.Denied why))
      | exception exn ->
        let bt = Printexc.get_raw_backtrace () in
        Eio.Cancel.protect (fun () -> ignore (decline (Gate.Denied "admission interrupted")));
        Printexc.raise_with_backtrace exn bt in
    match post Claim (fields (("key_sha256",digest call.key) :: binding)) with
    | Ok (201, body) when same body fresh ->
      Ok (fun ~evidence ->
        let terminal = digest evidence in
        let* () = Journal.record_terminal ~dir call ~digest:terminal ~evidence in
        settle ~post ~dir scope call terminal)
    | Ok (429, body) when same body (fields ["error","at_capacity"]) -> decline Gate.At_capacity
    | Ok _ -> decline (Gate.Denied "Dispatch authority did not grant a fresh matching call")
    | Error reason -> decline (Gate.Unavailable reason))
;;

let service_token file =
  match Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ()) ~single_link:true
          ~ownership_root:(Filename.dirname file) file with
  | Ok (Some {content;snapshot}) when snapshot.permissions land 0o077 = 0 ->
    let token = String.trim content in
    (match Authz_credential_token.read token with
     | Service_credential_token _ -> Ok token
     | Pat_token _ | Player_credential_token _ | Pat_malformed | Service_credential_malformed
     | Player_credential_malformed | No_prefix -> Error "Dispatch credential must be a MASC service token")
  | Error _ | Ok _ -> Error "Owner-private dispatch credential unavailable"
;;

let post config operation body =
  match Eio_context.get_clock_opt () with
  | Some clock ->
    let* token = service_token config.token_file in
    let path = match operation with Claim -> "claims" | Settle -> "settlements" in
    let url = config.origin ^ "/api/v1/provider-dispatch/" ^ path in
    let headers = ["Authorization","Bearer " ^ token; "Content-Type","application/json"] in
    (* A control call belongs to the MASC HTTP client. An Agent Core request
       here would notify the surrounding generation's phase and wire observers. *)
    (match Masc_http_client.post_response_sync ~clock ~timeout_sec:config.timeout_s
             ~max_body_bytes:Llm_provider.Api_common.max_response_body
             ~url ~headers ~body:(Yojson.Safe.to_string body) () with
     | Ok response ->
       (match Llm_provider.Json_util.from_string_bounded response.body with
        | Ok json -> Ok (response.status, json)
        | Error _ -> Error "Malformed dispatch authority acknowledgement")
     | Error _ ->
       Error "Dispatch authority acknowledgement unavailable")
  | None -> Error "Dispatch authority requires a network and a clock"
;;
let bind config ~account = bind_with ~post:(post config) config ~account
module For_testing = struct let bind = bind_with end
