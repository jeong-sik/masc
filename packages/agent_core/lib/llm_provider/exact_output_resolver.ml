module Caps = Capabilities
module PC = Provider_config
module Binding = Exact_output_catalog_binding
module String_map = Map.Make (String)
module String_set = Set.Make (String)

type target_ref = Target_ref of string
type catalog_generation = Catalog_generation of string
type catalog_evidence = Catalog_evidence of string

(* [identity_fingerprint] hashes the provider id, model id, base url and
   request path along with the rest of the binding. *)
type target_identity =
  { target_ref : target_ref
  ; fingerprint : string
  }


type catalog_document =
  { source : string
  ; contents : string
  }

(* The credential a binding sends, as the binding resolved it. The keeper's
   request carries the key itself, resolved through the deployment's own
   credential selection; an exact request on the same binding sends that key,
   not a second read of an environment name. An environment name that
   resolved to nothing is kept by name, so the refusal can say which one. *)
type binding_credential =
  | Credential_not_declared
  | Credential_resolved of Secret.t
  | Credential_unresolved of { environment_variable : string }

(* What a slot's deployment declares about its model for exact output. The
   binding's capability override is not this declaration: a deployment can
   fill that override from the catalog's own answer, and a copy of what the
   catalog answers states nothing about the model. *)
type model_declaration =
  | No_model_declaration
  | Declared_model of Caps.capabilities

type declared_target =
  { target_ref : string
  ; binding : PC.t
  ; credential : binding_credential
  ; body_timeout_s : float option
  ; model_declaration : model_declaration
  }

type resolver_catalog_input =
  | Embedded_default
  | Embedded_with_targets of declared_target list
  | Full_replacement of catalog_document

type target_ref_error =
  | Empty_target_ref
  | Invalid_target_ref

type resolver_catalog_source =
  | Embedded_catalog
  | Full_replacement_catalog

type resolver_collision =
  | Duplicate_provider_identity
  | Duplicate_target_identity
  | Provider_alias_shadow

type resolver_binding_component =
  | Target_provider
  | Target_model

type target_binding_policy =
  | Require_all_target_bindings
  | Exclude_unbound_targets

type rejected_target_binding =
  { target_ref : string
  ; component : resolver_binding_component
  }

type resolver_endpoint_error = Binding.endpoint_error =
  | Malformed_base_url
  | Base_url_userinfo_not_allowed
  | Base_url_query_not_allowed
  | Base_url_fragment_not_allowed
  | Invalid_request_path
  | Unsupported_gemini_request_path
  | Invalid_gemini_model_path

type resolver_snapshot_error =
  | Catalog_parse_failed of
      { source : resolver_catalog_source
      ; detail : string
      }
  | Target_catalog_invalid of
      { source : resolver_catalog_source
      ; detail : string
      }
  | Catalog_collision of resolver_collision
  | Target_binding_missing of
      { target_ref : string
      ; component : resolver_binding_component
      }
  | Target_endpoint_invalid of
      { target_ref : string
      ; cause : resolver_endpoint_error
      }

(* Which wire this target's requests run on. A [[targets]] row in a catalog
   document names no binding, so the provider row it points at is the only
   thing that can answer; a deployment's binding answers for itself, because
   one provider row can serve more than one wire ([[providers]]
   identity_kinds) and only the binding says which of them this deployment
   reaches. Reading the row instead sent the Librarian's ollama_cloud slot to
   the native /api/chat surface while its Keeper requests ran on the
   OpenAI-compatible one (#37674); the Keeper path answered the same question
   from the binding after the mirror-image failure in #33652. A catalog
   document's target has no deployment either, so only a binding wire carries
   a model declaration. *)
type target_wire =
  | Catalog_provider_wire
  | Binding_wire of
      { config : PC.t
      ; credential : binding_credential
      ; model_declaration : model_declaration
      }

type target_declaration =
  { target_ref : target_ref
  ; provider_ref : string
  ; model_id : string
  ; enable_thinking : bool option
  ; reasoning_effort : Reasoning_effort.t option
  ; connect_timeout_s : float option
  ; body_timeout_s : float option
  ; wire : target_wire
      (* For [Binding_wire], the fields above are that binding's own values,
         read off its config once in [admit_declared]. They are a projection of
         it, not a second place to write them. *)
  }

type credential_outcome =
  | Credential_not_required
  | Credential_available of Secret.t
  | Credential_missing of string
  | Credential_missing_declared_key of string
      (** A catalog-wire target on a keyed provider row. The payload is the
          provider id, not an environment variable name: catalog rows state
          whether a key is needed, not where it lives. *)

type frozen_target =
  { config : PC.t
  ; capabilities : Caps.capabilities
  ; anthropic_thinking_control : Caps.anthropic_thinking_control option
  ; body_timeout_s : float option
  ; declared_headers : Exact_output_declared_headers.t
  ; credential : credential_outcome
  ; identity : target_identity
  }

type resolver_snapshot =
  { targets : frozen_target String_map.t
  ; generation : catalog_generation
  ; evidence : catalog_evidence
  ; rejected_target_bindings : rejected_target_binding list
  }

type admitted_target =
  { target : frozen_target
  ; generation : catalog_generation
  ; evidence : catalog_evidence
  }

type projection_target =
  { config : PC.t
  ; capabilities : Caps.capabilities
  ; anthropic_thinking_control : Caps.anthropic_thinking_control option
  ; body_timeout_s : float option
  ; declared_headers : Exact_output_declared_headers.t
  ; model_admitted : bool
  }

type selected_target =
  { config : PC.t
  ; capabilities : Caps.capabilities
  ; anthropic_thinking_control : Caps.anthropic_thinking_control option
  ; body_timeout_s : float option
  ; declared_headers : Exact_output_declared_headers.t
  ; identity : target_identity
  ; generation : catalog_generation
  ; evidence : catalog_evidence
  }

type target_selection_error =
  | Missing_target_credential of
      { target_ref : string
      ; environment_variable : string
      }
  | Missing_declared_target_credential of
      { target_ref : string
      ; provider_id : string
      }

type target_catalog_admission_error =
  | Target_ref_rejected of target_ref_error
  | Target_not_in_catalog of string

open Result.Syntax

let hash_parts parts =
  let material = Buffer.create 512 in
  List.iter
    (fun part ->
       Buffer.add_string material (string_of_int (String.length part));
       Buffer.add_char material ':';
       Buffer.add_string material part)
    parts;
  Agent_core_sha256.hex (Buffer.contents material)
;;

let admission_account_material (config : PC.t) =
  let local = match config.max_concurrent_requests, config.admission_account with
    | Some _, Some account -> [ "admission-account\000" ^ PC.Admission_account.to_string account ]
    | None, _ | Some _, None -> [] in
  match config.generation_authority with
  | None -> local
  | Some authority -> ("generation-authority\000" ^ Generation_dispatch.identity authority) :: local
;;

let valid_target_ref value =
  value <> ""
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' | ':' -> true
         | _ -> false)
       value
;;

let target_ref value =
  if value = ""
  then Error Empty_target_ref
  else if valid_target_ref value
  then Ok (Target_ref value)
  else Error Invalid_target_ref
;;

let target_ref_id (Target_ref value) = value
let catalog_generation_fingerprint (Catalog_generation value) = value
let catalog_evidence_sha256 (Catalog_evidence value) = value
let resolver_catalog_generation (snapshot : resolver_snapshot) = snapshot.generation
let resolver_catalog_evidence (snapshot : resolver_snapshot) = snapshot.evidence
let resolver_rejected_target_bindings snapshot = snapshot.rejected_target_bindings

let missing_catalog_row catalog ~provider_ref ~model_id =
  match Binding.resolve_exact ~catalog ~provider_ref ~model_id with
  | Ok (_ : Model_catalog.provider_entry * Model_catalog.model_entry) -> None
  | Error Binding.Provider_missing -> Some Target_provider
  | Error (Binding.Model_missing (_ : Model_catalog.provider_entry)) -> Some Target_model
;;

let target_identity_fingerprint identity = identity.fingerprint
let selected_target_with_admission_class (target : selected_target) admission_class =
  { target with config = { target.config with admission_class } }
;;

let selected_target_identity (target : selected_target) = target.identity
let selected_target_catalog_generation (target : selected_target) = target.generation
let selected_target_catalog_evidence (target : selected_target) = target.evidence

let selected_target_model_admitted (target : selected_target) =
  Binding.target_model_admitted target.capabilities ~model_id:target.config.model_id
;;

let target_catalog_error source detail = Error (Target_catalog_invalid { source; detail })

let target_result source =
  Result.map_error (fun detail -> Target_catalog_invalid { source; detail })
;;

let parse_target_declaration ~source toml =
  let* id =
    Binding.target_string_field ~target_label:"<unknown>" ~field:"id" toml
    |> target_result source
  in
  let* target_ref =
    match target_ref id with
    | Ok target_ref -> Ok target_ref
    | Error _ -> target_catalog_error source "target id is not canonical"
  in
  let known =
    [ "id"
    ; "provider_ref"
    ; "model_id"
    ; "enable_thinking"
    ; "connect_timeout_s"
    ; "body_timeout_s"
    ]
  in
  let* () =
    match Otoml.list_table_keys_result toml with
    | Error _ -> target_catalog_error source "target declaration is not a table"
    | Ok keys ->
      (match List.filter (fun key -> not (List.mem key known)) keys with
       | [] -> Ok ()
       | _ ->
         target_catalog_error source (Printf.sprintf "target %s has unknown fields" id))
  in
  let* provider_ref =
    Binding.target_string_field ~target_label:id ~field:"provider_ref" toml
    |> target_result source
  in
  let* raw =
    Binding.target_string_field ~target_label:id ~field:"model_id" toml
    |> target_result source
  in
  let* model_id =
    match Model_identifiers.Model_id.of_string raw with
    | Ok model_id -> Ok (Model_identifiers.Model_id.to_string model_id)
    | Error message -> target_result source (Error message)
  in
  let* enable_thinking =
    Binding.target_bool_field ~target_label:id ~field:"enable_thinking" toml
    |> target_result source
  in
  let* connect_timeout_s =
    Binding.target_float_field ~target_label:id ~field:"connect_timeout_s" toml
    |> target_result source
  in
  let* body_timeout_s =
    Binding.target_float_field ~target_label:id ~field:"body_timeout_s" toml
    |> target_result source
  in
  let* () =
    Binding.validate_timeout ~target_label:id ~field:"connect_timeout_s" connect_timeout_s
    |> target_result source
  in
  let* () =
    Binding.validate_timeout ~target_label:id ~field:"body_timeout_s" body_timeout_s
    |> target_result source
  in
  Ok
    { target_ref
    ; provider_ref
    ; model_id
    ; enable_thinking
    ; reasoning_effort = None
    ; connect_timeout_s
    ; body_timeout_s
    ; (* A document declares its slots next to the provider rows they name, so
         the catalog's credential name is the only one in play. *)
      wire = Catalog_provider_wire
    }
;;

let parse_target_catalog ~source contents =
  try
    let toml = Otoml.Parser.from_string contents in
    let declarations =
      match Otoml.find_opt toml (Otoml.get_array Fun.id) [ "targets" ] with
      | None -> []
      | Some declarations -> declarations
    in
    let* targets =
      List.fold_left
        (fun result declaration ->
           let* targets = result in
           let* target = parse_target_declaration ~source declaration in
           Ok (target :: targets))
        (Ok [])
        declarations
    in
    let* () =
      let rec unique seen = function
        | [] -> Ok ()
        | target :: rest ->
          let identity = target_ref_id target.target_ref |> String.lowercase_ascii in
          if String_set.mem identity seen
          then Error (Catalog_collision Duplicate_target_identity)
          else unique (String_set.add identity seen) rest
      in
      unique String_set.empty targets
    in
    Ok targets
  with
  | Otoml.Parse_error (_position, detail) ->
    Error (Target_catalog_invalid { source; detail })
  | Otoml.Type_error _ ->
    Error
      (Target_catalog_invalid
         { source; detail = "target catalog contains a value of the wrong type" })
;;

let normalize_identity value = String.lowercase_ascii (String.trim value)

let ensure_unique ~collision ~key entries =
  let rec loop seen = function
    | [] -> Ok ()
    | entry :: rest ->
      let identity = key entry in
      if String_set.mem identity seen
      then Error (Catalog_collision collision)
      else loop (String_set.add identity seen) rest
  in
  loop String_set.empty entries
;;

let provider_namespace providers =
  let wire_kind_labels = List.map PC.string_of_provider_kind PC.all_provider_kinds in
  List.fold_left
    (fun result (provider : Model_catalog.provider_entry) ->
       let* namespace = result in
       let* () =
         if
           List.exists
             (fun alias -> List.mem (normalize_identity alias) wire_kind_labels)
             provider.aliases
         then Error (Catalog_collision Provider_alias_shadow)
         else Ok ()
       in
       let labels = provider.id :: provider.aliases in
       List.fold_left
         (fun result label ->
            let* namespace = result in
            let label = normalize_identity label in
            match String_map.find_opt label namespace with
            | None -> Ok (String_map.add label provider.id namespace)
            | Some owner when String.equal owner provider.id -> Ok namespace
            | Some _ -> Error (Catalog_collision Provider_alias_shadow))
         (Ok namespace)
         labels)
    (Ok String_map.empty)
    providers
;;

let validate_catalog_source catalog targets =
  let* () =
    ensure_unique
      ~collision:Duplicate_provider_identity
      ~key:(fun (entry : Model_catalog.provider_entry) -> normalize_identity entry.id)
      (Model_catalog.provider_entries catalog)
  in
  let* () =
    ensure_unique
      ~collision:Duplicate_target_identity
      ~key:(fun entry -> target_ref_id entry.target_ref |> normalize_identity)
      targets
  in
  let* _ = provider_namespace (Model_catalog.provider_entries catalog) in
  Ok ()
;;

let endpoint_result ~target_ref =
  Result.map_error (fun cause ->
    Target_endpoint_invalid { target_ref = target_ref_id target_ref; cause })
;;

let validate_address ~kind ~base_url ~request_path =
  let* () = Binding.validate_base_url base_url in
  Binding.validate_request_path ~kind request_path
;;

let binding_address_error (binding : PC.t) =
  match
    validate_address
      ~kind:binding.PC.kind
      ~base_url:binding.PC.base_url
      ~request_path:binding.PC.request_path
  with
  | Ok () -> None
  | Error cause -> Some cause
;;

let validate_model_path ~target_ref kind model_id =
  Binding.validate_model_path kind model_id |> endpoint_result ~target_ref
;;

let option_float = function
  | None -> "none"
  | Some value -> Printf.sprintf "some:%.17g" value
;;

let option_string = function
  | None -> "none"
  | Some value -> "some:" ^ value
;;

let option_bool = function
  | None -> "none"
  | Some value -> "some:" ^ Binding.bool_string value
;;

let canonical_supported_models = function
  | None -> "none"
  | Some models -> "some:" ^ String.concat "," (List.sort_uniq String.compare models)
;;

let option_price = function
  | None -> "none"
  | Some value -> Printf.sprintf "some:%.17g" value
;;

(* Evidence is derived only from parsed, validated fields. Raw TOML bytes,
   comments, unknown keys, source labels, and credential values never
   enter this projection. Pricing remains evidence-only. *)
let canonical_catalog_evidence catalog model_entries target_declarations =
  let providers =
    Model_catalog.provider_entries catalog
    |> List.sort (fun (a : Model_catalog.provider_entry) b -> String.compare a.id b.id)
    |> List.concat_map (fun (provider : Model_catalog.provider_entry) ->
      let capability_policy = match provider.capability_policy with
        | Model_provider_catalog.Models_only -> "models_only"
        | Provider_defaults {base;by_identity_kind} ->
          let wires = by_identity_kind
            |> List.map (fun (wire, preset) ->
              Provider_kind.to_string wire, `String (Capability_preset.to_string preset))
            |> List.sort (fun (a, _) (b, _) -> String.compare a b) in
          Yojson.Safe.to_string (`Assoc [
            "base", `String (Capability_preset.to_string base);
            "by_identity_kind", `Assoc wires ]) in
      [ "provider"
      ; provider.id
      ; String.concat "," (List.sort_uniq String.compare provider.aliases)
      ; PC.string_of_provider_kind provider.kind
      ; String.concat
          ","
          (provider.identity_kinds
           |> List.map PC.string_of_provider_kind
           |> List.sort_uniq String.compare)
      ; provider.base_url
      ; provider.request_path
      ; if provider.requires_api_key then "api-key" else "none"
      ; option_string provider.default_model
      ; capability_policy
      ])
  in
  let models =
    model_entries
    |> List.sort Binding.compare_model_entries
    |> List.concat_map (fun (model : Model_catalog.model_entry) ->
      [ "model"
      ; option_string model.provider_name
      ; Model_identifiers.Model_id.to_string model.model_id
      ; option_string (Option.map Capability_preset.to_string model.base_label)
      ; Binding.option_int model.max_context_tokens
      ; Binding.option_int model.max_output_tokens
      ; option_bool model.supports_response_format_json
      ; option_bool model.supports_structured_output
      ; option_string (Option.map Capability_vocab.json_schema_dialect_to_string model.json_schema_dialect)
      ; option_bool model.supports_multimodal_inputs
      ; option_bool model.supports_image_input
      ; option_bool model.supports_audio_input
      ; option_bool model.supports_video_input
      ; option_bool model.supports_document_input
      ; option_bool model.supports_function_response_parts
      ; option_string model.modality_priority
      ; (match model.task with
         | None -> "none"
         | Some task -> Binding.task_string (Some task))
      ; "supported_models=" ^ canonical_supported_models model.supported_models
      ; option_bool model.supports_system_prompt
      ; option_bool model.supports_assistant_prefill
      ; Binding.anthropic_thinking_control_string
          (Binding.catalog_anthropic_thinking_control model.anthropic_thinking_control)
      ; "input_per_million=" ^ option_price model.input_per_million
      ; "output_per_million=" ^ option_price model.output_per_million
      ; "long_context="
        ^ (match model.long_context with
           | None -> "none"
           | Some (tier : Model_catalog.long_context_pricing) ->
             Printf.sprintf
               "threshold=%d,input=%s,output=%s"
               tier.threshold_tokens
               (option_price (Some tier.input_per_million))
               (option_price (Some tier.output_per_million)))
      ; "cache_write_multiplier=" ^ option_price model.cache_write_multiplier
      ; "cache_write_1h_multiplier=" ^ option_price model.cache_write_1h_multiplier
      ; "cache_write_12h_multiplier=" ^ option_price model.cache_write_12h_multiplier
      ; "cache_read_multiplier=" ^ option_price model.cache_read_multiplier
      ])
  in
  let targets =
    target_declarations
    |> List.sort (fun a b ->
      String.compare (target_ref_id a.target_ref) (target_ref_id b.target_ref))
    |> List.concat_map (fun target ->
      [ "target"
      ; target_ref_id target.target_ref
      ; target.provider_ref
      ; target.model_id
      ; option_bool target.enable_thinking
      ; option_string (Option.map Reasoning_effort.to_string target.reasoning_effort)
      ; option_float target.connect_timeout_s
      ; option_float target.body_timeout_s
      ]
      @
      (* The wire a slot runs on is part of what its evidence covers: the same
         provider row serves more than one, and a binding names which. A
         declared model is not a catalog row, so it is not evidence; the
         target identity fingerprints the declared capabilities it
         projects. *)
      (match target.wire with
       | Catalog_provider_wire -> [ "wire=catalog_provider" ]
       | Binding_wire { config = binding; credential = _; model_declaration = _ } ->
         [ "wire=binding"
         ; PC.string_of_provider_kind binding.PC.kind
         ; binding.PC.base_url
         ; binding.PC.request_path
         ; Binding.option_int binding.PC.max_concurrent_requests
         ] @ admission_account_material binding))
  in
  ("agent_core-exact-output-catalog-evidence-v5" :: providers) @ models @ targets
;;

let load_resolver_snapshot
      ?(target_binding_policy = Require_all_target_bindings)
      ?(catalog = Embedded_default)
      ()
  =
  let parse_model_catalog ~source ~parser_source contents =
    match Model_catalog.of_toml_string ~source:parser_source contents with
    | Ok catalog -> Ok catalog
    | Error detail -> Error (Catalog_parse_failed { source; detail })
  in
  let embedded_document =
    { source = "embedded exact-output catalog"
    ; contents = Model_catalog_embedded.contents
    }
  in
  (* A caller's slots arrive as a binding, so every request fact is read off
     that one value here. [target_ref] is still validated: it is the slot id
     the lane names, which the binding does not carry. *)
  let admit_declared (declared : declared_target) =
    let binding = declared.binding in
    match target_ref declared.target_ref with
    | Error _ ->
      Error
        (Target_catalog_invalid
           { source = Embedded_catalog
           ; detail =
               Printf.sprintf "declared target %S is not a target ref" declared.target_ref
           })
    | Ok target_ref ->
      let invalid detail =
        Target_catalog_invalid { source = Embedded_catalog; detail }
      in
      let timeout field value =
        Binding.validate_timeout ~target_label:declared.target_ref ~field value
        |> Result.map_error invalid
      in
      let* () = timeout "connect_timeout_s" binding.PC.connect_timeout_s in
      let* () = timeout "body_timeout_s" declared.body_timeout_s in
      (* The provider id qualifies the capability row this binding resolves
         against, so a binding without one names no catalog scope to admit. *)
      let* provider_ref =
        match binding.PC.provider_id with
        | Some provider_ref -> Ok provider_ref
        | None ->
          Error
            (invalid
               (Printf.sprintf
                  "declared target %S has a binding that names no provider"
                  declared.target_ref))
      in
      let* model_id =
        match Model_identifiers.Model_id.of_string binding.PC.model_id with
        | Ok model_id -> Ok (Model_identifiers.Model_id.to_string model_id)
        | Error message ->
          Error
            (invalid
               (Printf.sprintf
                  "declared target %S has invalid model_id: %s"
                  declared.target_ref
                  message))
      in
      Ok
        { target_ref
        ; provider_ref
        ; model_id
        ; enable_thinking = binding.PC.enable_thinking
        ; reasoning_effort = binding.PC.reasoning_effort
        ; connect_timeout_s = binding.PC.connect_timeout_s
        ; body_timeout_s = declared.body_timeout_s
        ; wire =
            Binding_wire
              { config = binding
              ; credential = declared.credential
              ; model_declaration = declared.model_declaration
              }
        }
  in
  let* base_source, base_document, declared_targets =
    match catalog with
    | Embedded_default -> Ok (Embedded_catalog, embedded_document, [])
    | Embedded_with_targets declared ->
      let* targets =
        List.fold_left
          (fun result declared ->
             let* targets = result in
             let* target = admit_declared declared in
             Ok (target :: targets))
          (Ok [])
          declared
        |> Result.map List.rev
      in
      Ok (Embedded_catalog, embedded_document, targets)
    | Full_replacement document -> Ok (Full_replacement_catalog, document, [])
  in
  let* base =
    parse_model_catalog
      ~source:base_source
      ~parser_source:base_document.source
      base_document.contents
  in
  (* A replacement document still declares its slots inline; the embedded
     catalog carries none, so for it [file_targets] is empty and the caller's
     declarations are the whole set. *)
  let* base_targets = parse_target_catalog ~source:base_source base_document.contents in
  let* () = validate_catalog_source base base_targets in
  let catalog = base in
  let model_entries = Model_catalog.model_entries base in
  let target_declarations = base_targets @ declared_targets in
  (* A target is asked for by its id as written, and the ids a caller declares
     are names somebody chose. Two of them that differ only in case are two. *)
  let* () =
    ensure_unique
      ~collision:Duplicate_target_identity
      ~key:(fun (target : target_declaration) -> target_ref_id target.target_ref)
      target_declarations
  in

  let* structural, rejected_target_bindings =
    List.fold_left
      (fun result (target : target_declaration) ->
         let* bindings, rejected = result in
         let reject component =
           let rejection =
             { target_ref = target_ref_id target.target_ref; component }
           in
           match target_binding_policy with
           | Require_all_target_bindings ->
             Error
               (Target_binding_missing
                  { target_ref = rejection.target_ref; component })
           | Exclude_unbound_targets -> Ok (bindings, rejection :: rejected)
         in
         (* What the model answers with on this target's wire, and the model
            row's own Anthropic thinking policy. A binding answers with the
            config its ordinary requests already run on: its own capability
            override first, else the frozen row laid over the base that wire
            selects. A model the catalog has no row for answers only with what
            its deployment declared, and has no row policy. Both are settled
            here, where the wire is matched, so no later step can pair a
            catalog wire with a declaration. *)
         let bind provider capabilities catalog_policy =
           Ok ((target, provider, capabilities, catalog_policy) :: bindings, rejected)
         in
         match
           Binding.resolve_exact
             ~catalog
             ~provider_ref:target.provider_ref
             ~model_id:target.model_id
         with
         | Error Binding.Provider_missing -> reject Target_provider
         | Ok (provider, model) ->
           let catalog_policy = Binding.anthropic_thinking_control_of_model model in
           (match target.wire with
            | Catalog_provider_wire ->
              bind
                provider
                (Binding.capabilities_of_catalog_binding
                   ~wire:provider.kind
                   ~request_path:provider.request_path
                   provider
                   model)
                catalog_policy
            | Binding_wire { config = binding; credential = _; model_declaration = _ } ->
              bind
                provider
                (match binding.PC.model_capabilities_override with
                 | Some capabilities -> capabilities
                 | None ->
                   Binding.capabilities_of_catalog_binding
                     ~wire:binding.PC.kind
                     ~request_path:binding.PC.request_path
                     provider
                     model)
                catalog_policy)
         | Error (Binding.Model_missing provider) ->
           (match target.wire with
            | Binding_wire
                { model_declaration = Declared_model capabilities; config = _; credential = _ }
              -> bind provider capabilities None
            | Binding_wire
                { model_declaration = No_model_declaration; config = _; credential = _ }
            | Catalog_provider_wire -> reject Target_model))
      (Ok ([], []))
      target_declarations
  in
  let rejected_target_bindings = List.rev rejected_target_bindings in
  let* targets =
    List.fold_left
      (fun result
        ( (target : target_declaration)
        , (provider : Model_catalog.provider_entry)
        , (capabilities : Caps.capabilities)
        , (catalog_policy : Caps.anthropic_thinking_control option) ) ->
         let* targets = result in
         let* () = Ok () in
         (* The wire, and with it the reasoning stance a request on that wire
            has to state. *)
         let kind, base_url, request_path, reasoning_uncontrolled =
           match target.wire with
           | Catalog_provider_wire ->
             provider.kind, provider.base_url, provider.request_path, false
           | Binding_wire { config = binding; credential = _; model_declaration = _ } ->
             ( binding.PC.kind
             , binding.PC.base_url
             , binding.PC.request_path
             , (* A wire that turns reasoning on by itself accepts one of two
                  answers: a named effort, or this row saying it rides the
                  provider's default. Dropping it here left the second kind of
                  row unable to say either, which is the same field-at-the-
                  boundary failure this change is about. *)
               binding.PC.reasoning_uncontrolled )
         in
         let* () =
           validate_address ~kind ~base_url ~request_path
           |> endpoint_result ~target_ref:target.target_ref
         in
         let* () =
           validate_model_path ~target_ref:target.target_ref kind target.model_id
         in
         let admission_account, generation_authority, max_concurrent_requests, admission_priority_run_limit =
           match target.wire with
           | Catalog_provider_wire -> None, None, None, None
           | Binding_wire { config = binding; _ } ->
             binding.PC.admission_account, binding.PC.generation_authority,
             binding.PC.max_concurrent_requests,
             binding.PC.admission_priority_run_limit
         in
         (* A binding answers with the policy its ordinary requests run on: its
            own deployment declaration first, else the frozen catalog row.
            Without this a row that carries no policy but gains a deployment
            declaration would honor it on the turn path and ignore it here. *)
         let anthropic_thinking_control =
           match target.wire with
           | Catalog_provider_wire -> catalog_policy
           | Binding_wire { config = binding; _ } ->
             (match binding.PC.model_anthropic_thinking_control_override with
              | Some _ as declared -> declared
              | None -> catalog_policy)
         in
         (* The binding's own requests send its declared headers, so an exact
            request on it sends them too (an OpenCode Go endpoint refuses a
            request without its session header). They stay out of
            [projection_config.headers]: the plan refuses headers there as
            caller-supplied, and writes these from [declared_headers]. *)
         let declared_headers =
           match target.wire with
           | Catalog_provider_wire -> Exact_output_declared_headers.empty
           | Binding_wire { config = binding; _ } ->
             Exact_output_declared_headers.of_binding_headers binding.PC.headers
         in
         let cache_system_prompt =
           match target.wire with
           | Catalog_provider_wire -> false
           | Binding_wire { config = binding; _ } -> binding.PC.cache_system_prompt
         in
         (* Which hosts behind a router may see the prompt is for the binding to
            say, whoever sends the request. *)
         let provider_only, provider_ignore =
           match target.wire with
           | Catalog_provider_wire -> [], []
           | Binding_wire { config = binding; _ } ->
             binding.PC.provider_only, binding.PC.provider_ignore
         in
         (* The binding can give this deployment less room than the model
            supports, or be the only source of a window. Freeze that limit
            with the wire. The capability projection already fingerprints
            the model ceiling, so only a distinct effective limit adds a
            part. Keep invalid limits for Input_budget to reject. *)
         let max_context, context_material =
           let ceiling = capabilities.max_context_tokens in
           match target.wire with
           | Catalog_provider_wire -> ceiling, []
           | Binding_wire { config = binding; _ } ->
             (match binding.PC.max_context, ceiling with
              | None, _ -> ceiling, []
              | Some declared, Some cap when declared >= cap -> ceiling, []
              | Some declared, _ ->
                Some declared, [ "binding-context\000" ^ string_of_int declared ])
         in
         let projection_config =
           PC.make
             ~kind
             ~provider_id:provider.id
             ~model_id:target.model_id
             ~base_url
             ~headers:[]
             ~request_path
             ?max_context
             ~cache_system_prompt
             ~provider_only
             ~provider_ignore
             ?enable_thinking:target.enable_thinking
             ?reasoning_effort:target.reasoning_effort
             ~model_capabilities_override:capabilities
             ?model_anthropic_thinking_control_override:anthropic_thinking_control
             ~reasoning_uncontrolled
             ?connect_timeout_s:target.connect_timeout_s
             ?admission_account
             ?generation_authority
             ?max_concurrent_requests
             ?admission_priority_run_limit
             ()
         in
         let codec =
           Provider_http_codec.of_config projection_config
           |> Provider_http_codec.fingerprint_tag
         in
         let identity_fingerprint =
           hash_parts
             ([ "agent_core-exact-output-target-v6"
              ; target_ref_id target.target_ref
              ; provider.id
              ; PC.string_of_provider_kind kind
              ; target.model_id
              ; base_url
              ; request_path
              ; (match target.wire with
                 | Catalog_provider_wire ->
                   if provider.requires_api_key then "api-key" else "none"
                 | Binding_wire { credential = Credential_not_declared; _ } ->
                   "credential=none"
                 | Binding_wire { credential = Credential_resolved _; _ } ->
                   "credential=binding"
                 | Binding_wire
                     { credential = Credential_unresolved { environment_variable }; _ } ->
                   "credential=unresolved:" ^ environment_variable)
              ; option_bool target.enable_thinking
              ; option_string (Option.map Reasoning_effort.to_string target.reasoning_effort)
              ; option_float target.connect_timeout_s
              ; option_float target.body_timeout_s
              ; Binding.option_int max_concurrent_requests
              ; codec
              ; "content-type\000application/json"
              ]
              @ context_material
              @ admission_account_material projection_config
              @ List.map
                  (fun (name, value) -> "declared-header\000" ^ name ^ "\000" ^ value)
                  (Exact_output_declared_headers.to_list declared_headers)
              @ List.map (fun host -> "provider-only\000" ^ host) provider_only
              @ List.map (fun host -> "provider-ignore\000" ^ host) provider_ignore
              @ Binding.functional_capability_projection
                  capabilities
                  ~anthropic_thinking_control)
         in
         let identity =
           { target_ref = target.target_ref; fingerprint = identity_fingerprint }
         in
         let credential =
           match target.wire with
           (* The key the binding's own requests carry -- not a second read of
              an environment name, which the deployment's credential selection
              may resolve to a different key than the name alone does. *)
           | Binding_wire { credential = Credential_resolved key; _ } ->
             Credential_available key
           | Binding_wire { credential = Credential_not_declared; _ } ->
             Credential_not_required
           | Binding_wire { credential = Credential_unresolved { environment_variable }; _ }
             -> Credential_missing environment_variable
           | Catalog_provider_wire ->
             (* Catalog rows state whether a key is needed, not where it
                lives; a catalog-wire target on a keyed provider has no
                credential source, so admission names the provider with the
                declared-key outcome rather than the env-var one. *)
             if provider.requires_api_key
             then Credential_missing_declared_key provider.id
             else Credential_not_required
         in
         let target_id = target_ref_id target.target_ref in
         Ok
           (String_map.add
              target_id
              { config = projection_config
              ; capabilities
              ; anthropic_thinking_control
              ; body_timeout_s = target.body_timeout_s
              ; declared_headers
              ; credential
              ; identity
              }
              targets))
      (Ok String_map.empty)
      structural
  in
  let generation =
    String_map.bindings targets
    |> List.concat_map (fun (id, (target : frozen_target)) ->
      [ id; target.identity.fingerprint ])
    |> fun material ->
    Catalog_generation (hash_parts ("agent_core-catalog-generation-v1" :: material))
  in
  let evidence_material =
    canonical_catalog_evidence catalog model_entries target_declarations
  in
  let evidence = Catalog_evidence (hash_parts evidence_material) in
  Ok { targets; generation; evidence; rejected_target_bindings }
;;

let admit_target_ref snapshot value =
  match target_ref value with
  | Error error -> Error (Target_ref_rejected error)
  | Ok (Target_ref id) ->
    (match String_map.find_opt id snapshot.targets with
     | None -> Error (Target_not_in_catalog id)
     | Some target ->
       Ok { target; generation = snapshot.generation; evidence = snapshot.evidence })
;;

let admitted_target_identity (admitted : admitted_target) = admitted.target.identity
let admitted_target_catalog_generation (admitted : admitted_target) = admitted.generation
let admitted_target_catalog_evidence (admitted : admitted_target) = admitted.evidence

(* The output budget an exact request declares as [max_tokens]. It is a
   per-lane fact, not a per-binding one: the same slot can serve two lanes
   with different budgets, so the override is applied to the lane's own
   admitted handle after the shared catalog lookup, never written back into
   the cached target. The projection config above carries no [max_tokens]:
   the catalog's [max_output_tokens] is a validation bound (what the model
   can emit), not a request value, so without a lane budget the field follows
   [Backend_openai_request.output_token_receipt] — omitted on the optional
   envelopes, the catalog fallback only where the wire requires the field.
   The binding identity is untouched: it names the wire, not the budget. *)
let admitted_target_with_max_tokens (admitted : admitted_target) max_tokens =
  { admitted with
    target =
      { admitted.target with
        config = { admitted.target.config with max_tokens = Some max_tokens }
      }
  }
;;

let projection_target (admitted : admitted_target) =
  let target = admitted.target in
  { config = target.config
  ; capabilities = target.capabilities
  ; anthropic_thinking_control = target.anthropic_thinking_control
  ; body_timeout_s = target.body_timeout_s
  ; declared_headers = target.declared_headers
  ; model_admitted =
      Binding.target_model_admitted target.capabilities ~model_id:target.config.model_id
  }
;;

let resolve_target (admitted : admitted_target) =
  let target = admitted.target in
  let target_ref = target_ref_id target.identity.target_ref in
  let select frozen_api_key =
    let config = { target.config with api_key = frozen_api_key } in
    let selected : selected_target =
      { config
      ; capabilities = target.capabilities
      ; anthropic_thinking_control = target.anthropic_thinking_control
      ; body_timeout_s = target.body_timeout_s
      ; declared_headers = target.declared_headers
      ; identity = target.identity
      ; generation = admitted.generation
      ; evidence = admitted.evidence
      }
    in
    Ok selected
  in
  match target.credential with
  | Credential_missing environment_variable ->
    Error (Missing_target_credential { target_ref; environment_variable })
  | Credential_missing_declared_key provider_id ->
    Error (Missing_declared_target_credential { target_ref; provider_id })
  | Credential_not_required -> select Secret.empty
  | Credential_available frozen_api_key -> select frozen_api_key
;;
