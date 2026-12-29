(* See the interface. *)

type admission =
  { request : Auth_gate.request
  ; route_access : Route_access.t
  ; keepers : (Server_auth_context.keeper_access_scope * string) list
  }

let admission route_access request = { request; route_access; keepers = [] }

let on_keeper admission ~scope ~keeper =
  { admission with keepers = (scope, keeper) :: admission.keepers }
;;

let authenticated_on ~trusted ~now_ms route_access request =
  match Auth_gate.decide trusted ~now_ms route_access request with
  | Ok (Auth_gate.Authenticated caller) -> Some caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) -> None
  | Error (_ : Auth_gate.reason) -> None
;;

(* The zone as it is now, read from its atomic publication; a server that has
   not published one admits no reader. *)
let judged_now ~missing judge =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> missing
  | Some (zone, now_ms) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> missing
     | Ok trusted -> judge trusted (now_ms ()))
;;

let reads ~state caller = function
  | Sse.About.Workspace -> true
  | Sse.About.State_readers -> Result.is_ok (Auth_gate.holds caller Masc_domain.CanReadState)
  | Sse.About.Keeper engine_name ->
    Server_auth_context.can_read_keeper_private
      ~state
      caller
      ~keeper:(Authz_types.Engine_name.to_string engine_name)
  (* [CanAdmin] is held by an Admin session alone: no PAT holds it. *)
  | Sse.About.Operators -> Server_auth_context.is_admin_session caller
;;

let still_admitted { request; route_access; keepers } =
  judged_now ~missing:false (fun trusted now_ms ->
    match Auth_gate.decide trusted ~now_ms route_access request with
    | Error (_ : Auth_gate.reason) -> false
    (* A Keeper is judged for a caller, so without one only a request that was
       judged on no Keeper stays. *)
    | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) -> List.is_empty keepers
    | Ok (Auth_gate.Authenticated caller) ->
      let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
      List.for_all
        (fun (scope, keeper) ->
           Result.is_ok
             (Keeper_access.judge ~state ~caller:(Keeper_access.Caller caller) ~scope ~keeper))
        keepers)
;;

let may_read { request; _ } = function
  | Sse.About.Workspace -> true
  | (Sse.About.State_readers | Sse.About.Keeper _ | Sse.About.Operators) as about ->
    (* A REST private read passes [Read_auth] before the Keeper rule; a stream
       admitted under [CanPlayMachine] must not skip that step. *)
    judged_now ~missing:false (fun trusted now_ms ->
      match authenticated_on ~trusted ~now_ms Route_access.Read_auth request with
      | None -> false
      | Some caller ->
        reads ~state:(trusted :> Authz_zone.snapshot).Authz_zone.state caller about)
;;

let private_mutation_subject { request; _ } ~keeper =
  judged_now ~missing:None (fun trusted now_ms ->
    match authenticated_on ~trusted ~now_ms Route_access.Read_auth request with
    | None -> None
    | Some caller ->
      let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
      match caller.Auth_gate.binding with
      | Session _ when Auth_gate.is_human_member caller
                    && Server_auth_context.check_keeper_access ~state ~caller ~scope:Private_mutate ~keeper ->
        Keeper_connection_subject.subject_in ~state keeper
      | Session _ | Pat _ | Service_credential _ | Player_credential _ -> None)
;;

let gate_reviewer via admission =
  Keeper_approval_reviewer.from_session via (fun () ->
    Option.bind admission (fun { request; _ } ->
      judged_now ~missing:None (fun trusted now_ms ->
        let access =
          match via with
          | Dashboard_gate -> Route_access.Token_permission Masc_domain.CanAdmin
          | Keeper_review -> Route_access.Read_auth
        in
        Option.map
          (fun caller -> (trusted :> Authz_zone.snapshot).Authz_zone.state, caller)
          (authenticated_on ~trusted ~now_ms access request))))
;;

let manages_operator { request; _ } ~keeper =
  judged_now ~missing:false (fun trusted now_ms ->
    let access = Route_access.Private_token_permission Masc_domain.CanAdmin in
    match authenticated_on ~trusted ~now_ms access request with
    | None -> false
    | Some caller ->
      Server_auth_context.check_keeper_access
        ~state:(trusted :> Authz_zone.snapshot).Authz_zone.state ~caller
        ~scope:Server_auth_context.Operator_admin ~keeper)
;;

let admission_key : admission Eio.Fiber.key = Eio.Fiber.create_key ()
let with_admission admission f =
  let bind inner = Eio.Fiber.with_binding admission_key admission inner in
  bind (fun () -> Http_reqd.with_callback_context bind f)
;;
let current () = Eio.Fiber.get admission_key
