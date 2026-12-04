(* See the interface. *)

type admission = { request : Auth_gate.request }

let admission request = { request }

let authenticated_on ~trusted ~now_ms route_access request =
  match Auth_gate.decide trusted ~now_ms route_access request with
  | Ok (Auth_gate.Authenticated caller) -> Some caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) -> None
  | Error (_ : Auth_gate.reason) -> None
;;

(* The zone as it is now, read from its atomic publication; a server that has
   not published one admits no reader. *)
let judged_now judge =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> false
  | Some (zone, now_ms) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> false
     | Ok trusted -> judge trusted (now_ms ()))
;;

let may_read { request } = function
  | Sse.About.Workspace -> true
  | Sse.About.Keeper engine_name ->
    (* A REST private read passes [Read_auth] before the Keeper rule; a stream
       admitted under [CanPlayMachine] must not skip that step. *)
    judged_now (fun trusted now_ms ->
      match authenticated_on ~trusted ~now_ms Route_access.Read_auth request with
      | None -> false
      | Some caller ->
        Server_auth_context.can_read_keeper_private
          ~state:(trusted :> Authz_zone.snapshot).Authz_zone.state
          caller
          ~keeper:(Authz_types.Engine_name.to_string engine_name))
  | Sse.About.Operators ->
    judged_now (fun trusted now_ms ->
      Option.is_some
        (authenticated_on
           ~trusted
           ~now_ms
           (Route_access.Permission Masc_domain.CanAdmin)
           request))
;;

let admission_key : admission Eio.Fiber.key = Eio.Fiber.create_key ()
let with_admission admission f =
  let bind inner = Eio.Fiber.with_binding admission_key admission inner in
  bind (fun () -> Http_reqd.with_callback_context bind f)
;;
let current () = Eio.Fiber.get admission_key
