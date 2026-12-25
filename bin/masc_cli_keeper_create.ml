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

let trimmed_nonempty raw =
  let value = String.trim raw in
  if String.equal value "" then None else Some value
;;

let spellings values = String.concat ", " values

let flags_of_strings ~name ~instructions ~sandbox_profile ~sandbox_image
    ~network_mode ~microvm_backend ~remote_endpoint ~mention_targets
    ~board_interests ~skills ~max_context_override ~activation_mode =
  let profile_opt =
    match trimmed_nonempty sandbox_profile with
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
    match Option.bind network_mode trimmed_nonempty with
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
    match Option.bind microvm_backend trimmed_nonempty with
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
    match Option.bind activation_mode trimmed_nonempty with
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
  | Keeper_types_profile_sandbox.Network_inherit -> "the guest uses the host network."
  | Keeper_types_profile_sandbox.Network_policy ->
    "the guest reaches only the destinations its egress_allow list names, \
     through a proxy this server owns; a sandbox profile whose boundary the \
     server cannot enforce refuses the mode."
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

let missing_name_message =
  "masc keeper-create: --name is required. Nothing was created."
;;

let missing_sandbox_profile_message =
  Printf.sprintf
    "masc keeper-create: --sandbox-profile is required (%s). Nothing was created."
    (spellings Keeper_types_profile_sandbox.valid_sandbox_profile_strings)
;;

let string_list_json values = `List (List.map (fun value -> `String value) values)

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
  let uri = Uri.of_string origin in
  let is_loopback_origin =
    Option.equal String.equal (Uri.scheme uri) (Some "http")
    && Option.is_none (Uri.userinfo uri)
    && Host_address.is_loopback_host_opt (Uri.host uri)
    && (let path = Uri.path uri in String.equal path "" || String.equal path "/")
    && Uri.query uri = []
    && Option.is_none (Uri.fragment uri)
  in
  if port > 0 && port <= 65535 && Host_address.is_loopback_host dialed && is_loopback_origin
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

let declaration_of_flags (flags : flags) : (Yojson.Safe.t, string) result =
  match trimmed_nonempty flags.name with
  | None -> Error missing_name_message
  | Some name ->
    (match flags.sandbox_profile with
     | None -> Error missing_sandbox_profile_message
     | Some sandbox_profile ->
       (match flags.network_mode with
        | None -> Error missing_network_mode_message
        | Some network_mode ->
          let instructions =
            match trimmed_nonempty flags.instructions with
            | None -> []
            | Some text -> [ "instructions", `String text ]
          in
          (* Passed through untrimmed-to-default: the server owns the rule
             that a docker or microvm keeper names its image (#37523), so a
             missing one is refused there with the TOML line to add. *)
          let sandbox_image =
            match Option.bind flags.sandbox_image trimmed_nonempty with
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
            | targets -> [ "mention_targets", string_list_json targets ]
          in
          let board_interests =
            match flags.board_interests with
            | [] -> []
            | interests -> [ "board_interests", string_list_json interests ]
          in
          let skills =
            match flags.skills with
            | None -> []
            | Some names -> [ "skills", `Assoc [ "names", string_list_json names ] ]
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
                ([ "name", `String name
                 ; ( "sandbox_profile"
                   , `String
                       (Keeper_types_profile_sandbox.sandbox_profile_to_string
                          sandbox_profile) )
                 ; ( "network_mode"
                   , `String
                       (Keeper_types_profile_sandbox.network_mode_to_string
                          network_mode) )
                 ]
                 @ instructions
                 @ sandbox_image
                 @ microvm_backend
                 @ remote_endpoint
                 @ mention_targets
                 @ board_interests
                 @ skills
                 @ max_context_override
                 @ activation_mode))))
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
    (match Option.bind (Json_util.assoc_string_opt "name" declaration) trimmed_nonempty with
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
        | Some _ -> Ok (declaration, name)))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "The form must be a JSON object. Nothing was created."
;;

type outcome =
  | Created of
      { name : string
      ; sandbox_profile : string
      ; network_mode : string
      }
  | Reconfigured of { name : string }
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

(* The route names the keeper it acted on in every answer it gives. Without
   that name there is nothing to report the outcome about, and substituting a
   blank one would print a line that reads like a keeper called nothing. *)
let successful_outcome json =
  match Json_util.assoc_string_opt "name" json with
  | None ->
    Refused
      "The server accepted the declaration, but its answer names no Keeper, so \
       this command cannot say which one it applies to."
  | Some name ->
    (match Json_util.assoc_object_opt "detail" json with
     | None -> Reconfigured { name }
     | Some detail ->
       (match
          ( Json_util.assoc_string_opt "sandbox_profile" detail
          , Json_util.assoc_string_opt "network_mode" detail )
        with
        | Some sandbox_profile, Some network_mode ->
          Created { name; sandbox_profile; network_mode }
        | Some _, None | None, Some _ | None, None -> Reconfigured { name }))
;;

let creation_receipt ~keeper_name json =
  let invalid () = Refused
    "Creation response did not confirm this Keeper; inspect the roster before retrying" in
  let member key fields =
    match List.filter (fun (name, _) -> String.equal name key) fields with
    | [_, value] -> Some value
    | [] | _ :: _ -> None
  in
  match json with
  | `Assoc fields ->
    (match member "ok" fields, member "action" fields, member "name" fields,
           member "detail" fields with
     | Some (`Bool true), Some (`String "up"), Some (`String name), Some (`Assoc detail)
       when String.equal name keeper_name ->
       (match member "name" detail with
        | Some (`String detail_name) when String.equal detail_name keeper_name ->
          successful_outcome json
        | _ -> invalid ())
     | _ -> invalid ())
  | _ -> invalid ()
;;

let rejected_outcome ~body json =
  let conflict =
    match Json_util.assoc_object_opt "detail" json with
    | None -> false
    | Some detail ->
      (match Json_util.assoc_string_opt "code" detail with
       | None -> false
       | Some code ->
         String.equal code Masc.Keeper_turn_up_update.config_revision_conflict_code)
  in
  if conflict then Revision_conflict else Refused (server_message body)
;;

let http_unauthorized = 401
let http_forbidden = 403
let http_lowest_success = 200
let http_lowest_redirect = 300

let outcome_of_response ~status ~body =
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
    | Some json -> successful_outcome json)
  else (
    match parsed_body body with
    | None -> Refused body
    | Some json -> rejected_outcome ~body json)
;;

let retry_note =
  "Re-running the same command applies the declaration to the Keeper of that \
   name; it does not make a second one."
;;

let render = function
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
  | Revision_conflict ->
    ( String.concat
        "\n"
        [ "Another writer committed to the Keeper manifest first, so this call \
           wrote nothing."
        ; "Re-run the same command: it re-reads the manifest and applies only \
           the fields you passed."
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
