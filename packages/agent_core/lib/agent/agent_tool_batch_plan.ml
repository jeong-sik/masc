(** Translate producer contracts at the edge. The extracted planner owns
    admission, dependency edges, wave sizes and execution partitions. *)

let is_terminal ~completion call =
  match completion call with
  | Tool_contract.Continue_after_success -> false
  | Tool_contract.Terminal_after_success _ -> true
;;

let admit ~completion scheduled =
  Tool_batch_laws.terminal_admission (is_terminal ~completion) scheduled
;;

let readmit ~begun ~started ~completion ~refuse scheduled =
  Tool_batch_laws.Recovery.readmit
    begun
    started
    (is_terminal ~completion)
    refuse
    scheduled
;;

let prepare f = function
  | Tool_batch_laws.Ordinary_calls calls -> Tool_batch_laws.Ordinary_calls (List.map f calls)
  | Tool_batch_laws.Isolated_terminal only -> Tool_batch_laws.Isolated_terminal (f only)
  | Tool_batch_laws.Refused_mix _ as refusal -> refusal
;;

module Scope = Tool_contract.Resource_scope

(* Slot collisions only introduce candidates. Resource.conflict rechecks
   each one against the same opaque identity equality used by the producer. *)
let resources : (Scope.t, Scope.identity) Tool_batch_laws.Resource.model =
  { writes = Scope.writes
  ; occupied = Scope.occupied
  ; ancestors = Scope.ancestors
  ; same = Scope.equal_identity
  ; family = Scope.namespace_hash
  ; slot = (fun access relation identity -> Hashtbl.hash (access, relation, identity))
  }
;;

let plan ~resource_scopes ~execution_mode decision =
  Tool_batch_laws.plan_resources
    resources
    resource_scopes
    (fun call ->
       match execution_mode call with
       | Tool_contract.Concurrent -> Tool_batch_laws.Concurrent
       | Tool_contract.Serial -> Tool_batch_laws.Serial)
    decision
;;
