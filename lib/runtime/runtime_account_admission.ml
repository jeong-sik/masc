open Runtime_schema

type fault = Runtime_account_fault.t

(* The registry of the jobs reads the address of a runtime it can bind and of no
   other, so an account that could do no job is not at fault for its address. *)
let fault_of (runtime : Runtime_instance.t) : fault option =
  match Runtime_instance.unread runtime, runtime.execution with
  | Some unread, _ -> Some (Unread unread)
  | None, Runtime_execution.Agent_core sealed ->
    (match Runtime_step_fitness.answer_form_unknown runtime with
     | Some (_ : Runtime_config_error.unfit) -> None
     | None ->
       Agent_core.Exact_output.binding_address_error
         (Runtime_account_access.api_declaration sealed)
       |> Option.map (fun error : fault -> Address error))
  | None, (Claude_code _ | Codex_app_server _ | Acp _) -> None
;;

let same_account (left : provider) (right : provider) = String.equal left.id right.id

let faults runtimes =
  List.fold_left
    (fun found (runtime : Runtime_instance.t) ->
       if List.exists (fun (known, (_ : fault)) -> same_account known runtime.provider) found
       then found
       else (
         match fault_of runtime with
         | None -> found
         | Some fault -> (runtime.provider, fault) :: found))
    []
    runtimes
  |> List.rev
;;

(* Whether the words the fault comes from are the same in both. *)
let written_alike (fault : fault) (before : provider) (after : provider) =
  match fault with
  | Unread (Key_file _) -> Option.equal equal_credential before.credentials after.credentials
  | Unread (Home_config _) -> Option.equal String.equal before.account_home after.account_home
  | Address _ ->
    equal_transport before.transport after.transport
    && Option.equal String.equal before.request_path after.request_path
    && equal_api_format before.api_format after.api_format
    && Option.equal equal_provider_wire_kind before.wire_kind after.wire_kind
    && Option.equal String.equal before.catalog_provider after.catalog_provider
;;

let added ~on_disk faults =
  List.filter
    (fun (provider, fault) ->
       match List.find_opt (same_account provider) on_disk with
       | Some before -> not (written_alike fault before provider)
       | None -> true)
    faults
;;
