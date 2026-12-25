(** See the interface. *)

type decision =
  | Accept
  | Decline
  | Cancel

type owner =
  { workspace : string
  ; profile : string
  ; agent_name : string
  ; credential_fingerprint : Agent_core_sha256.t
  }

let owner ~workspace ~profile ~agent_name ~credential =
  { workspace
  ; profile
  ; agent_name
  ; credential_fingerprint = Agent_core_sha256.digest_string credential
  }
;;

let same_owner left right =
  String.equal left.workspace right.workspace
  && String.equal left.profile right.profile
  && String.equal left.agent_name right.agent_name
  && Agent_core_sha256.equal left.credential_fingerprint right.credential_fingerprint
;;

type pending = {
  id : string;
  request_id : string;
  tool_name : string;
  arguments : Yojson.Safe.t;
  created_iso : string;
  owner : owner;
}

type gate_outcome =
  | Proceed of bool
  | Ask of pending
  | Refuse of { message : string; decision : decision option }
  | Forbidden of Masc_domain.masc_error

let decision_to_string = function
  | Accept -> "accept"
  | Decline -> "decline"
  | Cancel -> "cancel"

let decision_of_string = function
  | "accept" -> Ok Accept
  | "decline" -> Ok Decline
  | "cancel" -> Ok Cancel
  | value -> Error ("unknown elicitation action: " ^ value)

(* Exactly the operations the owning name vocabularies mark
   [is_destructive] (board deletes and keeper clear are
   irreversible, and a landed delete cannot be undone by resuming). The
   name is decoded once into its closed vocabulary and the predicates are
   exhaustive matches, so a new operation is a compile error there until
   it is judged. A name in no vocabulary is not this gate's to ask about:
   dispatch refuses unknown tools itself. [masc_board_cleanup] is
   destructive only when it would actually delete (see [dry_cleanup] in
   [evaluate] below). *)
let needs_confirmation tool_name =
  match Tool_name.Board_name.of_string tool_name with
  | Some name -> Tool_name.Board_name.is_destructive name
  | None ->
      (match Keeper_tool_name.of_string tool_name with
       | Some name -> Keeper_tool_name.is_destructive name
       | None -> false)

(* [masc_board_cleanup] deletes in bulk unless it is a dry run, which is
   the default. Only an explicit false asks for confirmation. *)
let cleanup_is_dry arguments =
  match arguments with
  | `Assoc fields -> (
      match List.assoc_opt "dry_run" fields with
      | Some (`Bool true) | None -> true
      | Some (`Bool false) -> false
      | Some _ -> false)
  | _ -> false

let confirmation_message ~tool_name =
  Printf.sprintf "Confirm before running %s: this action cannot be undone \
                  without recovery. Accept only if you mean it."
    tool_name

let new_pending ~owner ~tool_name ~arguments =
  {
    id = Random_id.prefixed ~prefix:"elicit_" ~bytes:24;
    request_id = "confirm_" ^ Random_id.hex ~bytes:8;
    tool_name;
    arguments;
    created_iso = Masc_domain.now_iso ();
    owner;
  }

(* Single-use pending store. Module-level mutable state is deliberate: the
   stateless HTTP server has no session object to hang this on, and a
   restarted server correctly forgets every pending confirmation.
   Guarded with a thread mutex rather than an Eio mutex so verdicts
   evaluate from any context, including tests outside an Eio fiber. *)
let pending_lock = Stdlib.Mutex.create ()

let pending : (string, pending) Hashtbl.t = Hashtbl.create 16

let with_pending_lock f =
  Stdlib.Mutex.lock pending_lock;
  Fun.protect ~finally:(fun () -> Stdlib.Mutex.unlock pending_lock) f

let register_pending (p : pending) =
  with_pending_lock (fun () -> Hashtbl.replace pending p.id p)

let take_pending ~owner id =
  with_pending_lock (fun () ->
      match Hashtbl.find_opt pending id with
      | Some p when same_owner p.owner owner ->
        Hashtbl.remove pending id;
        Some p
      | Some _ | None -> None)

let pending_for_test id =
  with_pending_lock (fun () -> Hashtbl.find_opt pending id)

let reset_store_for_test () = with_pending_lock (fun () -> Hashtbl.clear pending)

let input_requests_json (p : pending) =
  `Assoc
    [ p.request_id,
      `Assoc
        [ "method", `String "elicitation/create"
        ; ( "params"
          , `Assoc
              [ "message", `String (confirmation_message ~tool_name:p.tool_name)
              ; ( "requestedSchema"
                , `Assoc
                    [ "type", `String "object"; "properties", `Assoc [] ] )
              ] )
        ] ]

let decode_responses ~request_id responses =
  match responses with
  | None ->
      Error "no inputResponses supplied; confirmation was not given"
  | Some (`Assoc entries) -> (
      match entries with
      | [ (key, (`Assoc fields)) ] when String.equal key request_id -> (
          match List.assoc_opt "action" fields with
          | None -> Error "elicitation answer has no action"
          | Some (`String action) -> decision_of_string action
          | Some _ -> Error "elicitation action must be a string")
      | _ -> Error "inputResponses must carry exactly the pending request")
  | Some _ -> Error "inputResponses must be an object"

let evaluate ~stateless ~supports_form_elicitation ~authorization ~owner ~tool_name
    ~arguments ~request_state ~input_responses =
  let dry_cleanup =
    (match Tool_name.Board_name.of_string tool_name with
     | Some name ->
         Tool_name.Board_name.is_destructive name
         && name = Tool_name.Board_name.Board_cleanup
     | None -> false)
    && cleanup_is_dry arguments
  in
  if not stateless
  then Proceed false
  else if dry_cleanup || not (needs_confirmation tool_name)
  then (
    (* A continuation is only valid for a pending this server minted, which
       only exists for a destructive tool. A state or answer on any other
       stateless call was never issued. *)
    if Option.is_some request_state || Option.is_some input_responses
    then
      Refuse
        {
          message = "continuation without an issued request; the call was not executed";
          decision = None;
        }
    else Proceed false)
  else
    match authorization, owner, request_state, input_responses with
    (* First, so nobody is asked to confirm a call that cannot run. *)
    | Error err, _, _, _ -> Forbidden err
    | Ok (), _, _, _ when not supports_form_elicitation ->
      Refuse
        {
          message =
            "destructive tool requires user confirmation, and this client's \
             capabilities do not declare form elicitation; the call was not executed";
          decision = None;
        }
    | Ok (), None, _, _ ->
      Refuse
        { message = "destructive tool confirmation requires an authenticated client"
        ; decision = None
        }
    | Ok (), Some _, None, Some _ ->
        Refuse
          {
            message = "elicitation answer requires an issued request state";
            decision = None;
          }
    | Ok (), Some owner, None, None ->
        let pending = new_pending ~owner ~tool_name ~arguments in
        register_pending pending;
        Ask pending
    | Ok (), Some owner, Some state_id, _ -> (
        match take_pending ~owner state_id with
        | None ->
            Refuse
              {
                (* The answer may be a repeat of one that ran the call. *)
                message =
                  "no question is waiting for this answer, so this request ran nothing. \
                   If you accepted it before, the call may already have run: check its result \
                   before calling again. Otherwise the question was closed by an earlier answer, \
                   a server restart or a change of credential. To be asked again, call the tool \
                   without requestState and inputResponses.";
                decision = None;
              }
        | Some pending ->
            if not (String.equal pending.tool_name tool_name)
               || not (Yojson.Safe.equal pending.arguments arguments)
            then
              Refuse
                {
                  message = "elicitation resume names a different call";
                  decision = None;
                }
            else
              match decode_responses ~request_id:pending.request_id input_responses with
              | Ok Accept -> Proceed true
              | Ok (Decline as decision) ->
                  Refuse
                    {
                      message = "declined by user; the call was not executed";
                      decision = Some decision;
                    }
              | Ok (Cancel as decision) ->
                  Refuse
                    {
                      message = "cancelled by user; the call was not executed";
                      decision = Some decision;
                    }
              | Error message -> Refuse { message; decision = None })
