type authentication =
  | No_auth
  | Caller_api_key

type entry =
  { id : string
  ; aliases : string list
  ; kind : Provider_kind.t
  ; base_url : string
  ; request_path : string
  ; authentication : authentication
  ; default_model : string option
  ; discovery_timeout_s : float option
  ; max_context : int option
  ; capabilities : Capability_profile.capabilities option
  }

type error =
  | Conflicting_identity of { identity : string; provider_ids : string list }

let error_to_string = function
  | Conflicting_identity {identity;provider_ids} ->
    Printf.sprintf "provider identity %S is shared by %s" identity
      (String.concat ", " provider_ids)

module Ids = Map.Make(String)
type t =
  { declared : entry list
  ; by_identity : entry Ids.t
  ; models : Model_catalog.t option
  ; policy_providers : Model_catalog.provider_entry Ids.t
  }

let normalize s = String.trim s |> String.lowercase_ascii
open Result.Syntax

let of_model_entry (entry : Model_catalog.provider_entry) =
  let capabilities = match entry.capability_policy with
    | Model_provider_catalog.Models_only -> None
    | Provider_defaults {base;by_identity_kind=_} ->
      Some (Capability_profile.capabilities_of_preset base) in
  { id=entry.id;aliases=entry.aliases;
    kind=entry.kind;base_url=entry.base_url;request_path=entry.request_path;
    authentication=(if entry.requires_api_key then Caller_api_key else No_auth);
    default_model=entry.default_model;discovery_timeout_s=entry.discovery_timeout_s;
    max_context=Option.bind capabilities (fun capabilities -> capabilities.Capability_profile.max_context_tokens);
    capabilities }

let admit ~models ~policy_providers declared =
  let rec identities entry index = function
    | [] -> Ok index
    | identity::rest ->
      (match Ids.find_opt identity index with
       | Some other -> Error (Conflicting_identity
           {identity;provider_ids=[other.id;entry.id]})
       | None -> identities entry (Ids.add identity entry index) rest) in
  let rec loop index = function
    | [] -> Ok {declared;by_identity=index;models;policy_providers}
    | entry::rest ->
      let* index = identities entry index
          (List.map normalize (entry.id::entry.aliases)) in
      loop index rest in
  loop Ids.empty declared

let of_model_catalog models =
  let providers = match models with None -> [] | Some catalog -> Model_catalog.provider_entries catalog in
  let policy_providers = List.fold_left
    (fun index (provider : Model_catalog.provider_entry) ->
      Ids.add (normalize provider.id) provider index)
    Ids.empty providers in
  admit ~models ~policy_providers (List.map of_model_entry providers)

let models t = t.models
let entries t = t.declared
let find t label = Ids.find_opt (normalize label) t.by_identity
let requires_api_key = function No_auth -> false | Caller_api_key -> true

let policy_provider t provider_id =
  Option.bind (find t provider_id) (fun entry ->
    Option.map (fun provider -> entry, provider)
      (Ids.find_opt (normalize entry.id) t.policy_providers))

let model_catalog_for_provider t provider =
  Option.map (fun catalog -> match provider with
    | Model_catalog.Declared_provider id ->
      (match policy_provider t id with
       | Some (_, provider) -> Model_catalog.with_provider_entry catalog provider
       | None -> Model_catalog.without_providers catalog)
    | Model_catalog.Anonymous_wire _ -> Model_catalog.without_providers catalog)
    t.models

let supports_parallel_tool_suppression t ~provider_id =
  match policy_provider t provider_id with
  | Some (_, provider) -> provider.Model_catalog.supports_parallel_tool_suppression
  | None -> false

let supports_extended_cache_ttl t ~provider_id =
  match policy_provider t provider_id with
  | Some (_, provider) -> provider.Model_catalog.supports_extended_cache_ttl
  | None -> false

let supports_prompt_cache_retention t ~provider_id =
  match policy_provider t provider_id with
  | Some (_, provider) -> provider.Model_catalog.supports_prompt_cache_retention
  | None -> false

let supports_provider_routing_filter t ~provider_id =
  match policy_provider t provider_id with
  | Some (_, provider) -> provider.Model_catalog.supports_provider_routing_filter
  | None -> false

let default_cache_ttl_s t ~provider_id =
  match policy_provider t provider_id with
  | Some (_, provider) -> provider.Model_catalog.default_cache_ttl_s
  | None -> None

let default_cache_retention t ~provider_id =
  match policy_provider t provider_id with
  | Some (_, provider) -> provider.Model_catalog.default_cache_retention
  | None -> None

type default_error =
  | Invalid_model_catalog of string
  | Invalid_provider_declarations of error
exception Invalid_default_catalog of default_error

let embedded = Lazy.Mutexed.from_fun (fun () ->
  match Model_catalog.load_default () with
  | Error detail -> raise (Invalid_default_catalog (Invalid_model_catalog detail))
  | Ok models ->
    (match of_model_catalog (Some models) with
     | Ok snapshot -> snapshot
     | Error detail ->
       raise (Invalid_default_catalog (Invalid_provider_declarations detail))))

(* Publication and selection have different lifetimes. A writer can restore
   the exact same immutable catalog after another selection has been visible.
   Keep a fresh identity in the same atomic cell as the selection so a
   multi-step reader can detect that intervening write. *)
type publication = { selection : t option; identity : unit ref }
let publication selection = { selection; identity = ref () }
let published = Atomic.make (publication None)
let publish snapshot = Atomic.set published (publication (Some snapshot))
let reset () = Atomic.set published (publication None)
let observe () = Atomic.get published
let is_current observed = observed.identity == (observe ()).identity
let selection observed = match observed.selection with
  | Some snapshot -> snapshot
  | None -> Lazy.Mutexed.force embedded
let current () = selection (observe ())
