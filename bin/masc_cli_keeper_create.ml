(** Implementation of the [masc keeper-create] declaration and its answer. See
    the interface for what each value promises. *)

module Keeper_microvm_backend = Masc.Keeper_microvm_backend
module Keeper_activation_mode = Masc.Keeper_activation_mode

type flags =
  { name : string
  ; instructions : string
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option
  ; sandbox_image : string option
  ; network_mode : Keeper_types_profile_sandbox.network_mode option
  ; microvm_backend : Keeper_microvm_backend.t option
  ; remote_endpoint : string option
  ; mention_targets : string list
  ; board_interests : string list
  ; skills : string list option
  ; max_context_override : int option
  ; activation_mode : Keeper_activation_mode.t option
  }

;;

let spellings values = String.concat ", " values

let flags_of_strings ~name ~instructions ~sandbox_profile ~sandbox_image
    ~network_mode ~microvm_backend ~remote_endpoint ~mention_targets
    ~board_interests ~skills ~max_context_override ~activation_mode =
  let profile_opt =
    match String_util.trim_nonempty sandbox_profile with
    | None -> Ok None
    | Some raw ->
      (match Keeper_types_profile_sandbox.sandbox_profile_of_string raw with
       | Some profile -> Ok (Some profile)
       | None ->
         Error
           (Printf.sprintf
              "masc keeper-create: unknown --sandbox-profile %S (%s). \
               Nothing was created."
              raw
              (spellings
                 Keeper_types_profile_sandbox.valid_sandbox_profile_strings)))
  in
  let network_mode_opt =
    match Option.bind network_mode String_util.trim_nonempty with
    | None -> Ok None
    | Some raw ->
      (match Keeper_types_profile_sandbox.network_mode_of_string raw with
       | Some mode -> Ok (Some mode)
       | None ->
         Error
           (Printf.sprintf
              "masc keeper-create: unknown --network-mode %S (%s). \
               Nothing was created."
              raw
              (spellings Keeper_types_profile_sandbox.valid_network_mode_strings)))
  in
  let microvm_backend_opt =
    match Option.bind microvm_backend String_util.trim_nonempty with
    | None -> Ok None
    | Some raw ->
      (match Keeper_microvm_backend.of_string raw with
       | Some backend -> Ok (Some backend)
       | None ->
         Error
           (Printf.sprintf
              "masc keeper-create: unknown --microvm-backend %S (%s). \
               Nothing was created."
              raw
              (spellings Keeper_microvm_backend.valid_strings)))
  in
  let activation_mode_opt =
    match Option.bind activation_mode String_util.trim_nonempty with
    | None -> Ok None
    | Some raw ->
      (match Keeper_activation_mode.of_string raw with
       | Some mode -> Ok (Some mode)
       | None ->
         Error
           (Printf.sprintf
              "masc keeper-create: unknown --activation-mode %S (%s). \
               Nothing was created."
              raw
              (spellings
                 (List.map
                    Keeper_activation_mode.to_string
                    Keeper_activation_mode.all))))
  in
  match profile_opt with
  | Error message -> Error message
  | Ok sandbox_profile ->
    (match network_mode_opt with
     | Error message -> Error message
     | Ok network_mode ->
       (match microvm_backend_opt with
        | Error message -> Error message
        | Ok microvm_backend ->
          (match activation_mode_opt with
           | Error message -> Error message
           | Ok activation_mode ->
             Ok
               { name
               ; instructions
               ; sandbox_profile
               ; sandbox_image
               ; network_mode
               ; microvm_backend
               ; remote_endpoint
               ; mention_targets
               ; board_interests
               ; skills
               ; max_context_override
               ; activation_mode
               })))

(* One sentence per mode, exhaustive on the variant: a mode the typed owner
   gains has no sentence here until someone writes it, and the compiler says
   so, where a hand-kept list of sentences keeps describing the modes it
   knew. The sentences describe behaviour and stop there: which mode a keeper
   wants is the operator's to decide, and a command that guessed it from the
   instructions text would be guessing at exactly the field this refusal
   exists to stop it guessing. *)
let network_mode_behaviour = function
  | Keeper_types_profile_sandbox.Network_none ->
    "the guest has no network. A web search, a git push, or any HTTP call \
     inside it fails."
  | Keeper_types_profile_sandbox.Network_inherit ->
    "the guest uses the network supplied by its host. A Docker container is on \
     Docker's bridge network and does not reach what listens only on the host's 127.0.0.1. \
     Firecracker needs a dedicated TAP and guest address."
  | Keeper_types_profile_sandbox.Network_policy ->
    "Apple Container and Firecracker use the Keeper's CONNECT proxy. \
     Firecracker needs no TAP for this mode. Set egress_allow in the editor \
     or manage allowed hosts in Keeper settings. An empty list denies all destinations. \
     A saved microVM declaration can still fail at boot if its runtime has no policy proxy."
;;

let network_mode_behaviours =
  List.map
    (fun mode ->
       ( Keeper_types_profile_sandbox.network_mode_to_string mode
       , network_mode_behaviour mode ))
    Keeper_types_profile_sandbox.all_network_modes
;;

let network_mode_behaviour_lines =
  List.map
    (fun (spelling, behaviour) -> Printf.sprintf "  %-8s %s" spelling behaviour)
    network_mode_behaviours
  @ [ "Nothing was created." ]
;;

let missing_network_mode_message =
  String.concat
    "\n"
    (Printf.sprintf
       "masc keeper-create: --network-mode is required (%s)."
       (spellings Keeper_types_profile_sandbox.valid_network_mode_strings)
     :: network_mode_behaviour_lines)
;;

(* The same requirement, said about the form. The flags path refuses a missing
   mode and the manpage says so without qualification, but the form path
   judged only [name]: an operator who deleted the stem's empty
   [network_mode] line -- a plain reaction to an empty string -- sent a
   declaration with the key absent, and the server took the profile default of
   [none]. That is the incident this command was written to stop, reached
   through the command itself. *)
let form_missing_network_mode_message =
  String.concat
    "\n"
    (Printf.sprintf
       "The form needs a non-blank \"network_mode\" string (%s)."
       (spellings Keeper_types_profile_sandbox.valid_network_mode_strings)
     :: network_mode_behaviour_lines)
;;

let form_blank_sandbox_profile_message =
  Printf.sprintf
    "The form's \"sandbox_profile\" is blank. Name where the Keeper runs (%s). Nothing was \
     created."
    (spellings Keeper_types_profile_sandbox.valid_sandbox_profile_strings)
;;

let missing_name_message =
  "masc keeper-create: --name is required. Nothing was created."
;;

let missing_sandbox_profile_message =
  Printf.sprintf
    "masc keeper-create: --sandbox-profile is required (%s). Nothing was created."
    (spellings Keeper_types_profile_sandbox.valid_sandbox_profile_strings)
;;

(* Without --host the command finds the address the server binds. A server
   bound to 0.0.0.0 holds 127.0.0.1 at its port, so it is reached there, as
   restart reaches it. An IPv6 wildcard leaves 127.0.0.1 at that port to
   whichever process binds it ([Server_startup_takeover.loopback_listener]),
   so [::] is refused with the other addresses: the credential sent here is
   an Admin session. *)
let dialed_host host =
  match Unix.inet_addr_of_string (String.trim host) with
  | address when address = Unix.inet_addr_any -> Host_address.loopback_peer
  | (_ : Unix.inet_addr) -> host
  | exception Failure (_ : string) -> host
;;

let target_origin ~host ~port =
  let dialed = dialed_host host in
  let origin =
    Printf.sprintf
      "http://%s:%d"
      Host_address.(url_host_to_string (url_host_of_string dialed))
      port
  in
  if port > 0 && port <= 65535 && Host_address.is_loopback_host dialed
     && Host_address.is_loopback_origin origin
  then Ok origin
  else
    Error
      (Printf.sprintf
         "masc keeper-create: host %S is not a loopback address. \
          Operator Keeper creation requires an active Admin session, and \
          local-operator credentials are only sent to loopback (127.0.0.1, \
          localhost, or ::1). Nothing was created."
         host)
;;

let workspace_default_requested (flags : flags) =
  Option.is_none flags.sandbox_profile && Option.is_none flags.network_mode
  && Option.is_none flags.microvm_backend && Option.is_none flags.remote_endpoint
  && Option.is_none flags.sandbox_image
;;

let sandbox_fields (flags : flags) =
  match flags.sandbox_profile, flags.network_mode with
  | None, None when workspace_default_requested flags -> Ok []
  | None, _ -> Error missing_sandbox_profile_message
  | Some _, None -> Error missing_network_mode_message
  | Some profile, Some mode ->
    Ok [ "sandbox_profile", `String (Keeper_types_profile_sandbox.sandbox_profile_to_string profile)
       ; "network_mode", `String (Keeper_types_profile_sandbox.network_mode_to_string mode) ]
;;

let declaration_of_flags (flags : flags) : (Yojson.Safe.t, string) result =
  match String_util.trim_nonempty flags.name with
  | None -> Error missing_name_message
  | Some name ->
    (match sandbox_fields flags with
     | Error message -> Error message
     | Ok sandbox ->
          let instructions =
            match String_util.trim_nonempty flags.instructions with
            | None -> []
            | Some text -> [ "instructions", `String text ]
          in
          (* Passed through untrimmed-to-default: the server owns the rule
             that a docker or microvm keeper names its image (#37523), so a
             missing one is refused there with the TOML line to add. *)
          let sandbox_image =
            match Option.bind flags.sandbox_image String_util.trim_nonempty with
            | None -> []
            | Some image -> [ "sandbox_image", `String image ]
          in
          let microvm_backend =
            match flags.microvm_backend with
            | None -> []
            | Some backend ->
              [ "microvm_backend", `String (Keeper_microvm_backend.to_string backend) ]
          in
          let remote_endpoint =
            match flags.remote_endpoint with
            | None -> []
            | Some endpoint -> [ "remote_endpoint", `String endpoint ]
          in
          let mention_targets =
            match flags.mention_targets with
            | [] -> []
            | targets -> [ "mention_targets", Json_encode.string_list targets ]
          in
          let board_interests =
            match flags.board_interests with
            | [] -> []
            | interests -> [ "board_interests", Json_encode.string_list interests ]
          in
          let skills =
            match flags.skills with
            | None -> []
            | Some names -> [ "skills", `Assoc [ "names", Json_encode.string_list names ] ]
          in
          let max_context_override =
            match flags.max_context_override with
            | None -> []
            | Some value -> [ "max_context_override", `Int value ]
          in
          let activation_mode =
            match flags.activation_mode with
            | None -> []
            | Some value ->
              [ "activation_mode", `String (Keeper_activation_mode.to_string value) ]
          in
          Ok
            (`Assoc
                ([ "name", `String name ]
                 @ sandbox
                 @ instructions
                 @ sandbox_image
                 @ microvm_backend
                 @ remote_endpoint
                 @ mention_targets
                 @ board_interests
                 @ skills
                 @ max_context_override
                 @ activation_mode)))
;;

let form_stem = Masc.Keeper_turn_up_args.creation_stem

let flag_alternative =
  "In a script or a pipe, pass the declaration as flags: --name, \
   --sandbox-profile, --network-mode, --instructions."
;;

let form_input_refusal ~stdin_is_tty ~editor =
  if not stdin_is_tty
  then
    Some
      (String.concat
         "\n"
         [ "masc keeper-create --edit needs a terminal."
         ; flag_alternative
         ; "Nothing was created."
         ])
  else (
    match editor with
    | Some _ -> None
    | None ->
      Some
        (String.concat
           "\n"
           [ "masc keeper-create --edit needs $EDITOR or $VISUAL set."
           ; flag_alternative
           ; "Nothing was created."
           ]))
;;

let declaration_of_form edited =
  match Yojson.Safe.from_string edited with
  | exception Yojson.Json_error message ->
    Error (Printf.sprintf "The form is not JSON: %s. Nothing was created." message)
  | `Assoc _ as declaration ->
    (match Option.bind (Json_util.assoc_string_opt "name" declaration) String_util.trim_nonempty with
     | None ->
       Error "The form needs a non-blank \"name\" string. Nothing was created."
     | Some name ->
       (* [Json_util.assoc_string_opt] answers [None] for a blank string as
          well as for an absent key, so the stem's own empty [network_mode]
          and a deleted line are refused by the same branch, with the same
          sentence, before a socket opens. The spelling itself is the
          server's to judge; this only holds the operator to making the
          choice. *)
       (match Json_util.assoc_string_opt "network_mode" declaration with
        | None -> Error form_missing_network_mode_message
        | Some _ ->
          (* A deleted line keeps the profile an existing Keeper has saved, so
             only the stem's own blank is refused. *)
          (match Json_util.assoc_member_opt "sandbox_profile" declaration with
           | Some (`String raw) when String.equal (String.trim raw) "" ->
             Error form_blank_sandbox_profile_message
           | Some _ | None -> Ok (declaration, name))))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "The form must be a JSON object. Nothing was created."
;;

type request =
  { keeper_name : string
  ; body : string
  ; create_only : bool
  }

let values key fields =
  List.filter_map (fun (k, v) -> if String.equal k key then Some v else None) fields
;;

let request_of_declaration ~create_only (declaration, keeper_name) =
  let send create_only fields =
    Ok { keeper_name; body = Yojson.Safe.to_string (`Assoc fields); create_only }
  in
  match declaration with
  | `Assoc fields ->
    (match values "name" fields, values "create_only" fields with
     | [`String name], control when String.equal (String.trim name) keeper_name ->
       (match control with
        | [] when create_only -> send true (("create_only", `Bool true) :: fields)
        | [] -> send false fields
        | [`Bool false] when create_only ->
          Error "--create-only conflicts with create_only=false in the form. Nothing was sent."
        | [`Bool value] -> send value fields
        | _ -> Error "Use a single boolean for create_only. Nothing was sent.")
     | _ -> Error "The declaration needs one matching Keeper name. Nothing was sent.")
  | _ -> Error "The declaration must be an object. Nothing was sent."
;;

type outcome =
  | Created of
      { name : string
      ; sandbox_profile : string
      ; network_mode : string
      }
  | Reconfigured of { name : string }
  | Name_taken
  | Revision_conflict
  | Unauthorized of string
  | Refused of string
  | Unreachable of string

let parsed_body body =
  match Yojson.Safe.from_string body with
  | json -> Some json
  | exception Yojson.Json_error _ -> None
;;

(* The server's own words when it wrote any, the raw body when it did not. A
   body that is not JSON is still what the server said, and hiding it behind a
   sentence of this command's own would cost the operator the only account of
   the refusal there is. *)
let server_message body =
  match Masc.Refusal_sentence.of_body body with
  | Some message when not (String.equal (String.trim message) "") -> message
  | Some (_ : string) | None -> body
;;

(* The create handler returns the isolation it started with. The update
   handler returns the revised Keeper under [meta], including when the new
   settings only take effect after the current turn. Require the identity
   from both the HTTP envelope and the actual handler. *)
let creation_receipt request json =
  let name = request.keeper_name in
  let invalid =
    Refused "The response did not confirm the requested change. Check the Keeper before retrying."
  in
  let decode detail =
    match values "name" detail, values "sandbox_profile" detail,
          values "network_mode" detail, values "meta" detail, values "runtime_sync" detail with
    | [`String target], [`String sandbox_profile], [`String network_mode], [], []
      when String.equal target name ->
      let module Sandbox = Keeper_types_profile_sandbox in
      (match Sandbox.sandbox_profile_of_string sandbox_profile,
             Sandbox.network_mode_of_string network_mode with
       | Some profile, Some mode ->
         Created
           { name
           ; sandbox_profile = Sandbox.sandbox_profile_to_string profile
           ; network_mode = Sandbox.network_mode_to_string mode
           }
       | None, _ | Some _, None -> invalid)
    | [], [], [], [`Assoc meta], [`String sync]
      when String.trim sync <> "" && values "name" meta = [`String name] ->
      if request.create_only then
        Refused "The server reported an update for a create-only request. Check the existing Keeper."
      else Reconfigured { name }
    | _ -> invalid
  in
  match json with
  | `Assoc fields ->
    (match values "ok" fields, values "action" fields, values "name" fields, values "detail" fields with
     | [`Bool true], [`String "up"], [`String target], [`Assoc detail]
       when String.equal target name -> decode detail
     | _ -> invalid)
  | _ -> invalid
;;

let rejected_outcome request ~body json =
  let refused () = Refused (server_message body) in
  match json with
  | `Assoc fields ->
    (match values "detail" fields, values "keeper_config_write" fields with
     | [`Assoc detail], [] ->
       (match values "code" detail with
        | [`String code] when String.equal code Masc.Keeper_turn_up_update.config_revision_conflict_code ->
          Revision_conflict
        | [`String code] when request.create_only && String.equal code Masc.Keeper_turn_up.name_conflict_code
                              && values "ok" fields = [`Bool false]
                              && values "action" fields = [`String "up"]
                              && values "name" fields = [`String request.keeper_name] ->
          Name_taken
        | _ -> refused ())
     | _ -> refused ())
  | _ -> refused ()
;;

let http_unauthorized = 401
let http_forbidden = 403
let http_lowest_success = 200
let http_lowest_redirect = 300

let outcome_of_response request ~status ~body =
  if status = http_unauthorized || status = http_forbidden
  then Unauthorized (server_message body)
  else if status >= http_lowest_success && status < http_lowest_redirect
  then (
    match parsed_body body with
    | None ->
      Refused
        (Printf.sprintf
           "The server accepted the declaration, but its answer is not JSON: %s"
           body)
    | Some json -> creation_receipt request json)
  else (
    match parsed_body body with
    | None -> Refused body
    | Some json -> rejected_outcome request ~body json)
;;

let render request outcome =
  let retry_note =
    if request.create_only then
      "Check whether the Keeper exists. A create-only request will refuse an existing name."
    else
      "Running the command again can change the settings of a Keeper with the same name."
  in
  match outcome with
  | Created { name; sandbox_profile; network_mode } ->
    ( String.concat
        "\n"
        [ Printf.sprintf "%s: created" name
        ; Printf.sprintf "  sandbox_profile  %s" sandbox_profile
        ; Printf.sprintf "  network_mode     %s" network_mode
          (* What the envelope proves and no more. A create answers only
             after [start_keepalive] returns [Keepalive_started], so the lane
             is running; whether a turn has begun is not in the answer, and
             saying it had was reporting a value this command never read. *)
        ; "Its keepalive lane is running."
        ]
    , 0 )
  | Reconfigured { name } ->
    ( String.concat
        "\n"
        [ Printf.sprintf
            "%s: a Keeper of that name already existed, so the server applied \
             this declaration to it instead of creating one."
            name
        ; "The sandbox profile and network mode it landed on are not in that \
           answer; read them from the Keeper's TOML."
        ]
    , 0 )
  | Name_taken ->
    ( Printf.sprintf "%s already exists. This request left it unchanged. Choose a new name."
        request.keeper_name
    , 1 )
  | Revision_conflict ->
    ( String.concat
        "\n"
        [ "Another writer committed to the Keeper manifest first, so this call \
           wrote nothing."
        ; retry_note
        ]
    , 4 )
  | Unauthorized message ->
    ( String.concat
        "\n"
        [ Printf.sprintf "The server refused this command's credential: %s" message
        ; "Ensure the workspace's local-operator credential exists under \
           <base_path>/.masc/auth/ (bootstrap or start the local server with \
           the same --base-path)."
        ]
    , 1 )
  | Refused message ->
    ( String.concat
        "\n"
        [ message
        ; "The declaration may have been written before this failed."
        ; retry_note
        ]
    , 1 )
  | Unreachable message ->
    ( String.concat
        "\n"
        [ Printf.sprintf "The request did not complete: %s" message
        ; "A connection that failed to open sent nothing. One that dropped \
           after the request went out may already have been applied, and \
           this command cannot tell which from here."
        ; retry_note
        ]
    , 1 )
;;
